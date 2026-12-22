//! The zct command line.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const files = @import("files.zig");
const source = @import("source.zig");
const annotations = @import("annotations.zig");
const translate = @import("translate.zig");
const timing = @import("timing.zig");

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
    var checked: u32 = 0;
    var trusted: u32 = 0;
    var unchecked_calls: u32 = 0;
    // The summary notes of every file, such as each trusted function,
    // printed after all other messages.
    var notes: std.ArrayList(struct { path: []const u8, text: []const u8, message: source.Message }) = .empty;
    for (found) |path| {
        const text = cwd.readFileAllocOptions(io, path, arena.allocator(), .unlimited, .of(u8), 0) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ path, err });
                return .cannot_run;
            },
        };
        var outer = timing.enter(.parse);
        const tree = try std.zig.Ast.parse(arena.allocator(), text, .{});
        timing.leave(outer);
        var messages: std.ArrayList(source.Message) = .empty;
        if (tree.errors.len > 0) {
            try source.appendParseError(arena.allocator(), tree, 0, text.len, &messages);
        } else {
            outer = timing.enter(.parse);
            const blocks = try annotations.scan(arena.allocator(), tree, &messages);
            timing.leave(outer);
            var summary: translate.Summary = .{};
            outer = timing.enter(.translate);
            try translate.checkFile(gpa, arena.allocator(), tree, blocks, &messages, &summary);
            timing.leave(outer);
            try source.sortByLocation(arena.allocator(), messages.items);
            checked += summary.checked;
            trusted += summary.trusted;
            unchecked_calls += summary.unchecked_calls;
            for (summary.notes.items) |message| {
                try notes.append(arena.allocator(), .{ .path = path, .text = text, .message = message });
            }
        }
        for (messages.items) |message| {
            try source.write(stderr, path, text, message);
            if (message.kind == .@"error") status = .errors;
        }
    }
    for (notes.items) |n| try source.write(stderr, n.path, n.text, n.message);
    // The other counts of the diagnostics spec's summary come with the
    // tasks that add what they count.
    try stderr.print("zct: {d} function{s} checked, {d} trusted, {d} unchecked call{s}\n", .{ checked, if (checked == 1) "" else "s", trusted, unchecked_calls, if (unchecked_calls == 1) "" else "s" });
    return status;
}

const testing = std.testing;

/// Runs zct with `args` in a directory holding `src/sub/a.zig`, empty,
/// `bad.zig`, which does not parse, `trust.zig`, with a checked and a
/// trusted function, and `once.zig`, whose checked function calls an
/// unchecked one. Expects `expected`, and a stderr that is `stderr_part`
/// when `whole` and holds it otherwise.
fn expectRun(expected: Status, args: []const [:0]const u8, whole: bool, stderr_part: []const u8) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "src/sub");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "src/sub/a.zig", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.zig", .data = "const a = ;\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "trust.zig", .data = "//@ check\nfn f(a: u8) u8 {\n    return a + 1;\n}\n//@ trusted\nfn g() void {}\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "once.zig", .data = "fn h(a: u8) u8 {\n    return a;\n}\n//@ check\nfn f(a: u8) u8 {\n    return h(a);\n}\n" });
    var stderr: Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();

    const status = try run(testing.allocator, testing.io, tmp.dir, args, &stderr.writer);

    try testing.expectEqual(expected, status);
    if (whole) {
        try testing.expectEqualStrings(stderr_part, stderr.written());
    } else if (std.mem.indexOf(u8, stderr.written(), stderr_part) == null) {
        std.debug.print("stderr lacks '{s}':\n{s}\n", .{ stderr_part, stderr.written() });
        return error.TestExpectedStderr;
    }
}

test "check on a directory exits 0 and prints only the summary" {
    try expectRun(.ok, &.{ "check", "src" }, true, "zct: 0 functions checked, 0 trusted, 0 unchecked calls\n");
}

test "check on a file that does not parse exits 1 with the parse error" {
    try expectRun(.errors, &.{ "check", "src", "bad.zig" }, false, "bad.zig:1:11: error: expected expression, found ';'\n");
}

test "trust notes follow the other messages of every file, and the summary ends the output" {
    try expectRun(.errors, &.{ "check", "trust.zig", "bad.zig" }, true,
        \\bad.zig:1:11: error: expected expression, found ';'
        \\trust.zig:3:14: error: cannot prove a + 1 <= 255 (u8 overflow)
        \\trust.zig:3:14: note: known facts: a >= 0, a <= 255
        \\trust.zig:3:14: note: the facts allow a = 255
        \\trust.zig:3:14: note: to fix: assert a bound at the start of the function, or use '+%'
        \\trust.zig:6:1: note: 'g' is trusted: zct does not check its body
        \\zct: 1 function checked, 1 trusted, 0 unchecked calls
        \\
    );
}

test "the summary counts a single unchecked call in the singular" {
    try expectRun(.ok, &.{ "check", "once.zig" }, true,
        \\once.zig:1:1: note: 'h' is unchecked: zct assumes only its signature where checked code calls it
        \\zct: 1 function checked, 0 trusted, 1 unchecked call
        \\
    );
}

test "check on a missing path exits 2 and names the path" {
    try expectRun(.cannot_run, &.{ "check", "src", "missing.zig" }, false, "'missing.zig'");
}

test "bad arguments exit 2 with the usage" {
    try expectRun(.cannot_run, &.{}, true, usage);
    try expectRun(.cannot_run, &.{"check"}, true, usage);
    try expectRun(.cannot_run, &.{ "chek", "src" }, true, usage);
    try expectRun(.cannot_run, &.{ "check", "--frobnicate", "src" }, false, "'--frobnicate'");
}
