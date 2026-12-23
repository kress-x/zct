//! Holes (design D7 and the checking spec): the checker asks the arithmetic
//! procedure to prove a hole's type from the types of the binders in scope.
//! When it cannot, the hole is rejected with the facts it used and values
//! that break the goal, or recorded when the context collects unfilled
//! holes.

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;
const Value = zct.normalize.Value;

fn printValue(c: *Core, depth: u32, v: *const Value, w: *std.Io.Writer) !void {
    try c.print(std.testing.allocator, w, try zct.normalize.quote(c, depth, v));
}

/// Checks that `source` is accepted with the type printed as `expected`.
fn expectAccepted(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const ty = try zct.check.infer(&c, .empty, try zct.syntax.parse(&c, source));
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try printValue(&c, 0, ty, &out.writer);
    try std.testing.expectEqualStrings(expected, out.written());
}

/// Checks that `source` is rejected for its holes, and that a context that
/// collects them records what the checker knew about each, printed as
/// `expected`, one hole per line: its number, the goal, the facts after
/// "from", the values after "with", and "gave up" when the procedure did.
fn expectUnfilled(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // As zct has it: what is freed before it is printed shows.
    c.lists = std.testing.allocator;
    defer c.nodes.deinit(std.testing.allocator);
    defer c.evaluated.deinit(std.testing.allocator);
    const term = try zct.syntax.parse(&c, source);
    if (zct.check.infer(&c, .empty, term)) |_| {
        return error.TestExpectedError;
    } else |err| switch (err) {
        error.UnfilledHole, error.GaveUp => {},
        else => return err,
    }
    var unfilled: std.ArrayList(zct.check.Unfilled) = .empty;
    _ = try zct.check.infer(&c, .{ .unfilled = &unfilled }, term);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const w = &out.writer;
    for (unfilled.items, 0..) |u, n| {
        if (n > 0) try w.writeAll("\n");
        try w.print("?{d} ", .{u.hole});
        try printValue(&c, u.depth, u.goal, w);
        const why = u.why;
        for (why.facts, 0..) |f, i| {
            try w.writeAll(if (i == 0) " from " else ", ");
            try printValue(&c, u.depth, f, w);
        }
        for (why.values orelse &.{}, 0..) |a, i| {
            try w.writeAll(if (i == 0) " with " else ", ");
            try printValue(&c, u.depth, a.atom, w);
            try w.print(" = {d}", .{a.value});
        }
        if (u.gave_up) try w.writeAll(" gave up");
    }
    try std.testing.expectEqualStrings(expected, out.written());
}

test "a refinement obligation is accepted when the facts imply it" {
    try expectAccepted(
        "@as((n: Int) -> le(1, n) -> {x: Int | le(0, x)}, |n| |h| refine(Int, |x| le(0, x), n, ?))",
        "(n: Int) -> le(1, n) -> {x: Int | le(0, x)}",
    );
}

test "a refinement obligation is rejected with the related facts and values that break it otherwise" {
    // m and its fact share nothing with the goal on n. Free variables print
    // as #k, k binders out: n is #4 under the five parameters.
    try expectUnfilled(
        "@as((n: Int) -> le(n, 10) -> (m: Int) -> le(m, 3) -> le(-5, n) -> {x: Int | le(0, x)}, |n| |h| |m| |g| |k| refine(Int, |x| le(0, x), n, ?))",
        "?0 le(0, #4) from le(#4, 10), le(-5, #4) with #4 = -1",
    );
}

test "a decision's payload is a fact in its prong, and its negation in the other" {
    // Only the true prong knows i < n, so only its hole is filled.
    try expectUnfilled(
        "@as((i: Int) -> (n: Int) -> le(n, 10) -> Int, |i| |n| |h| switch (decideLt(i, n), |_| Int) { .false => |p| let 0 a = @as(le(add(i, 1), 10), ?); 0, .true => |p| let 0 b = @as(le(add(i, 1), 10), ?); 1 })",
        "?0 le(add(#3, 1), 10) from le(#2, 10), le(#2, #3) with #3 = 10, #2 = 0",
    );
}

test "a hole whose type is not arithmetic is rejected with no facts" {
    try expectUnfilled("@as(Type, ?)", "?0 Type");
}

test "a context that collects unfilled holes records each one and takes it as proven after" {
    // ?1 fails as ?0 does, and ?2 follows from ?0 taken as proven.
    try expectUnfilled(
        "@as((n: Int) -> Int, |n| let 0 a = @as(le(n, 10), ?); let 0 b = @as(le(0, n), ?); let 0 c = @as(le(n, 11), ?); n)",
        "?0 le(#0, 10) with #0 = 11\n?1 le(0, #1) from le(#1, 10) with #1 = -1",
    );
}

test "a hole that needs more cases than the limit makes the checker give up" {
    // Each number is 0 or 2, so they never add up to 7, which takes every
    // way to choose them to tell: 63 cases for five numbers, and 127 for
    // six, past the default limit of 64.
    const Sum = struct {
        fn of(comptime names: []const u8, comptime impossible: bool) []const u8 {
            var vars: []const u8 = "";
            var facts: []const u8 = "";
            var binders: []const u8 = "";
            var sum: []const u8 = "0";
            for (names) |n| {
                const x: []const u8 = &.{n};
                vars = vars ++ "(" ++ x ++ ": Int) -> ";
                facts = facts ++ "union(enum) { a: Eq(Int, " ++ x ++ ", 0), b: Eq(Int, " ++ x ++ ", 2) } -> ";
                binders = binders ++ "|" ++ x ++ "| ";
                sum = "add(" ++ x ++ ", " ++ sum ++ ")";
            }
            for (names) |n| binders = binders ++ "|_" ++ [_]u8{n} ++ "| ";
            return "@as(" ++ vars ++ facts ++ (if (impossible) "Eq(Int, " ++ sum ++ ", 7) -> union(enum) {}, " else "le(7, " ++ sum ++ ") -> le(8, " ++ sum ++ "), ") ++ binders ++ "|s| ?)";
        }
    };
    var fine_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer fine_arena.deinit();
    var fine: Core = .init(fine_arena.allocator());
    _ = try zct.check.infer(&fine, .empty, try zct.syntax.parse(&fine, comptime Sum.of("abcde", false)));
    const six = comptime Sum.of("abcdef", false);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try std.testing.expectError(error.GaveUp, zct.check.infer(&c, .empty, try zct.syntax.parse(&c, six)));
    // The record says which facts it would have used.
    const facts = comptime facts: {
        var text: []const u8 = "";
        for (0..6) |i| text = text ++ std.fmt.comptimePrint("union(enum) {{ a: Eq(Int, #{d}, 0), b: Eq(Int, #{d}, 2) }}, ", .{ 12 - i, 12 - i });
        break :facts text;
    };
    const sum = "add(#7, add(#8, add(#9, add(#10, add(#11, add(#12, 0))))))";
    try expectUnfilled(six, "?0 le(8, " ++ sum ++ ") from " ++ facts ++ "le(7, " ++ sum ++ ") gave up");
    // A goal that no fact is about: all of them count.
    try expectUnfilled(comptime Sum.of("abcdef", true), "?0 union(enum) {} from Int, Int, Int, Int, Int, Int, " ++ facts ++ "Eq(Int, " ++ sum ++ ", 7) gave up");
}
