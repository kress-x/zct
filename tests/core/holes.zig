//! Holes (design D7 and the checking spec): the checker asks the arithmetic
//! procedure to prove a hole's type from the types of the binders in scope.
//! When it cannot, the hole is rejected with the facts it used and values
//! that break the goal.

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

/// Checks that `source` is rejected for a hole, with what the checker knew
/// about it printed as `expected`: the goal, the facts after "from", and
/// the values after "with".
fn expectUnfilled(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var u: zct.check.Unfilled = undefined;
    const term = try zct.syntax.parse(&c, source);
    try std.testing.expectError(error.UnfilledHole, zct.check.infer(&c, .{ .unfilled = &u }, term));
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const w = &out.writer;
    try printValue(&c, u.depth, u.goal, w);
    for (u.facts, 0..) |f, i| {
        try w.writeAll(if (i == 0) " from " else ", ");
        try printValue(&c, u.depth, f, w);
    }
    for (u.values orelse &.{}, 0..) |a, i| {
        try w.writeAll(if (i == 0) " with " else ", ");
        try printValue(&c, u.depth, a.atom, w);
        try w.print(" = {d}", .{a.value});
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
        "le(0, #4) from le(#4, 10), le(-5, #4) with #4 = -1",
    );
}

test "a hole whose type is not arithmetic is rejected with no facts" {
    try expectUnfilled("@as(Type, ?)", "Type");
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
}
