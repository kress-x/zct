//! Runs `zct check` on each case under a directory and compares what it
//! prints with the case's `// expect:` comments. Each comment holds one line
//! zct must print, without the case's path, such as
//! `// expect: 2:16: error: expected ';' after statement`; zct must print
//! those lines in order and nothing else, and exit with status 1 when one is
//! an error and 0 otherwise. A line that does not start with a number is
//! taken as it is: one that starts with `zct: `, such as the summary, is not
//! about a place, and one about a place in another file names that file.
//!
//! Notes and the summary are opt-in, so that a case about one error need
//! not spell out every note: a case that expects no note is compared
//! without zct's notes, and one that expects no `zct: ` line without the
//! summary that ends zct's output. A summary is compared without its laws
//! digest unless a case expects one.
//!
//! A case that starts with a line such as `// options: --doubts note` runs
//! with those options.
//!
//! A case is a `.zig` file. A case that must not compile, such as one that
//! does not parse, ends in `.zig.invalid` instead, because `zig build test`
//! compiles every `.zig` file under `tests/`.
//!
//! Each law of a case must be called in one of its `test` blocks, so that
//! `zig build test` also runs it.
//!
//! usage: run_cases <zct> <cases directory>

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: run_cases <zct> <cases directory>\n", .{});
        return 2;
    }
    // The child runs in the cases directory, where a relative path to zct
    // would not resolve.
    const zct = try Io.Dir.cwd().realPathFileAlloc(io, args[1], arena);
    var dir = try Io.Dir.cwd().openDir(io, args[2], .{ .iterate = true });
    defer dir.close(io);

    var cases: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !isCase(entry.basename)) continue;
        try cases.append(arena, try arena.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, cases.items, {}, lessThan);

    var failed: usize = 0;
    for (cases.items) |path| {
        const text = try dir.readFileAlloc(io, path, arena, .unlimited);
        const expected = try expectations(arena, path, text);
        if (uncalledLaw(text)) |name| {
            failed += 1;
            std.debug.print("case {s}: no test calls the law '{s}'\n", .{ path, name });
            continue;
        }
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ zct, "check" });
        if (std.mem.startsWith(u8, text, options)) {
            const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
            var words = std.mem.tokenizeScalar(u8, text[options.len..end], ' ');
            while (words.next()) |word| try argv.append(arena, word);
        }
        try argv.append(arena, path);
        const result = try std.process.run(arena, io, .{ .argv = argv.items, .cwd = .{ .dir = dir } });
        if (matches(expected, try relevant(arena, expected, result.stderr), result.term)) continue;
        failed += 1;
        std.debug.print("case {s}: expected status {d} and:\n", .{ path, expectedStatus(expected) });
        for (expected) |line| std.debug.print("  {s}\n", .{line});
        switch (result.term) {
            .exited => |code| std.debug.print("got status {d} and:\n{s}\n", .{ code, result.stderr }),
            else => std.debug.print("got {any} and:\n{s}\n", .{ result.term, result.stderr }),
        }
    }
    if (failed > 0) {
        std.debug.print("{d} of {d} cases failed\n", .{ failed, cases.items.len });
        return 1;
    }
    if (cases.items.len == 0) {
        std.debug.print("no cases under {s}\n", .{args[2]});
        return 1;
    }
    return 0;
}

fn isCase(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".zig") or std.mem.endsWith(u8, name, ".zig.invalid");
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const marker = "// expect: ";
const options = "// options: ";
const own = "zct: ";
const note = ": note: ";
const digest = ", laws digest ";

/// The lines zct must print for the case at `path` with source `text`.
fn expectations(arena: Allocator, path: []const u8, text: []const u8) Allocator.Error![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " \t");
        if (!std.mem.startsWith(u8, trimmed, marker)) continue;
        const rest = trimmed[marker.len..];
        try lines.append(arena, if (rest.len > 0 and std.ascii.isDigit(rest[0])) try std.mem.concat(arena, u8, &.{ path, ":", rest }) else rest);
    }
    return lines.items;
}

/// The name of the first law in `text` that no `test` block calls. Tests
/// come last in a case, so any call after the first one counts.
fn uncalledLaw(text: []const u8) ?[]const u8 {
    const tests = text[std.mem.indexOf(u8, text, "\ntest ") orelse text.len ..];
    var rest = text;
    while (std.mem.indexOf(u8, rest, "//@ law\n")) |at| {
        rest = rest[at..];
        const start = (std.mem.indexOf(u8, rest, "fn ") orelse return null) + "fn ".len;
        const end = std.mem.indexOfScalarPos(u8, rest, start, '(') orelse return null;
        // With its parenthesis, and not as the end of another name.
        const call = rest[start .. end + 1];
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, tests, from, call)) |i| : (from = i + 1) {
            if (!std.ascii.isAlphanumeric(tests[i - 1]) and tests[i - 1] != '_') break;
        } else return rest[start..end];
        rest = rest[end..];
    }
    return null;
}

fn expectedStatus(expected: []const []const u8) u8 {
    for (expected) |line| if (std.mem.indexOf(u8, line, ": error: ") != null) return 1;
    return 0;
}

/// The lines of `stderr` that a case expecting `expected` is compared
/// with: without notes unless it expects one, and without the final
/// `zct: ` line, or the laws digest in it, unless it expects one.
fn relevant(arena: Allocator, expected: []const []const u8, stderr: []const u8) Allocator.Error![]const u8 {
    const notes = for (expected) |line| {
        if (std.mem.indexOf(u8, line, note) != null) break true;
    } else false;
    const summary = for (expected) |line| {
        if (std.mem.startsWith(u8, line, own)) break true;
    } else false;
    var body = stderr;
    if (!summary and std.mem.endsWith(u8, body, "\n")) {
        const start = if (std.mem.lastIndexOfScalar(u8, body[0 .. body.len - 1], '\n')) |i| i + 1 else 0;
        if (std.mem.startsWith(u8, body[start..], own)) body = body[0..start];
    }
    const laws = for (expected) |line| {
        if (std.mem.indexOf(u8, line, digest) != null) break true;
    } else false;
    if (summary and !laws) {
        if (std.mem.lastIndexOf(u8, body, digest)) |i| body = try std.mem.concat(arena, u8, &.{ body[0..i], "\n" });
    }
    if (notes) return body;
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, body, '\n');
    while (it.next()) |line| {
        if (line.len == 0 and it.peek() == null) break;
        if (std.mem.indexOf(u8, line, note) != null) continue;
        try out.appendSlice(arena, line);
        try out.append(arena, '\n');
    }
    return out.items;
}

/// Whether zct printed exactly the `expected` lines and exited with the
/// status they call for.
fn matches(expected: []const []const u8, stderr: []const u8, term: std.process.Child.Term) bool {
    if (term != .exited or term.exited != expectedStatus(expected)) return false;
    var it = std.mem.splitScalar(u8, stderr, '\n');
    for (expected) |line| {
        if (!std.mem.eql(u8, it.next() orelse return false, line)) return false;
    }
    // The output ends with a newline, so the rest is one empty piece.
    return std.mem.eql(u8, it.next() orelse return false, "") and it.next() == null;
}

const testing = std.testing;

test "expectations are the expect comments in order, with the case's path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const text = "// expect: 1:1: error: a\nconst a = 1; // expect: 9:9: error: not a whole line\n    // expect: 3:5: note: b\n// expect: lib/y.zig:2:1: note: c\n// expect: zct: 1 function checked\n";
    const lines = try expectations(arena.allocator(), "x.zig", text);
    try testing.expectEqual(4, lines.len);
    try testing.expectEqualStrings("x.zig:1:1: error: a", lines[0]);
    try testing.expectEqualStrings("x.zig:3:5: note: b", lines[1]);
    try testing.expectEqualStrings("lib/y.zig:2:1: note: c", lines[2]);
    try testing.expectEqualStrings("zct: 1 function checked", lines[3]);
}

test "a law that no test calls is found" {
    const law = "//@ law\n//@ decreases n\npub fn holds(n: u8) void {}\n";
    try testing.expectEqual(null, uncalledLaw("fn f() void {}\n"));
    try testing.expectEqualStrings("holds", uncalledLaw(law).?);
    try testing.expectEqualStrings("holds", uncalledLaw(law ++ "fn f() void {\n    holds(1);\n}\n").?);
    try testing.expectEqualStrings("holds", uncalledLaw(law ++ "\ntest \"t\" {\n    upholds(1);\n}\n").?);
    try testing.expectEqual(null, uncalledLaw(law ++ "\ntest \"t\" {\n    upholds(1);\n    holds(1);\n}\n"));
    try testing.expectEqualStrings("other", uncalledLaw(law ++ "//@ law\nfn other() void {}\n\ntest \"t\" {\n    holds(1);\n}\n").?);
}

test "a case is compared without notes or the summary unless it expects them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const output = "x.zig:1:1: error: a\nx.zig:2:1: note: b\nzct: 1 function checked\n";
    try testing.expectEqualStrings("x.zig:1:1: error: a\n", try relevant(a, &.{"x.zig:1:1: error: a"}, output));
    try testing.expectEqualStrings("x.zig:1:1: error: a\nx.zig:2:1: note: b\n", try relevant(a, &.{"x.zig:2:1: note: b"}, output));
    try testing.expectEqualStrings("x.zig:1:1: error: a\nzct: 1 function checked\n", try relevant(a, &.{"zct: 1 function checked"}, output));
    try testing.expectEqualStrings(output, try relevant(a, &.{ "x.zig:2:1: note: b", "zct: 1 function checked" }, output));
    // Only a final `zct: ` line is the summary.
    try testing.expectEqualStrings("zct: x\nx.zig:1:1: error: a\n", try relevant(a, &.{}, "zct: x\nx.zig:1:1: error: a\n"));
    try testing.expectEqualStrings("", try relevant(a, &.{}, "zct: 0 functions checked\n"));
    const digested = "zct: 0 functions checked, laws digest 01234567\n";
    try testing.expectEqualStrings("zct: 0 functions checked\n", try relevant(a, &.{"zct: 0 functions checked"}, digested));
    try testing.expectEqualStrings(digested, try relevant(a, &.{"zct: 0 functions checked, laws digest 76543210"}, digested));
}

test "a case matches only its exact lines and status" {
    const expected: []const []const u8 = &.{ "x.zig:1:1: error: a", "x.zig:2:1: note: b" };
    const output = "x.zig:1:1: error: a\nx.zig:2:1: note: b\n";
    try testing.expect(matches(expected, output, .{ .exited = 1 }));
    try testing.expect(matches(&.{}, "", .{ .exited = 0 }));
    // A wrong line, a missing line, an extra line, no final newline,
    try testing.expect(!matches(expected, "x.zig:1:1: error: a\nx.zig:2:1: note: c\n", .{ .exited = 1 }));
    try testing.expect(!matches(expected, "x.zig:1:1: error: a\n", .{ .exited = 1 }));
    try testing.expect(!matches(expected, output ++ "x.zig:3:1: note: d\n", .{ .exited = 1 }));
    try testing.expect(!matches(expected, "x.zig:1:1: error: a\nx.zig:2:1: note: b", .{ .exited = 1 }));
    // and a wrong status each fail.
    try testing.expect(!matches(expected, output, .{ .exited = 0 }));
    try testing.expect(!matches(&.{}, "", .{ .exited = 1 }));
    try testing.expect(!matches(&.{}, "", .{ .exited = 2 }));
}
