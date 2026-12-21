//! Finds the `.zig` files that `zct check` reads.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || Io.Dir.StatFileError || Io.Dir.OpenError || Io.Dir.Iterator.Error;

/// Returns, sorted, each path that names a file and every `.zig` file under
/// each path that names a directory, recursively. Paths are relative to `cwd`.
/// On error, `failed_path` names the path that caused it.
pub fn collect(
    arena: Allocator,
    io: Io,
    cwd: Io.Dir,
    paths: []const []const u8,
    failed_path: *[]const u8,
) Error![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (paths) |path| {
        failed_path.* = path;
        const stat = try cwd.statFile(io, path, .{});
        if (stat.kind != .directory) {
            try found.append(arena, path);
            continue;
        }
        var dir = try cwd.openDir(io, path, .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(arena);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;
            try found.append(arena, try std.fs.path.join(arena, &.{ path, entry.path }));
        }
    }
    // The walk order is undefined; sorting keeps diagnostics in a stable order.
    std.mem.sort([]const u8, found.items, {}, lessThan);
    return found.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const testing = std.testing;

fn writeFiles(dir: Io.Dir, paths: []const []const u8) !void {
    for (paths) |path| {
        if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(testing.io, parent);
        try dir.writeFile(testing.io, .{ .sub_path = path, .data = "" });
    }
}

test "a directory yields every .zig file under it, nested ones included, and nothing else" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFiles(tmp.dir, &.{ "src/a.zig", "src/sub/b.zig", "src/sub/deeper/c.zig", "src/notes.txt", "src/sub/d.zig.txt" });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failed: []const u8 = "";

    const found = try collect(arena.allocator(), testing.io, tmp.dir, &.{"src"}, &failed);

    try testing.expectEqual(3, found.len);
    try testing.expectEqualStrings("src/a.zig", found[0]);
    try testing.expectEqualStrings("src/sub/b.zig", found[1]);
    try testing.expectEqualStrings("src/sub/deeper/c.zig", found[2]);
}

test "a file path is kept as given" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFiles(tmp.dir, &.{ "src/a.zig", "src/b.zig" });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failed: []const u8 = "";

    const found = try collect(arena.allocator(), testing.io, tmp.dir, &.{"src/b.zig"}, &failed);

    try testing.expectEqual(1, found.len);
    try testing.expectEqualStrings("src/b.zig", found[0]);
}

test "a missing path fails and is named" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFiles(tmp.dir, &.{"src/a.zig"});
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failed: []const u8 = "";

    try testing.expectError(error.FileNotFound, collect(arena.allocator(), testing.io, tmp.dir, &.{ "src", "missing.zig" }, &failed));
    try testing.expectEqualStrings("missing.zig", failed);
}
