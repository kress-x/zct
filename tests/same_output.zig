//! Checks that zct prints the same bytes and exits with the same status
//! with one thread and with several (escalation spec, "Same output on one
//! core and on many"): for each Zig file under the directories given, and
//! for each directory as a whole. The threads start at once, not after the
//! escalation time. Provisional name.
//!
//! usage: same_output <directory>...

const std = @import("std");
const Io = std.Io;
const cli = @import("zct").cli;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var runs: usize = 0;
    var failed: usize = 0;
    for (args[1..]) |name| {
        var dir = try Io.Dir.cwd().openDir(io, name, .{ .iterate = true });
        defer dir.close(io);
        var paths: std.ArrayList([:0]const u8) = .empty;
        try paths.append(arena, ".");
        var walker = try dir.walk(arena);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.basename, ".zig")) try paths.append(arena, try arena.dupeSentinel(u8, entry.path, 0));
        }
        for (paths.items) |path| {
            const one = try check(init.gpa, arena, io, dir, path, "1");
            for ([_][:0]const u8{ "2", "8" }) |jobs| {
                runs += 1;
                const several = try check(init.gpa, arena, io, dir, path, jobs);
                if (std.mem.eql(u8, one, several)) continue;
                failed += 1;
                std.debug.print("{s}/{s}: with --jobs 1:\n{s}\nwith --jobs {s}:\n{s}\n", .{ name, path, one, jobs, several });
            }
        }
    }
    if (failed > 0) std.debug.print("{d} of {d} runs differ\n", .{ failed, runs });
    // Each directory given has at least one file.
    return @intFromBool(failed > 0 or runs <= 2 * (args.len - 1));
}

/// What `zct check` prints for `path` in `dir`, and its exit status.
fn check(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: Io, dir: Io.Dir, path: [:0]const u8, jobs: [:0]const u8) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    const status = try cli.runAfter(gpa, io, dir, &.{ "check", "--jobs", jobs, path }, &out.writer, &out.writer, .zero);
    try out.writer.print("exit status: {t}\n", .{status});
    return out.written();
}
