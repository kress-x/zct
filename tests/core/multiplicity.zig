//! Multiplicities on bindings (design D4): a `1`-binding is used exactly
//! once at run time, a `0`-binding only in types and ghost code, and a
//! binding with no multiplicity any number of times.

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;

/// Checks that `source` is accepted with the type printed as `expected`.
fn expectAccepted(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const ty = try zct.check.infer(&c, .empty, try zct.syntax.parse(&c, source));
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try c.print(std.testing.allocator, &out.writer, try zct.normalize.quote(&c, 0, ty));
    try std.testing.expectEqualStrings(expected, out.written());
}

fn expectRejected(source: []const u8, expected: zct.check.Error) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try std.testing.expectError(expected, zct.check.infer(&c, .empty, try zct.syntax.parse(&c, source)));
}

test "a 1-binding used once is accepted, and used twice or never is rejected" {
    try expectAccepted("@as((1 x: Int) -> Int, |x| add(x, 1))", "(1 x: Int) -> Int");
    try expectRejected("@as((1 x: Int) -> Int, |x| add(x, x))", error.MultiplicityMismatch);
    try expectRejected("@as((1 x: Int) -> Int, |x| 0)", error.MultiplicityMismatch);
}

test "a binding with no multiplicity may be used twice or never" {
    try expectAccepted("@as(Int -> Int, |x| add(x, x))", "Int -> Int");
    try expectAccepted("@as(Int -> Int, |x| 0)", "Int -> Int");
}

test "a 0-binding used only in types is accepted, and used at run time is rejected" {
    try expectAccepted("@as((0 A: Type) -> (x: A) -> A, |A| |x| @as(A, x))", "(0 A: Type) -> A -> A");
    try expectAccepted("let 0 n = 5; @as(Eq(Int, n, 5), refl(Int, n))", "Eq(Int, 5, 5)");
    try expectRejected("@as((0 x: Int) -> Int, |x| x)", error.MultiplicityMismatch);
    try expectRejected("let 0 n = 5; add(n, 1)", error.MultiplicityMismatch);
}

test "a use in a type does not use up a 1-binding" {
    try expectAccepted("@as((1 x: Int) -> Eq(Int, x, x) -> Int, |x| |e| x)", "(1 x: Int) -> Eq(Int, x, x) -> Int");
    try expectRejected("@as((1 x: Int) -> Eq(Int, x, x) -> Int, |x| |e| 0)", error.MultiplicityMismatch);
}

test "an argument's uses count as often as its parameter's multiplicity says" {
    try expectAccepted("@as((1 x: Int) -> Int, |x| (@as((1 y: Int) -> Int, |y| y))(x))", "(1 x: Int) -> Int");
    try expectRejected("@as((1 x: Int) -> Int, |x| (@as(Int -> Int, |y| y))(x))", error.MultiplicityMismatch);
    try expectRejected("@as((1 x: Int) -> Int, |x| (@as((0 y: Int) -> Int, |y| 0))(x))", error.MultiplicityMismatch);
}

test "a let value's uses count as often as its binding's multiplicity says" {
    try expectAccepted("@as((1 x: Int) -> Int, |x| let 1 y = x; y)", "(1 x: Int) -> Int");
    try expectRejected("@as((1 x: Int) -> Int, |x| let y = x; y)", error.MultiplicityMismatch);
    try expectRejected("@as((1 x: Int) -> Int, |x| let 0 y = x; 0)", error.MultiplicityMismatch);
    try expectAccepted("let 1 x = 5; let 1 y = x; y", "Int");
    try expectRejected("let 1 x = 5; let y = x; y", error.MultiplicityMismatch);
}

test "a let binding at 1 is used exactly once in its body, with or without an annotation" {
    try expectAccepted("let 1 y = 5; add(y, 1)", "Int");
    try expectRejected("let 1 y = 5; add(y, y)", error.MultiplicityMismatch);
    try expectRejected("let 1 y = 5; 0", error.MultiplicityMismatch);
    try expectAccepted("@as(Int, let 1 y = 5; add(y, 1))", "Int");
    try expectRejected("@as(Int, let 1 y = 5; add(y, y))", error.MultiplicityMismatch);
    try expectRejected("@as(Int, let 1 y = 5; 0)", error.MultiplicityMismatch);
}

test "uses in ghost code are not counted" {
    try expectAccepted("let 0 f = @as((1 y: Int) -> Int, |y| 0); 5", "Int");
    try expectRejected("let f = @as((1 y: Int) -> Int, |y| 0); 5", error.MultiplicityMismatch);
}

test "every prong of a switch uses a 1-binding the same number of times" {
    try expectAccepted(
        "@as((1 x: Int) -> Bool -> Int, |x| |b| switch (b, |_| Int) { .false => x, .true => add(x, 1) })",
        "(1 x: Int) -> union(enum) { false, true } -> Int",
    );
    try expectRejected("@as((1 x: Int) -> Bool -> Int, |x| |b| switch (b, |_| Int) { .false => x, .true => 0 })", error.MultiplicityMismatch);
    try expectRejected("@as((1 x: Int) -> Bool -> Int, |x| |b| switch (b, |_| Int) { .false => 0, .true => x })", error.MultiplicityMismatch);
}

test "a payload binds at its switch's multiplicity, except a payload of type struct {}" {
    try expectAccepted(
        "@as((1 o: Option(Int)) -> Int, |o| switch (1 o, |_| Int) { .none => 0, .some => |n| n })",
        "(1 o: union(enum) { none, some: Int }) -> Int",
    );
    try expectRejected("@as((1 o: Option(Int)) -> Int, |o| switch (1 o, |_| Int) { .none => 0, .some => |n| add(n, n) })", error.MultiplicityMismatch);
    try expectRejected("@as((1 o: Option(Int)) -> Int, |o| switch (1 o, |_| Int) { .none => 0, .some => |n| 0 })", error.MultiplicityMismatch);
    try expectAccepted("@as(Option(Int) -> Int, |o| switch (o, |_| Int) { .none => 0, .some => |n| add(n, n) })", "union(enum) { none, some: Int } -> Int");
}

test "a scrutinee's uses count as often as its switch's multiplicity says" {
    try expectRejected("@as((1 o: Option(Int)) -> Int, |o| switch (o, |_| Int) { .none => 0, .some => |n| n })", error.MultiplicityMismatch);
}

test "a switch at 0 has no prongs outside ghost code" {
    try expectAccepted("@as((0 e: Empty) -> Int, |e| switch (0 e, |_| Int) {})", "(0 e: union(enum) {}) -> Int");
    try expectRejected("@as((0 b: Bool) -> Int, |b| switch (0 b, |_| Int) { .false => 0, .true => 1 })", error.MultiplicityMismatch);
    try expectAccepted("let 0 f = @as(Bool -> Int, |b| switch (0 b, |_| Int) { .false => 0, .true => 1 }); 5", "Int");
}

test "a field access uses its record many times, since it drops the other fields" {
    try expectRejected("@as((1 r: struct { a: Int, b: Int }) -> Int, |r| r.a)", error.MultiplicityMismatch);
    try expectAccepted("@as(struct { a: Int, b: Int } -> Int, |r| r.a)", "struct { a: Int, b: Int } -> Int");
}

test "a proof bound at 0 may be passed to a built-in's proof parameter" {
    try expectAccepted(
        "@as((0 h: le(0, 1)) -> Subset(Int, |i| le(0, i)), |h| refine(Int, |i| le(0, i), 1, h))",
        "(0 h: le(0, 1)) -> {i: Int | le(0, i)}",
    );
    try expectRejected("@as((0 x: Int) -> Int, |x| add(x, 1))", error.MultiplicityMismatch);
}

test "function types that differ in a multiplicity are different types" {
    try expectAccepted("@as(Int -> Int, @as(Int -> Int, |x| x))", "Int -> Int");
    try expectRejected("@as((1 x: Int) -> Int, @as(Int -> Int, |x| x))", error.TypeMismatch);
    try expectRejected("@as((0 x: Int) -> Int, @as((1 x: Int) -> Int, |x| x))", error.TypeMismatch);
}
