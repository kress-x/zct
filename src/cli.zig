//! The zct command line.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const files = @import("files.zig");
const source = @import("source.zig");
const annotations = @import("annotations.zig");
const translate = @import("translate.zig");

/// The process exit status.
pub const Status = enum(u8) {
    /// zct reported no error.
    ok = 0,
    /// zct reported at least one error in the checked code.
    errors = 1,
    /// zct could not run, such as for a bad argument or an unreadable path.
    cannot_run = 2,
};

const usage = "usage: zct check <paths...>\n";

/// Runs zct with `args`, the arguments after the program name, resolving
/// paths against `cwd`.
pub fn run(gpa: Allocator, io: Io, cwd: Io.Dir, args: []const [:0]const u8, stderr: *Io.Writer) (Io.Writer.Error || Allocator.Error)!Status {
    if (args.len < 2 or !std.mem.eql(u8, args[0], "check")) {
        try stderr.writeAll(usage);
        return .cannot_run;
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const paths = try arena.allocator().alloc([]const u8, args.len - 1);
    for (args[1..], paths) |arg, *path| {
        if (std.mem.startsWith(u8, arg, "-")) {
            try stderr.print("zct: error: unknown option '{s}'\n" ++ usage, .{arg});
            return .cannot_run;
        }
        path.* = arg;
    }
    var failed_path: []const u8 = "";
    const found = files.collect(arena.allocator(), io, cwd, paths, &failed_path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ failed_path, err });
            return .cannot_run;
        },
    };
    var status: Status = .ok;
    for (found) |path| {
        const text = cwd.readFileAllocOptions(io, path, arena.allocator(), .unlimited, .of(u8), 0) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ path, err });
                return .cannot_run;
            },
        };
        const tree = try std.zig.Ast.parse(arena.allocator(), text, .{});
        var messages: std.ArrayList(source.Message) = .empty;
        if (tree.errors.len > 0) {
            try source.appendParseError(arena.allocator(), tree, 0, text.len, &messages);
        } else {
            const blocks = try annotations.scan(arena.allocator(), tree, &messages);
            try translate.checkFile(gpa, arena.allocator(), tree, blocks, &messages);
            try source.sortByLocation(arena.allocator(), messages.items);
        }
        for (messages.items) |message| {
            try source.write(stderr, path, text, message);
            if (message.kind == .@"error") status = .errors;
        }
    }
    return status;
}

const testing = std.testing;

fn expectRun(expected: Status, args: []const [:0]const u8, stderr_part: []const u8) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "src/sub");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "src/sub/a.zig", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.zig", .data = "const a = ;\n" });
    var stderr: Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();

    const status = try run(testing.allocator, testing.io, tmp.dir, args, &stderr.writer);

    try testing.expectEqual(expected, status);
    if (stderr_part.len == 0) {
        try testing.expectEqualStrings("", stderr.written());
    } else if (std.mem.indexOf(u8, stderr.written(), stderr_part) == null) {
        std.debug.print("stderr lacks '{s}':\n{s}\n", .{ stderr_part, stderr.written() });
        return error.TestExpectedStderr;
    }
}

test "check on a directory exits 0" {
    try expectRun(.ok, &.{ "check", "src" }, "");
}

test "check on a file that does not parse exits 1 with the parse error" {
    try expectRun(.errors, &.{ "check", "src", "bad.zig" }, "bad.zig:1:11: error: expected expression, found ';'\n");
}

test "check on a missing path exits 2 and names the path" {
    try expectRun(.cannot_run, &.{ "check", "src", "missing.zig" }, "'missing.zig'");
}

test "bad arguments exit 2 with the usage" {
    try expectRun(.cannot_run, &.{}, usage);
    try expectRun(.cannot_run, &.{"check"}, usage);
    try expectRun(.cannot_run, &.{ "chek", "src" }, usage);
    try expectRun(.cannot_run, &.{ "check", "--frobnicate", "src" }, "'--frobnicate'");
}
