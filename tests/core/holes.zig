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
    // Each fact is a disjunction of two cases, so six facts make 64 cases,
    // the default limit, and seven make 128.
    const fact = "union(enum) { zero: le(0, n), one: le(1, n) }";
    const six = std.fmt.comptimePrint("@as((n: Int) -> {0s} -> {0s} -> {0s} -> {0s} -> {0s} -> {0s} -> le(0, n), |n| |a| |b| |c| |d| |e| |f| ?)", .{fact});
    const seven = std.fmt.comptimePrint("@as((n: Int) -> {0s} -> {0s} -> {0s} -> {0s} -> {0s} -> {0s} -> {0s} -> le(0, n), |n| |a| |b| |c| |d| |e| |f| |g| ?)", .{fact});
    try expectAccepted(six, std.fmt.comptimePrint("(n: Int) -> {0s} -> {0s} -> {0s} -> {0s} -> {0s} -> {0s} -> le(0, n)", .{fact}));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try std.testing.expectError(error.GaveUp, zct.check.infer(&c, .empty, try zct.syntax.parse(&c, seven)));
    // The record says which facts it would have used: the seven cases, not
    // `n`'s type.
    const case = "union(enum) { zero: le(0, #7), one: le(1, #7) }";
    try expectUnfilled(seven, std.fmt.comptimePrint("?0 le(0, #7) from {0s}, {0s}, {0s}, {0s}, {0s}, {0s}, {0s} gave up", .{case}));
}
