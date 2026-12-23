//! Normal forms of core terms.

const std = @import("std");
const zct = @import("zct");
const core = zct.core;

fn expectNormal(c: *core.Core, t: core.Term, expected: []const u8) !void {
    const normal = try zct.normalize.normalize(c, t);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try c.print(std.testing.allocator, &out.writer, normal);
    try std.testing.expectEqualStrings(expected, out.written());
    try expectSameFromNet(c, t, normal);
}

/// Checks that the interaction-net evaluator reads `t` back as `normal`,
/// with the same names, so that both print alike.
pub fn expectSameFromNet(c: *core.Core, t: core.Term, normal: core.Term) !void {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var budget: zct.inet.net.Budget = .init(std.testing.io, .fromMilliseconds(2000));
    const other = try zct.inet.terms.normalize(c, arena.allocator(), t, &budget);
    var expected: std.Io.Writer.Allocating = .init(gpa);
    defer expected.deinit();
    try c.print(gpa, &expected.writer, normal);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try c.print(gpa, &out.writer, other);
    try std.testing.expectEqualStrings(expected.written(), out.written());
    try std.testing.expect(zct.inet.terms.same(c, normal, other));
}

test "an applied lambda reduces" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const id = try c.lambda("x", try c.variable(0));
    try expectNormal(&c, try c.app(id, try c.sort(.type0)), "Type");
}

test "reduction happens under binders and leaves stuck applications in place" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // |f| |a| (|x| f(x))(a)
    const call_f = try c.lambda("x", try c.app(try c.variable(2), try c.variable(0)));
    const t = try c.lambda("f", try c.lambda("a", try c.app(call_f, try c.variable(0))));
    try expectNormal(&c, t, "|f| |a| f(a)");
}

test "substituting under a binder does not capture its variable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // |y| (|x| |y| x)(y) is |y| |y'| y, not |y| |y'| y'.
    const konst = try c.lambda("x", try c.lambda("y", try c.variable(1)));
    try expectNormal(&c, try c.lambda("y", try c.app(konst, try c.variable(0))), "|y| |y'| y");
}

test "one term has a value for each environment, back to an earlier one too" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const next = try zct.syntax.parse(&c, "|x| add(x, 1)");
    const f = try zct.normalize.eval(&c, null, next);
    for ([_]core.Number{ 1, 5, 1 }) |n| {
        const x = try zct.normalize.eval(&c, null, try c.int(n));
        const y = try zct.normalize.apply(&c, f, x);
        try std.testing.expectEqual(n + 1, y.int.*);
    }
}

test "a let is replaced by its value, and annotations are dropped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // let A = @as(Type1, Type); A -> A
    const value = try c.ann(try c.sort(.type0), try c.sort(.type1));
    const t = try c.let(.many, "A", value, try c.pi(.many, "x", try c.variable(0), try c.variable(1)));
    try expectNormal(&c, t, "Type -> Type");
}

test "function types normalize in their domain and codomain" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // (A: (|T| T)(Type)) -> (|T| T)(A)
    const id = try c.lambda("T", try c.variable(0));
    const t = try c.pi(.many, "A", try c.app(id, try c.sort(.type0)), try c.app(id, try c.variable(0)));
    try expectNormal(&c, t, "(A: Type) -> A");
}

test "a hole stays a hole, applied to its arguments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const id = try c.lambda("x", try c.variable(0));
    const h = try c.hole();
    try expectNormal(&c, try c.app(try c.app(id, h), try c.sort(.type0)), "?0(Type)");
}

/// rec f: Nat -> Type decreases |n| n = |n| f(pred(n)), under the binders
/// Nat and pred, then `inner` more binders.
fn countdown(c: *core.Core, inner: u32) !core.Term {
    const ty = try c.pi(.many, "n", try c.variable(1 + inner), try c.sort(.type0));
    const measure = try c.lambda("n", try c.variable(0));
    // Under f and n, pred is two binders further out than at the definition.
    const call = try c.app(try c.variable(1), try c.app(try c.variable(2 + inner), try c.variable(0)));
    return c.rec("f", ty, measure, try c.lambda("n", call));
}

test "a recursive definition applied to a variable unfolds one level and stops" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // |Nat| |pred| |m| f(m), with f the definition above: one level gives
    // f(pred(m)), where f is the definition again, folded.
    const call = try c.app(try countdown(&c, 1), try c.variable(0));
    const t = try c.lambda("Nat", try c.lambda("pred", try c.lambda("m", call)));
    try expectNormal(
        &c,
        t,
        "|Nat| |pred| |m| (rec f: Nat -> Type decreases |n| n = |n| f(pred(n)))(pred(m))",
    );
}

test "a recursive definition that is not applied stays as it is" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    const t = try c.lambda("Nat", try c.lambda("pred", try countdown(&c, 0)));
    try expectNormal(&c, t, "|Nat| |pred| rec f: Nat -> Type decreases |n| n = |n| f(pred(n))");
}

test "a recursive definition without a measure stays folded when applied" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // |m| (rec f: Int -> Int = |n| f(n))(m), which never ends, stays as it
    // is rather than unfolding to f(m).
    const ty = try c.pi(.many, "n", try c.builtin(.Int), try c.builtin(.Int));
    const def = try c.rec("f", ty, null, try c.lambda("n", try c.app(try c.variable(1), try c.variable(0))));
    const t = try c.lambda("m", try c.app(def, try c.variable(0)));
    try expectNormal(&c, t, "|m| (rec f: Int -> Int = |n| f(n))(m)");
}

test "a copied function that uses one stuck value twice keeps its own variable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: core.Core = .init(arena.allocator());
    // An interaction net shares g(z) in both copies of the function, and
    // has to tell the copies apart when it reads them back.
    const t = try zct.syntax.parse(&c, "|g| (|h| g(h, h))(|z| (|w| g(w, w))(g(z)))");
    try expectNormal(&c, t, "|g| g(|z| g(g(z), g(z)), |z| g(g(z), g(z)))");
}
