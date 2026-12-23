//! Type checking core terms.

const std = @import("std");
const zct = @import("zct");
const core = zct.core;
const Core = core.Core;
const Term = core.Term;
const Value = zct.normalize.Value;
const expectSameFromNet = @import("normalize.zig").expectSameFromNet;

/// Checks that `t` is accepted with the type printed as `expected`.
fn expectType(c: *Core, t: Term, expected: []const u8) !void {
    const ty = try zct.normalize.quote(c, 0, try zct.check.infer(c, .empty, t));
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try c.print(std.testing.allocator, &out.writer, ty);
    try std.testing.expectEqualStrings(expected, out.written());
    try expectSameFromNet(c, t, try zct.normalize.normalize(c, t));
}

fn expectRejected(c: *Core, t: Term, expected: zct.check.Error) !void {
    try std.testing.expectError(expected, zct.check.infer(c, .empty, t));
}

fn idType(c: *Core) !Term {
    // (A: Type) -> (x: A) -> A
    return c.pi(.many, "A", try c.sort(.type0), try c.pi(.many, "x", try c.variable(0), try c.variable(1)));
}

test "the polymorphic identity is accepted, and its type is in Type1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const id = try c.lambda("A", try c.lambda("x", try c.variable(0)));
    try expectType(&c, try c.ann(id, try idType(&c)), "(A: Type) -> A -> A");
    try expectType(&c, try idType(&c), "Type1");
}

/// (A: Type) -> (B: Type) -> (C: Type) -> (B -> C) -> (A -> B) -> A -> C
fn composeType(c: *Core) !Term {
    const b_to_c = try c.pi(.many, "b", try c.variable(1), try c.variable(1)); // under A, B, C
    const a_to_b = try c.pi(.many, "a", try c.variable(3), try c.variable(3)); // under A, B, C, g
    const a_to_c = try c.pi(.many, "x", try c.variable(4), try c.variable(3)); // under A, B, C, g, f
    const sig = try c.pi(.many, "g", b_to_c, try c.pi(.many, "f", a_to_b, a_to_c));
    return c.pi(.many, "A", try c.sort(.type0), try c.pi(.many, "B", try c.sort(.type0), try c.pi(.many, "C", try c.sort(.type0), sig)));
}

/// |A| |B| |C| |g| |f| |x| body, where body sees g as 2, f as 1 and x as 0.
fn composeLike(c: *Core, body: Term) !Term {
    var t = body;
    for ([_][]const u8{ "x", "f", "g", "C", "B", "A" }) |name| t = try c.lambda(name, t);
    return t;
}

test "composition is accepted, and composing in the wrong order is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const g_of_f = try c.app(try c.variable(2), try c.app(try c.variable(1), try c.variable(0)));
    try expectType(
        &c,
        try c.ann(try composeLike(&c, g_of_f), try composeType(&c)),
        "(A: Type) -> (B: Type) -> (C: Type) -> (B -> C) -> (A -> B) -> A -> C",
    );
    const f_of_g = try c.app(try c.variable(1), try c.app(try c.variable(2), try c.variable(0)));
    try expectRejected(&c, try c.ann(try composeLike(&c, f_of_g), try composeType(&c)), error.TypeMismatch);
}

test "Type is in Type1, not in Type, and Type1 has no type" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try expectType(&c, try c.ann(try c.sort(.type0), try c.sort(.type1)), "Type1");
    try expectRejected(&c, try c.ann(try c.sort(.type0), try c.sort(.type0)), error.TypeMismatch);
    try expectRejected(&c, try c.ann(try c.sort(.type1), try c.sort(.type1)), error.Type1HasNoType);
}

/// (X -> Type) -> Type, with X the variable at `x`.
fn powerPower(c: *Core, x: u32) !Term {
    return c.pi(.many, "p", try c.pi(.many, "y", try c.variable(x), try c.sort(.type0)), try c.sort(.type0));
}

/// Hurkens' universe from his simplification of Girard's paradox:
/// (X: Type) -> (((X -> Type) -> Type) -> X) -> (X -> Type) -> Type.
/// The paradox needs it in Type, so that it can be applied to itself.
fn universe(c: *Core) !Term {
    const tau = try c.pi(.many, "h", try powerPower(c, 0), try c.variable(1));
    return c.pi(.many, "X", try c.sort(.type0), try c.pi(.many, "tau", tau, try powerPower(c, 1)));
}

test "Hurkens' universe is in Type1 only" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try expectType(&c, try c.ann(try universe(&c), try c.sort(.type1)), "Type1");
    try expectRejected(&c, try c.ann(try universe(&c), try c.sort(.type0)), error.TypeMismatch);
}

test "the paradox's step that applies the universe to itself is rejected, while applying it to a type in Type is accepted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const u = try universe(&c);

    // @as((Y: Type) -> U -> ((((Y -> Type) -> Type) -> Y) -> (Y -> Type) -> Type), |Y| |t| t(Y))
    const at_y = try c.pi(.many, "tau", try c.pi(.many, "h", try powerPower(&c, 1), try c.variable(2)), try powerPower(&c, 2));
    const small = try c.lambda("Y", try c.lambda("t", try c.app(try c.variable(0), try c.variable(1))));
    try expectType(
        &c,
        try c.ann(small, try c.pi(.many, "Y", try c.sort(.type0), try c.pi(.many, "t", u, at_y))),
        "(Y: Type) -> ((X: Type) -> (((X -> Type) -> Type) -> X) -> (X -> Type) -> Type) -> (((Y -> Type) -> Type) -> Y) -> (Y -> Type) -> Type",
    );

    // @as(U -> (((U -> Type) -> Type) -> U) -> (U -> Type) -> Type, |t| t(U))
    const pp_u = try c.pi(.many, "p", try c.pi(.many, "y", u, try c.sort(.type0)), try c.sort(.type0));
    const at_u = try c.pi(.many, "tau", try c.pi(.many, "h", pp_u, u), pp_u);
    const self = try c.lambda("t", try c.app(try c.variable(0), u));
    try expectRejected(&c, try c.ann(self, try c.pi(.many, "t", u, at_u)), error.TypeMismatch);
}

/// (A: Type) -> (B: Type) -> (A -> A) -> expected, with `expected` under A, B and f.
fn takesEndo(c: *Core, expected: Term) !Term {
    const a_to_a = try c.pi(.many, "a", try c.variable(1), try c.variable(2));
    const t = try c.sort(.type0);
    return c.pi(.many, "A", t, try c.pi(.many, "B", t, try c.pi(.many, "f", a_to_a, expected)));
}

/// (F: Type -> Type) -> (A: Type) -> (B: Type) -> F(A) -> expected, with
/// `expected` under F, A, B and x.
fn takesApplied(c: *Core, expected: Term) !Term {
    const t = try c.sort(.type0);
    const f_of_a = try c.app(try c.variable(2), try c.variable(1));
    const sig = try c.pi(.many, "A", t, try c.pi(.many, "B", t, try c.pi(.many, "x", f_of_a, expected)));
    return c.pi(.many, "F", try c.pi(.many, "t", t, t), sig);
}

/// |names...| x, returning the innermost binder; `names` run outermost first.
fn returnLast(c: *Core, comptime names: []const []const u8) !Term {
    var t = try c.variable(0);
    comptime var i = names.len;
    inline while (i > 0) : (i -= 1) t = try c.lambda(names[i - 1], t);
    return t;
}

test "types are equal only when their domains and arguments are" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());

    const f = try returnLast(&c, &.{ "A", "B", "f" });
    const b_to_a = try c.pi(.many, "b", try c.variable(1), try c.variable(3));
    try expectRejected(&c, try c.ann(f, try takesEndo(&c, b_to_a)), error.TypeMismatch);
    const a_to_a = try c.pi(.many, "b", try c.variable(2), try c.variable(3));
    try expectType(&c, try c.ann(f, try takesEndo(&c, a_to_a)), "(A: Type) -> Type -> (A -> A) -> A -> A");

    const x = try returnLast(&c, &.{ "F", "A", "B", "x" });
    const f_of_b = try c.app(try c.variable(3), try c.variable(1));
    try expectRejected(&c, try c.ann(x, try takesApplied(&c, f_of_b)), error.TypeMismatch);
    const f_of_a = try c.app(try c.variable(3), try c.variable(2));
    try expectType(&c, try c.ann(x, try takesApplied(&c, f_of_a)), "(F: Type -> Type) -> (A: Type) -> Type -> F(A) -> F(A)");
}

test "a let's value is known in the types after it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // let A = Type; @as(A -> A, |x| x)
    const a_to_a = try c.pi(.many, "y", try c.variable(0), try c.variable(1));
    const body = try c.ann(try c.lambda("x", try c.variable(0)), a_to_a);
    try expectType(&c, try c.let(.many, "A", try c.sort(.type0), body), "Type -> Type");
}

test "applying a term that is not a function is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try expectRejected(&c, try c.app(try c.sort(.type0), try c.sort(.type0)), error.NotAFunction);
}

test "a function type whose domain or codomain is not a type is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // @as((A: Type) -> A -> Type, |A| |a| body): a is a value of A, not a type.
    const ty = try c.pi(.many, "A", try c.sort(.type0), try c.pi(.many, "a", try c.variable(0), try c.sort(.type0)));
    const from_a = try c.pi(.many, "x", try c.variable(0), try c.variable(2)); // a -> A
    try expectRejected(&c, try c.ann(try c.lambda("A", try c.lambda("a", from_a)), ty), error.NotAType);
    const to_a = try c.pi(.many, "x", try c.variable(1), try c.variable(1)); // A -> a
    try expectRejected(&c, try c.ann(try c.lambda("A", try c.lambda("a", to_a)), ty), error.NotAType);
    const a_to_a = try c.pi(.many, "x", try c.variable(1), try c.variable(2)); // A -> A
    try expectType(&c, try c.ann(try c.lambda("A", try c.lambda("a", a_to_a)), ty), "(A: Type) -> A -> Type");
}

test "an annotation whose type is not a type is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // @as((A: Type) -> A -> A, |A| |x| @as(x, x)): x is a value of A, not a type.
    const by_value = try c.ann(try c.variable(0), try c.variable(0));
    try expectRejected(&c, try c.ann(try c.lambda("A", try c.lambda("x", by_value)), try idType(&c)), error.NotAType);
    const by_type = try c.ann(try c.variable(0), try c.variable(1));
    try expectType(&c, try c.ann(try c.lambda("A", try c.lambda("x", by_type)), try idType(&c)), "(A: Type) -> A -> A");
}

test "a lambda needs an expected type, and it must be a function type" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const id = try c.lambda("x", try c.variable(0));
    try expectRejected(&c, id, error.CannotInfer);
    try expectRejected(&c, try c.ann(id, try c.sort(.type0)), error.TypeMismatch);
}

test "a recursive definition checks its body against its type, calling itself without unfolding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // rec f: Int -> Int = |n| f(n), which never ends: with no measure, it
    // checks, since the checker never unfolds the call.
    const ty = try c.pi(.many, "n", try c.builtin(.Int), try c.builtin(.Int));
    const loop = try c.rec("f", ty, null, try c.lambda("n", try c.app(try c.variable(1), try c.variable(0))));
    try expectType(&c, loop, "Int -> Int");
    // rec f: Int = Type
    try expectRejected(&c, try c.rec("f", try c.builtin(.Int), null, try c.sort(.type0)), error.TypeMismatch);
}

test "each use of a binder outside a recursive definition counts as many" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // @as((1 x: Int) -> Int, |x| (rec f: Int = x)): the body may run many
    // times, so it may not use the linear x.
    const def = try c.rec("f", try c.builtin(.Int), null, try c.variable(1));
    const ty = try c.pi(.one, "x", try c.builtin(.Int), try c.builtin(.Int));
    try expectRejected(&c, try c.ann(try c.lambda("x", def), ty), error.MultiplicityMismatch);
}

test "a function and its application are not convertible" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // Under F and A: F against F(A). Well-typed types never compare these
    // until data types allow large elimination, so this calls convertible
    // directly.
    const n = zct.normalize;
    const env = try n.push(&c, try n.push(&c, null, try n.variable(&c, 0)), try n.variable(&c, 1));
    const f = try n.eval(&c, env, try c.variable(1));
    const f_of_a = try n.eval(&c, env, try c.app(try c.variable(1), try c.variable(0)));
    try std.testing.expect(!try zct.check.convertible(&c, 2, f, f_of_a));
    try std.testing.expect(!try zct.check.convertible(&c, 2, f_of_a, f));
    try std.testing.expect(try zct.check.convertible(&c, 2, f_of_a, f_of_a));
}

test "a type with a name of its own is itself and its definition, and no other name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    // Node and Twin are both struct { next: Ptr(Node) }, and Handle is opaque.
    const node = try c.newName();
    const twin = try c.newName();
    const handle = try c.newName();
    const pointer = try c.app(try c.builtin(.Ptr), node);
    const record = try c.recordType(&.{.{ .name = "next", .term = pointer }});
    c.definitions.items[0] = record;
    c.definitions.items[1] = record;
    try zct.check.checkDefinitions(&c);

    // |p| .{ .next = p } is a Node, whose field is read at its definition.
    const p = try c.variable(0);
    const made = try c.ann(try c.record(&.{.{ .name = "next", .term = p }}), node);
    const next = try c.ann(try c.lambda("p", try c.field(made, "next")), try c.pi(.many, "p", pointer, pointer));
    try expectType(&c, next, "Ptr(Named0) -> Ptr(Named0)");
    const opened = try c.ann(try c.lambda("n", p), try c.pi(.many, "n", node, record));
    try expectType(&c, opened, "Named0 -> struct { next: Ptr(Named0) }");
    try expectRejected(&c, try c.ann(try c.lambda("n", p), try c.pi(.many, "n", node, twin)), error.TypeMismatch);
    try expectRejected(&c, try c.ann(try c.lambda("n", p), try c.pi(.many, "n", node, handle)), error.TypeMismatch);
    try expectRejected(&c, try c.ann(try c.lambda("h", try c.field(p, "next")), try c.pi(.many, "h", handle, pointer)), error.NoSuchField);
}

/// The types of the parameters of the built-in `b`, given `args`.
fn domains(c: *Core, b: core.Builtin, args: []const *const Value) ![]const *const Value {
    const out = try c.arena.alloc(*const Value, args.len);
    var ty = try zct.normalize.eval(c, null, try zct.check.builtinType(c, b));
    for (args, out) |arg, *domain| {
        domain.* = ty.pi.domain;
        ty = try zct.normalize.instantiate(c, zct.normalize.codomainOf(c, ty), arg);
    }
    return out;
}

fn call(c: *Core, b: core.Builtin, args: []const *const Value) !*const Value {
    var v = try zct.normalize.constant(c, b);
    for (args) |arg| v = try zct.normalize.apply(c, v, arg);
    return v;
}

test "calls of a built-in are compared by the arguments that nothing else tells" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var found: usize = 0;
    for (std.enums.values(core.Builtin)) |b| {
        const implied = zct.check.implied(b);
        if (implied.count == 0) continue;
        found += 1;
        errdefer std.debug.print("built-in {s}\n", .{@tagName(b)});
        // It takes that many arguments in all.
        var args: [16]*const Value = undefined;
        for (&args, 0..) |*arg, i| arg.* = try zct.normalize.variable(&c, @intCast(i));
        var ty = try zct.normalize.eval(&c, null, try zct.check.builtinType(&c, b));
        var of: usize = 0;
        while (ty.* == .pi) : (of += 1) ty = try zct.normalize.instantiate(&c, zct.normalize.codomainOf(&c, ty), args[of]);
        try std.testing.expectEqual(of, implied.of);

        const compared = of - zct.check.proofs(b).count;
        const before = try domains(&c, b, args[0..of]);
        for (0..of) |i| {
            var other = args;
            other[i] = try zct.normalize.variable(&c, 40);
            const known = i < implied.count;
            // Another argument makes another call, unless it is a proof or
            // the type of a compared one tells it.
            const same = try zct.check.convertible(&c, 50, try call(&c, b, args[0..of]), try call(&c, b, other[0..of]));
            try std.testing.expectEqual(known or i >= compared, same);
            if (!known) continue;
            const after = try domains(&c, b, other[0..of]);
            for (before[implied.count..compared], after[implied.count..compared]) |x, y| {
                if (!try zct.check.convertible(&c, 50, x, y)) break;
            } else return error.TestNotImplied;
        }
    }
    try std.testing.expect(found > 0);
}
