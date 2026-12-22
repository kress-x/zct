//! Building core terms and printing them.

const std = @import("std");
const core = @import("zct").core;

fn expectPrint(c: *const core.Core, t: core.Term, expected: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try c.print(std.testing.allocator, &out.writer, t);
    try std.testing.expectEqualStrings(expected, out.written());
}

test "sorts print as Type and Type1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    try expectPrint(&c, try c.sort(.type0), "Type");
    try expectPrint(&c, try c.sort(.type1), "Type1");
}

test "the polymorphic identity prints an arrow where the codomain ignores its binder" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // (A: Type) -> (x: A) -> A; under x, A is variable 1.
    const ty = try c.pi(.many, "A", try c.sort(.type0), try c.pi(.many, "x", try c.variable(0), try c.variable(1)));
    const id = try c.lambda("A", try c.lambda("x", try c.variable(0)));
    try expectPrint(&c, try c.ann(id, ty), "@as((A: Type) -> A -> A, |A| |x| x)");
}

test "a dependent function type keeps the binders its codomain uses" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // (A: Type) -> (B: A -> Type) -> (x: A) -> B(x)
    const a_to_type = try c.pi(.many, "a", try c.variable(0), try c.sort(.type0));
    const b_of_x = try c.app(try c.variable(1), try c.variable(0));
    const ty = try c.pi(.many, "A", try c.sort(.type0), try c.pi(.many, "B", a_to_type, try c.pi(.many, "x", try c.variable(1), b_of_x)));
    try expectPrint(&c, ty, "(A: Type) -> (B: A -> Type) -> (x: A) -> B(x)");
    // A is used only under the inner binder, where it is variable 1.
    const late = try c.pi(.many, "A", try c.sort(.type0), try c.pi(.many, "y", try c.sort(.type0), try c.variable(1)));
    try expectPrint(&c, late, "(A: Type) -> Type -> A");
}

test "a function type with a multiplicity keeps its binder, named _ when it has no name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const int = try c.builtin(.Int);
    try expectPrint(&c, try c.pi(.one, "", int, int), "(1 _: Int) -> Int");
    try expectPrint(&c, try c.pi(.zero, "x", int, int), "(0 x: Int) -> Int");
    try expectPrint(&c, try c.pi(.many, "x", int, int), "Int -> Int");
}

test "a function type in the domain of an arrow gets parentheses" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const type_to_type = try c.pi(.many, "x", try c.sort(.type0), try c.sort(.type0));
    try expectPrint(&c, try c.pi(.many, "g", type_to_type, try c.sort(.type0)), "(Type -> Type) -> Type");
}

test "an application prints as one call with every argument" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // |f| |a| |b| f(a, b)
    const call = try c.app(try c.app(try c.variable(2), try c.variable(1)), try c.variable(0));
    const t = try c.lambda("f", try c.lambda("a", try c.lambda("b", call)));
    try expectPrint(&c, t, "|f| |a| |b| f(a, b)");
}

test "a called lambda gets parentheses" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const id = try c.lambda("x", try c.variable(0));
    try expectPrint(&c, try c.app(id, try c.sort(.type0)), "(|x| x)(Type)");
}

test "a let binds its name in the body" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // let A = Type; @as(A -> A, |x| x)
    const a_to_a = try c.pi(.many, "y", try c.variable(0), try c.variable(1));
    const body = try c.ann(try c.lambda("x", try c.variable(0)), a_to_a);
    try expectPrint(&c, try c.let(.many, "A", try c.sort(.type0), body), "let A = Type; @as(A -> A, |x| x)");
}

test "a binder that shadows a name in scope gets a prime, so each variable names one binder" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    try expectPrint(&c, try c.lambda("x", try c.lambda("x", try c.variable(1))), "|x| |x'| x");
    try expectPrint(&c, try c.lambda("x", try c.lambda("x", try c.variable(0))), "|x| |x'| x'");
    // (x: Type) -> (x: x) -> x, the last x being the inner binder.
    const ty = try c.pi(.many, "x", try c.sort(.type0), try c.pi(.many, "x", try c.variable(0), try c.variable(0)));
    try expectPrint(&c, ty, "(x: Type) -> (x': x) -> x'");
}

test "a variable bound outside the printed term prints by its index past the term's binders" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    try expectPrint(&c, try c.variable(0), "#0");
    try expectPrint(&c, try c.lambda("y", try c.app(try c.variable(2), try c.variable(0))), "|y| #1(y)");
}

test "holes are numbered in the order they are made" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const first = try c.hole();
    const second = try c.hole();
    try expectPrint(&c, try c.ann(second, first), "@as(?0, ?1)");
}

test "a recursive definition prints its type, measure and body, with itself in scope in the body" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // |Nat| |pred| rec f: Nat -> Type decreases |n| n = |n| f(pred(n))
    const ty = try c.pi(.many, "n", try c.variable(1), try c.sort(.type0));
    const measure = try c.lambda("n", try c.variable(0));
    const call = try c.app(try c.variable(1), try c.app(try c.variable(2), try c.variable(0)));
    const def = try c.rec("f", ty, measure, try c.lambda("n", call));
    try expectPrint(
        &c,
        try c.lambda("Nat", try c.lambda("pred", def)),
        "|Nat| |pred| rec f: Nat -> Type decreases |n| n = |n| f(pred(n))",
    );
}

test "a recursive definition without a measure prints and parses without 'decreases'" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const text = "rec f: Int -> Int = |n| f(n)";
    try expectPrint(&c, try @import("zct").syntax.parse(&c, text), text);
}
