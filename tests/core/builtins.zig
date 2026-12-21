//! Built-in types: one accepted and one rejected term per type, and the
//! reductions of their eliminators.

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;

fn print(c: *Core, t: zct.core.Term, out: *std.Io.Writer.Allocating) !void {
    try c.print(std.testing.allocator, &out.writer, t);
}

/// Checks that `source` is accepted with the type printed as `expected`.
fn expectAccepted(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const ty = try zct.check.infer(&c, .empty, try zct.syntax.parse(&c, source));
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try print(&c, try zct.normalize.quote(&c, 0, ty), &out);
    try std.testing.expectEqualStrings(expected, out.written());
}

fn expectRejected(source: []const u8, expected: zct.check.Error) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try std.testing.expectError(expected, zct.check.infer(&c, .empty, try zct.syntax.parse(&c, source)));
}

/// Checks that `source` normalizes to the term printed as `expected`.
fn expectNormal(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try print(&c, try zct.normalize.normalize(&c, try zct.syntax.parse(&c, source)), &out);
    try std.testing.expectEqualStrings(expected, out.written());
}

test "every built-in's type is a type" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    for (std.enums.values(zct.core.Builtin)) |b| {
        const sort = try zct.check.infer(&c, .empty, try zct.check.builtinType(&c, b));
        try std.testing.expect(sort.* == .sort);
    }
}

test "Int literals compute, and a wrong sum is rejected" {
    try expectAccepted("@as(Eq(Int, add(2, mul(3, 4)), 14), refl(Int, 14))", "Eq(Int, 14, 14)");
    try expectAccepted("@as(Eq(Int, sub(2, 3), -1), refl(Int, -1))", "Eq(Int, -1, -1)");
    try expectRejected("@as(Eq(Int, sub(2, 3), 1), refl(Int, 1))", error.TypeMismatch);
}

test "arithmetic stays unreduced on variables and past i128" {
    try expectNormal("|n| add(n, 1)", "|n| add(n, 1)");
    try expectNormal(
        "mul(1267650600228229401496703205376, 1267650600228229401496703205376)",
        "mul(1267650600228229401496703205376, 1267650600228229401496703205376)",
    );
}

test "a comparison is a type, distinct from the other comparison" {
    try expectAccepted("@as((n: Int) -> le(0, n) -> le(0, n), |n| |h| h)", "(n: Int) -> le(0, n) -> le(0, n)");
    try expectRejected("@as((n: Int) -> le(0, n) -> lt(0, n), |n| |h| h)", error.TypeMismatch);
}

test "an equality rewrites a type, and refl proves only equal values" {
    try expectAccepted(
        "@as((a: Int) -> (b: Int) -> Eq(Int, a, b) -> le(0, a) -> le(0, b), |a| |b| |e| |h| rewrite(Int, a, b, |x| le(0, x), e, h))",
        "(a: Int) -> (b: Int) -> Eq(Int, a, b) -> le(0, a) -> le(0, b)",
    );
    try expectRejected("@as((a: Int) -> (b: Int) -> Eq(Int, a, b), |a| |b| refl(Int, a))", error.TypeMismatch);
}

test "rewrite reduces on refl and nothing else" {
    try expectNormal("|h| rewrite(Int, 1, 1, |x| Int, refl(Int, 1), h)", "|h| h");
    try expectNormal("|e| |h| rewrite(Int, 1, 2, |x| Int, e, h)", "|e| |h| rewrite(Int, 1, 2, |x| Int, e, h)");
}

test "a dependent pair's second part has the type its first part picks" {
    try expectAccepted(
        "@as((n: Int) -> Pair(Int, |m| Eq(Int, m, n)), |n| pair(Int, |m| Eq(Int, m, n), n, refl(Int, n)))",
        "(n: Int) -> Pair(Int, |m| Eq(Int, m, n))",
    );
    try expectRejected(
        "@as((n: Int) -> Pair(Int, |m| Eq(Int, m, n)), |n| pair(Int, |m| Eq(Int, m, n), 0, refl(Int, n)))",
        error.TypeMismatch,
    );
}

test "fst and snd take a pair apart" {
    try expectNormal("fst(Int, |x| Int, pair(Int, |x| Int, 1, 2))", "1");
    try expectNormal("snd(Int, |x| Int, pair(Int, |x| Int, 1, 2))", "2");
    try expectNormal("|p| fst(Int, |x| Int, p)", "|p| fst(Int, |x| Int, p)");
    // A stuck `fst` whose result is a function stays stuck when applied, even
    // to a pair.
    try expectNormal(
        "|p| fst(Pair(Int, |x| Int) -> Int, |x| Int, p, pair(Int, |x| Int, 1, 2))",
        "|p| fst(Pair(Int, |x| Int) -> Int, |x| Int, p, pair(Int, |x| Int, 1, 2))",
    );
}

test "a subset value needs a proof of its property" {
    try expectAccepted(
        "@as((n: Int) -> le(0, n) -> {x: Int | le(0, x)}, |n| |h| refine(Int, |x| le(0, x), n, h))",
        "(n: Int) -> le(0, n) -> {x: Int | le(0, x)}",
    );
    try expectRejected(
        "@as((n: Int) -> le(0, n) -> {x: Int | le(0, x)}, |n| |h| refine(Int, |x| le(0, x), sub(0, n), h))",
        error.TypeMismatch,
    );
}

test "value and proof take a subset value apart" {
    try expectNormal("value(Int, |x| Int, refine(Int, |x| Int, 1, 2))", "1");
    try expectNormal("proof(Int, |x| Int, refine(Int, |x| Int, 1, 2))", "2");
}

test "slice access needs both bounds, in order" {
    try expectAccepted(
        "@as((s: Slice(Int)) -> (i: Int) -> le(0, i) -> lt(i, len(Int, s)) -> Int, |s| |i| |lo| |hi| at(Int, s, i, lo, hi))",
        "(s: Slice(Int)) -> (i: Int) -> le(0, i) -> lt(i, len(Int, s)) -> Int",
    );
    try expectRejected(
        "@as((s: Slice(Int)) -> (i: Int) -> le(0, i) -> lt(i, len(Int, s)) -> Int, |s| |i| |lo| |hi| at(Int, s, i, hi, lo))",
        error.TypeMismatch,
    );
}

test "an array type takes a length and an element type" {
    try expectAccepted("@as(Type, Array(3, Int))", "Type");
    try expectRejected("@as(Type, Array(Int, Int))", error.TypeMismatch);
}

test "a pointer type takes a type" {
    try expectAccepted("@as(Type, Ptr(Int))", "Type");
    try expectRejected("@as(Type, Ptr(3))", error.TypeMismatch);
}

test "the checker ignores borrow tags but not the type they tag" {
    try expectAccepted("@as(Ptr(Int) -> PtrConst(Int), |p| p)", "Ptr(Int) -> PtrConst(Int)");
    try expectAccepted("@as(SliceConst(Int) -> Int, |s| len(Int, s))", "SliceConst(Int) -> Int");
    try expectRejected("@as(Ptr(Int) -> Slice(Int), |p| p)", error.TypeMismatch);
}

test "normalizing keeps borrow tags for the ownership passes" {
    try expectNormal("PtrConst(Int)", "PtrConst(Int)");
    try expectNormal("SliceConst(Int)", "SliceConst(Int)");
}
