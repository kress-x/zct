//! Bidirectional type checking of core terms (design D4).
//!
//! `infer` finds a term's type; `check` takes the expected type, which is
//! how lambdas get their parameter types. Types are values, and two types
//! are equal when their normal forms are.
//!
//! Sorts are predicative: `Type : Type1`, `Type1` has no type, and a
//! function type lives in the larger sort of its domain and codomain. A
//! function over `Type` is therefore never itself in `Type`, which blocks
//! Girard's paradox.
//!
//! Built-ins take their types from a table written in the syntax
//! `syntax.parse` reads. Borrow tags make no difference here: `Ptr(T)` and
//! `PtrConst(T)` are the same type to the checker.
//!
//! Proofs are irrelevant when two values are compared: `at`, `atArray`,
//! `slice`, `div` and `floorDiv` with the same other arguments are the same
//! value whatever proofs they carry.
//!
//! Inside a prong, the scrutinee has the prong's variant and payload, so a
//! `switch` there on a convertible scrutinee can only take that prong: the
//! others are not checked. That is how a test of `isSorted(xs)` says
//! something about the next one.
//!
//! Record literals and injections are checked against a record or sum type,
//! as Zig's `.{}` and `.a` need a result type. Record and sum types are equal
//! when their fields have the same names and types in the same order; Zig's
//! own compiler already tells apart two structs that only look alike.
//!
//! A `switch` prong whose payload has type `struct {}` sees that payload as
//! `.{}`, its one value. Without this, a proof by cases on `Bool` could not
//! show anything about `.false`: the prong would see `.false(p)` for some
//! unknown `p`, and equality by normalization has no eta rule to tell that
//! `p` is `.{}`.
//!
//! Every binding has a multiplicity (design D4): `0` for specs and ghost
//! code, `1` for a resource, and `many` for anything else. The checker
//! counts the uses of each binder, and rejects a `1`-binding that is not
//! used exactly once and a `0`-binding used outside a type:
//!
//! - Types are erased, so uses in them do not count: annotation types, the
//!   parts of a function type, field and payload types, and motives.
//! - Uses inside a function's argument count as often as its parameter's
//!   multiplicity says, and so do uses inside a `let` value and a `switch`
//!   scrutinee at theirs: not at all at `0`, and as many at `many`.
//! - A lambda's parameter takes the multiplicity of its function type, and a
//!   prong's payload the multiplicity of its `switch`, except a payload of
//!   type `struct {}`, which binds at `many` so a prong may ignore it.
//! - The prongs of a `switch` join their uses: a binder used a different
//!   number of times in two prongs counts as used many times.
//! - A field access uses its record many times, since it drops the other
//!   fields.
//! - Outside types and ghost code, a `switch` at `0` must have no prongs,
//!   since nothing at run time could tell which prong to take.
//!
//! Function types that differ in a multiplicity are different types.
//!
//! A hole is a proof that the arithmetic procedure must find: its type must
//! follow from the types of the binders in scope, the facts. A context that
//! collects unfilled holes records each one and goes on, as if the hole were
//! filled, so one check finds every obligation that fails; otherwise the
//! first one fails the check.

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const normalize = @import("normalize.zig");
const syntax = @import("syntax.zig");
const arith = @import("arith.zig");
const timing = @import("timing.zig");
const Core = core.Core;
const Term = core.Term;
const Multiplicity = core.Multiplicity;
const Value = normalize.Value;
const eval = normalize.eval;
const expose = normalize.expose;
const instantiate = normalize.instantiate;
const variable = normalize.variable;
const push = normalize.push;
const make = normalize.make;

pub const Error = Allocator.Error || error{
    /// The term's type differs from the expected one.
    TypeMismatch,
    /// The term in function position does not have a function type.
    NotAFunction,
    /// The term is used as a type but is not one.
    NotAType,
    /// A binder is used more or fewer times than its multiplicity allows.
    /// Provisional name.
    MultiplicityMismatch,
    /// `Type1` is used where its type would be needed.
    Type1HasNoType,
    /// The term needs an expected type, as a lambda does.
    CannotInfer,
    /// The facts in scope do not prove a hole's type.
    UnfilledHole,
    /// The arithmetic procedure stopped at a limit before it could decide
    /// whether the facts prove a hole's type.
    GaveUp,
    /// A field access on a value whose type has no field of that name.
    NoSuchField,
};

/// The binders in scope: their values and their types, innermost first,
/// and how their uses here count.
pub const Context = struct {
    env: normalize.Env = null,
    types: normalize.Env = null,
    depth: u32 = 0,
    /// Whether uses here are erased, as in a type, and so not counted.
    erased: bool = false,
    /// Each use here of a binder below this level counts as many uses, as in
    /// an argument that a function may use many times.
    many_below: u32 = 0,
    /// Where `check` records each hole the facts do not prove, instead of
    /// failing with `UnfilledHole` or `GaveUp`. Allocated from the core's
    /// arena.
    unfilled: ?*std.ArrayList(Unfilled) = null,
    /// What the prongs around this place say of their scrutinees, innermost
    /// first. Provisional name.
    known: ?*const Known = null,

    pub const empty: Context = .{};

    /// `ctx` with one more binder, of type `ty` and value `value`, not yet
    /// used.
    fn bind(ctx: Context, c: *Core, value: *const Value, ty: *const Value) Allocator.Error!Context {
        try c.uses.resize(c.arena, ctx.depth + 1);
        c.uses.items[ctx.depth] = .zero;
        var inner = ctx;
        inner.env = try push(c, ctx.env, value);
        inner.types = try push(c, ctx.types, ty);
        inner.depth = ctx.depth + 1;
        return inner;
    }

    /// `ctx` for a part whose uses count `q` times each.
    fn scaled(ctx: Context, q: Multiplicity) Context {
        var inner = ctx;
        switch (q) {
            .zero => inner.erased = true,
            .one => {},
            .many => inner.many_below = ctx.depth,
        }
        return inner;
    }

    /// `ctx` with one more binder whose value is unknown.
    fn assume(ctx: Context, c: *Core, ty: *const Value) Allocator.Error!Context {
        return ctx.bind(c, try variable(c, ctx.depth), ty);
    }
};

/// That `scrutinee` is `variant` with `payload`. Provisional name.
const Known = struct { scrutinee: *const Value, variant: []const u8, payload: *const Value, next: ?*const Known };

/// What `ctx` knows of `scrutinee`, if a prong around this place takes one
/// of its variants.
fn knownOf(c: *Core, ctx: Context, scrutinee: *const Value) Allocator.Error!?*const Known {
    var known = ctx.known;
    while (known) |k| : (known = k.next) {
        if (try convertible(c, ctx.depth, k.scrutinee, scrutinee)) return k;
    }
    return null;
}

/// Whether two `switch`es on values such as `s` may take the same prong: a
/// comparison of integers is a fact instead, and tells more.
fn repeats(s: *const Value) bool {
    if (s.* != .neutral) return false;
    return switch (s.neutral.head) {
        .builtin => |b| switch (b) {
            .decideLt, .decideLe, .decideEq => false,
            else => true,
        },
        else => true,
    };
}

/// A hole whose type the facts in scope do not prove. Provisional name.
pub const Unfilled = struct {
    /// The hole's number, as `Node.hole` gives it.
    hole: u32,
    /// The hole's type, under `depth` binders.
    goal: *const Value,
    depth: u32,
    /// The type of each binder in scope, by level: the facts the procedure
    /// was given.
    scope: []const *const Value,
    /// Whether each binder stands for a hole: its fact is a claim of the
    /// program, such as an index in bounds, and not one that a test shows.
    claims: []const bool,
    /// What the procedure knew about the goal. When it gave up, the facts
    /// related to the goal, and no values.
    why: arith.Unproven,
    /// Whether the procedure stopped at a limit before it could decide.
    gave_up: bool = false,
};

pub fn infer(c: *Core, ctx: Context, t: Term) Error!*const Value {
    const outer = timing.enter(.check);
    defer timing.leave(outer);
    switch (c.get(t)) {
        .sort => |s| return switch (s) {
            .type0 => normalize.sortValue(.type1),
            .type1 => error.Type1HasNoType,
        },
        .variable => |i| {
            var cell = ctx.types.?;
            for (0..i) |_| cell = cell.next.?;
            if (!ctx.erased) {
                const level = ctx.depth - 1 - i;
                const used = &c.uses.items[level];
                used.* = if (used.* == .zero and level >= ctx.many_below) .one else .many;
            }
            return cell.value;
        },
        .pi => |n| {
            const domain_sort = try sortOf(c, ctx, n.domain);
            const inner = try ctx.assume(c, try eval(c, ctx.env, n.domain));
            const codomain_sort = try sortOf(c, inner, n.codomain);
            const larger: core.Sort = if (domain_sort == .type1 or codomain_sort == .type1) .type1 else .type0;
            return normalize.sortValue(larger);
        },
        .app => |n| {
            const func_ty = try infer(c, ctx, n.func);
            if (func_ty.* != .pi) return error.NotAFunction;
            const pi = func_ty.pi;
            try check(c, ctx.scaled(c.get(pi.term).pi.multiplicity), n.arg, pi.domain);
            return instantiate(c, normalize.codomainOf(c, func_ty), try eval(c, ctx.env, n.arg));
        },
        .let => |n| {
            const value_ty = try infer(c, ctx.scaled(n.multiplicity), n.value);
            const value = try eval(c, ctx.env, n.value);
            if (!std.mem.eql(u8, n.name, "_")) try c.named_values.put(c.arena, value, n.name);
            const ty = try infer(c, try ctx.bind(c, value, value_ty), n.body);
            try release(c, ctx, n.multiplicity);
            return ty;
        },
        .ann => |n| {
            // `Type1` has no type, but it is a type: the type of `Type`.
            if (c.get(n.ty) != .sort or c.get(n.ty).sort != .type1) _ = try sortOf(c, ctx, n.ty);
            const ty = try eval(c, ctx.env, n.ty);
            try check(c, ctx, n.term, ty);
            return ty;
        },
        .lambda, .hole, .record, .inject => return error.CannotInfer,
        .rec => |n| {
            // The body runs once for each call, so each use in it of a
            // binder outside counts as many. It calls itself through an
            // unknown value of its type, so checking it never unfolds it.
            // The measure is not checked: the translation proves that each
            // loop's measure decreases with holes (design D5).
            _ = try sortOf(c, ctx, n.ty);
            const ty = try eval(c, ctx.env, n.ty);
            try check(c, try ctx.scaled(.many).assume(c, ty), n.body, ty);
            return ty;
        },
        .int => return normalize.constant(c, .Int),
        .named => return normalize.sortValue(.type0),
        .builtin => |b| return eval(c, null, try builtinType(c, b)),
        // A record or sum type lives in the largest sort of its members.
        .record_type, .sum_type => |fields| {
            var larger: core.Sort = .type0;
            for (fields) |f| {
                if (try sortOf(c, ctx, f.term) == .type1) larger = .type1;
            }
            return normalize.sortValue(larger);
        },
        .field => |n| {
            const ty = try expose(c, try infer(c, ctx.scaled(.many), n.record));
            if (ty.* != .record_type) return error.NoSuchField;
            return normalize.find(ty.record_type, n.name) orelse error.NoSuchField;
        },
        .match => |n| {
            if (n.multiplicity == .zero and !ctx.erased and n.branches.len > 0) return error.MultiplicityMismatch;
            const ty = try expose(c, try infer(c, ctx.scaled(n.multiplicity), n.scrutinee));
            if (ty.* != .sum_type) return error.TypeMismatch;
            const variants = ty.sum_type;
            _ = try sortOf(c, try ctx.assume(c, ty), n.motive);
            if (n.branches.len != variants.len) return error.TypeMismatch;
            const scrutinee = try eval(c, ctx.env, n.scrutinee);
            const tracked = repeats(scrutinee);
            if (tracked) if (try knownOf(c, ctx, scrutinee)) |k| for (n.branches, variants) |b, v| {
                if (!std.mem.eql(u8, b.name, v.name)) return error.TypeMismatch;
                if (!std.mem.eql(u8, b.name, k.variant)) continue;
                const injected = try make(c, .{ .inject = .{ .name = v.name, .payload = k.payload } });
                const goal = try eval(c, try push(c, ctx.env, injected), n.motive);
                try check(c, try ctx.bind(c, k.payload, v.value), b.body, goal);
                const unit = v.value.* == .record_type and v.value.record_type.len == 0;
                try release(c, ctx, if (unit) .many else n.multiplicity);
                return eval(c, try push(c, ctx.env, scrutinee), n.motive);
            };
            // Each prong starts from the uses before it, and the uses after
            // the switch join those of the prongs.
            const before = try c.arena.dupe(Multiplicity, c.uses.items[0..ctx.depth]);
            const joined = try c.arena.dupe(Multiplicity, before);
            for (n.branches, variants, 0..) |b, v, i| {
                if (!std.mem.eql(u8, b.name, v.name)) return error.TypeMismatch;
                // The branch proves the motive for this variant applied to its
                // payload. A payload of type `struct {}` is `.{}`, its one value.
                const unit = v.value.* == .record_type and v.value.record_type.len == 0;
                const payload = if (unit) try make(c, .{ .record = &.{} }) else try variable(c, ctx.depth);
                const injected = try make(c, .{ .inject = .{ .name = v.name, .payload = payload } });
                const goal = try eval(c, try push(c, ctx.env, injected), n.motive);
                @memcpy(c.uses.items[0..ctx.depth], before);
                var inner = try ctx.bind(c, payload, v.value);
                if (tracked) {
                    const k = try c.arena.create(Known);
                    k.* = .{ .scrutinee = scrutinee, .variant = v.name, .payload = payload, .next = ctx.known };
                    inner.known = k;
                }
                try check(c, inner, b.body, goal);
                try release(c, ctx, if (unit) .many else n.multiplicity);
                for (joined, c.uses.items[0..ctx.depth]) |*j, u| {
                    if (i == 0 or j.* == u) j.* = u else j.* = .many;
                }
            }
            @memcpy(c.uses.items[0..ctx.depth], joined);
            return eval(c, try push(c, ctx.env, scrutinee), n.motive);
        },
    }
}

/// The type of built-in `b`, a closed term.
pub fn builtinType(c: *Core, b: core.Builtin) Allocator.Error!Term {
    if (c.builtin_types.get(b)) |t| return t;
    const t = syntax.parse(c, typeSource(b)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.SyntaxError, error.UnknownName => unreachable, // tests read every entry
    };
    c.builtin_types.set(b, t);
    return t;
}

fn typeSource(b: core.Builtin) []const u8 {
    return switch (b) {
        .Int => "Type",
        .add, .sub, .mul, .divTrunc, .divFloor, .shl, .shr => "(1 x: Int) -> (1 y: Int) -> Int",
        .div => "(1 x: Int) -> (1 d: Int) -> (0 p: le(0, x)) -> (0 q: lt(0, d)) -> {r: Int | struct { low: le(0, r), high: le(r, x), floor: le(mul(r, d), x), ceil: lt(x, add(mul(r, d), d)) }}",
        .floorDiv => "(1 x: Int) -> (1 d: Int) -> (0 q: lt(0, d)) -> {k: Int | struct { floor: le(mul(k, d), x), ceil: lt(x, add(mul(k, d), d)) }}",
        .fit => "(0 lo: Int) -> (0 hi: Int) -> (1 v: Int) -> {r: Int | union(enum) { within: struct { low: le(lo, r), high: le(r, hi) }, empty: lt(hi, lo) }}",
        .min => "(1 x: Int) -> (1 y: Int) -> {r: Int | struct { left: le(r, x), right: le(r, y), either: union(enum) { left: Eq(Int, r, x), right: Eq(Int, r, y) } }}",
        .max => "(1 x: Int) -> (1 y: Int) -> {r: Int | struct { left: le(x, r), right: le(y, r), either: union(enum) { left: Eq(Int, r, x), right: Eq(Int, r, y) } }}",
        .Float => "(0 bits: Int) -> Type",
        .fadd, .fsub, .fmul, .fdiv => "(0 bits: Int) -> (1 x: Float(bits)) -> (1 y: Float(bits)) -> Float(bits)",
        .le, .lt => "(0 x: Int) -> (0 y: Int) -> Type",
        .Eq => "(0 A: Type) -> (0 x: A) -> (0 y: A) -> Type",
        .refl => "(0 A: Type) -> (0 x: A) -> Eq(A, x, x)",
        .rewrite => "(0 A: Type) -> (0 x: A) -> (0 y: A) -> (0 P: A -> Type) -> (0 e: Eq(A, x, y)) -> (1 px: P(x)) -> P(y)",
        .Pair, .Subset => "(0 A: Type) -> (0 P: A -> Type) -> Type",
        .pair => "(0 A: Type) -> (0 B: A -> Type) -> (1 a: A) -> (1 b: B(a)) -> Pair(A, B)",
        .fst => "(0 A: Type) -> (0 B: A -> Type) -> Pair(A, B) -> A",
        .snd => "(0 A: Type) -> (0 B: A -> Type) -> (p: Pair(A, B)) -> B(fst(A, B, p))",
        .refine => "(0 A: Type) -> (0 P: A -> Type) -> (1 a: A) -> (0 p: P(a)) -> Subset(A, P)",
        .value => "(0 A: Type) -> (0 P: A -> Type) -> (1 s: Subset(A, P)) -> A",
        .proof => "(0 A: Type) -> (0 P: A -> Type) -> (0 s: Subset(A, P)) -> P(value(A, P, s))",
        .Slice, .SliceConst, .Ptr, .PtrConst => "(0 T: Type) -> Type",
        .len => "(0 T: Type) -> Slice(T) -> Int",
        .at => "(0 T: Type) -> (s: Slice(T)) -> (0 m: Int) -> (1 i: Int) -> (0 l: le(0, i)) -> (0 u: lt(i, len(T, s))) -> T",
        .load => "(0 T: Type) -> (p: Ptr(T)) -> (0 m: Int) -> T",
        .addr => "(0 T: Type) -> (0 k: Int) -> Ptr(T)",
        .slice => "(0 T: Type) -> (s: Slice(T)) -> (1 a: Int) -> (1 b: Int) -> (0 p: le(0, a)) -> (0 q: le(a, b)) -> (0 r: le(b, len(T, s))) -> {t: Slice(T) | Eq(Int, len(T, t), sub(b, a))}",
        .Array => "(0 n: Int) -> (0 T: Type) -> Type",
        .atArray => "(0 n: Int) -> (0 T: Type) -> (a: Array(n, T)) -> (1 i: Int) -> (0 l: le(0, i)) -> (0 u: lt(i, n)) -> T",
        .Bool, .Empty => "Type",
        .Option => "(0 T: Type) -> Type",
        .Result => "(0 E: Type) -> (0 T: Type) -> Type",
        .absurd => "(0 A: Type) -> (0 e: Empty) -> A",
        .decideLt => "(1 x: Int) -> (1 y: Int) -> union(enum) { false: le(y, x), true: lt(x, y) }",
        .decideLe => "(1 x: Int) -> (1 y: Int) -> union(enum) { false: lt(y, x), true: le(x, y) }",
        .decideEq => "(1 x: Int) -> (1 y: Int) -> union(enum) { false: Eq(Int, x, y) -> Empty, true: Eq(Int, x, y) }",
    };
}

/// Checks that each definition of a type with a name of its own is a type
/// of the smallest sort, as the types it stands for are.
pub fn checkDefinitions(c: *Core) Error!void {
    for (c.definitions.items) |definition| {
        if (try sortOf(c, .empty, definition orelse continue) != .type0) return error.NotAType;
    }
}

/// `Unfilled.claims` for a hole in `ctx`.
fn claims(c: *Core, ctx: Context) Allocator.Error![]const bool {
    const out = try c.arena.alloc(bool, ctx.depth);
    var cell = ctx.env;
    var i = out.len;
    while (i > 0) : (cell = cell.?.next) {
        i -= 1;
        const value = cell.?.value;
        out[i] = value.* == .neutral and value.neutral.head == .hole;
    }
    return out;
}

pub fn check(c: *Core, ctx: Context, t: Term, ty: *const Value) Error!void {
    switch (c.get(t)) {
        .lambda => |n| {
            if (ty.* != .pi) return error.TypeMismatch;
            const pi = ty.pi;
            const inner = try ctx.assume(c, pi.domain);
            const codomain = try instantiate(c, normalize.codomainOf(c, ty), try variable(c, ctx.depth));
            try check(c, inner, n.body, codomain);
            return release(c, ctx, c.get(pi.term).pi.multiplicity);
        },
        .let => |n| {
            const value_ty = try infer(c, ctx.scaled(n.multiplicity), n.value);
            const value = try eval(c, ctx.env, n.value);
            if (!std.mem.eql(u8, n.name, "_")) try c.named_values.put(c.arena, value, n.name);
            try check(c, try ctx.bind(c, value, value_ty), n.body, ty);
            return release(c, ctx, n.multiplicity);
        },
        .hole => |number| {
            // Most holes are proven, and need the facts no more.
            const lists = c.lists orelse c.arena;
            const facts = try lists.alloc(*const Value, ctx.depth);
            defer lists.free(facts);
            var cell = ctx.types;
            for (0..ctx.depth) |i| {
                facts[ctx.depth - 1 - i] = cell.?.value;
                cell = cell.?.next;
            }
            if (c.left.contains(number)) return ctx.unfilled.?.append(c.arena, .{
                .hole = number,
                .goal = ty,
                .depth = ctx.depth,
                .scope = try c.arena.dupe(*const Value, facts),
                .claims = try claims(c, ctx),
                .why = .{ .facts = &.{}, .values = null },
            });
            const why: ?arith.Unproven = if (arith.prove(c, c.arena, ctx.depth, facts, ty, .{})) |verdict| switch (verdict) {
                .proven => return,
                .unproven => |why| why,
            } else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.GaveUp => null,
            };
            // Whatever is claimed holds where no run gets.
            const claimed = try claims(c, ctx);
            if (try arith.contradictory(c, c.arena, ctx.depth, facts, claimed, .{})) return;
            const out = ctx.unfilled orelse return if (why == null) error.GaveUp else error.UnfilledHole;
            const scope = try c.arena.dupe(*const Value, facts);
            try out.append(c.arena, .{
                .hole = number,
                .goal = ty,
                .depth = ctx.depth,
                .scope = scope,
                .claims = claimed,
                .why = why orelse .{ .facts = try arith.relatedFacts(c, c.arena, ctx.depth, scope, ty), .values = null },
                .gave_up = why == null,
            });
        },
        .record => |fields| {
            const record = try expose(c, ty);
            if (record.* != .record_type or record.record_type.len != fields.len) return error.TypeMismatch;
            for (fields, record.record_type) |f, e| {
                if (!std.mem.eql(u8, f.name, e.name)) return error.TypeMismatch;
                try check(c, ctx, f.term, e.value);
            }
        },
        .inject => |n| {
            const sum = try expose(c, ty);
            if (sum.* != .sum_type) return error.TypeMismatch;
            const payload_ty = normalize.find(sum.sum_type, n.name) orelse return error.TypeMismatch;
            try check(c, ctx, n.payload, payload_ty);
        },
        else => {
            const inferred = try infer(c, ctx, t);
            if (!try convertible(c, ctx.depth, inferred, ty)) return error.TypeMismatch;
        },
    }
}

/// Checks the uses of the binder at level `ctx.depth`, now out of scope,
/// against its multiplicity `q`.
fn release(c: *Core, ctx: Context, q: Multiplicity) Error!void {
    if (ctx.erased) return;
    const used = c.uses.items[ctx.depth];
    const allowed = switch (q) {
        .zero, .one => used == q,
        .many => true,
    };
    if (!allowed) return error.MultiplicityMismatch;
}

/// The sort of `t`, which must be a type. Uses in a type do not count.
fn sortOf(c: *Core, ctx: Context, t: Term) Error!core.Sort {
    const ty = try infer(c, ctx.scaled(.zero), t);
    return switch (ty.*) {
        .sort => |s| s,
        else => error.NotAType,
    };
}

/// Whether `a` and `b` have the same normal form, under `depth` binders. A
/// type with a name of its own is the same as itself and as its definition,
/// not as another name's, as in Zig, so comparing never unfolds without end.
pub fn convertible(c: *Core, depth: u32, a: *const Value, b: *const Value) Allocator.Error!bool {
    // Values share their parts, and one that mentions another twice, as
    // each `x +% y` does, would take exponential time to compare as a tree.
    if (a == b) return true;
    if (a.* == .named and b.* == .named) return a.named == b.named;
    if (b.* == .named) {
        const definition = try expose(c, b);
        return definition.* != .named and try convertible(c, depth, a, definition);
    }
    switch (a.*) {
        .named => {
            const definition = try expose(c, a);
            return definition.* != .named and try convertible(c, depth, definition, b);
        },
        .sort => |s| return b.* == .sort and b.sort == s,
        .int => |n| return if (b.* == .int) b.int.* == n.* else try arith.sameSums(c, depth, a, b) orelse false,
        .pi => |p| {
            if (b.* != .pi or c.get(b.pi.term).pi.multiplicity != c.get(p.term).pi.multiplicity) return false;
            if (!try convertible(c, depth, p.domain, b.pi.domain)) return false;
            const v = try variable(c, depth);
            return convertible(c, depth + 1, try instantiate(c, normalize.codomainOf(c, a), v), try instantiate(c, normalize.codomainOf(c, b), v));
        },
        .lambda => |l| {
            if (b.* != .lambda) return false;
            const v = try variable(c, depth);
            return convertible(c, depth + 1, try instantiate(c, normalize.bodyOf(c, l), v), try instantiate(c, normalize.bodyOf(c, b.lambda), v));
        },
        // The checker rejects recursive definitions for now, so these only
        // match the very same closure.
        .rec => |r| return b.* == .rec and sameClosure(r, b.rec),
        .record_type => |entries| return b.* == .record_type and try sameEntries(c, depth, entries, b.record_type),
        .record => |entries| return b.* == .record and try sameEntries(c, depth, entries, b.record),
        .sum_type => |entries| return b.* == .sum_type and try sameEntries(c, depth, entries, b.sum_type),
        .inject => |n| return b.* == .inject and std.mem.eql(u8, n.name, b.inject.name) and
            try convertible(c, depth, n.payload, b.inject.payload),
        .neutral => |n| {
            if (try arith.sameSums(c, depth, a, b)) |same| return same;
            if (b.* != .neutral) return false;
            const same_head = switch (n.head) {
                .level => |l| b.neutral.head == .level and b.neutral.head.level == l,
                .hole => |h| b.neutral.head == .hole and b.neutral.head.hole == h,
                .rec => |r| b.neutral.head == .rec and sameClosure(r.*, b.neutral.head.rec.*),
                .builtin => |x| b.neutral.head == .builtin and untagged(b.neutral.head.builtin) == untagged(x),
                .field => |f| b.neutral.head == .field and std.mem.eql(u8, f.name, b.neutral.head.field.name) and
                    try convertible(c, depth, f.record, b.neutral.head.field.record),
                .match => |m| b.neutral.head == .match and try sameMatch(c, depth, m.*, b.neutral.head.match.*),
            };
            if (!same_head) return false;
            var x = n.spine;
            var y = b.neutral.spine;
            // Two applications of a built-in that takes proofs are the same
            // value whatever proofs they were given: proofs are erased. The
            // spine lists the last argument first.
            if (n.head == .builtin) {
                const p = proofs(n.head.builtin);
                if (p.count > 0 and normalize.spineLength(x) == p.of and normalize.spineLength(y) == p.of) for (0..p.count) |_| {
                    x = x.?.next;
                    y = y.?.next;
                };
            }
            // The first arguments of some built-ins follow from the others.
            var left: usize = std.math.maxInt(usize);
            if (n.head == .builtin) {
                const i = implied(n.head.builtin);
                if (i.count > 0 and normalize.spineLength(n.spine) == i.of and normalize.spineLength(b.neutral.spine) == i.of) left = normalize.spineLength(x) - i.count;
            }
            while (x != null and y != null) : ({
                x = x.?.next;
                y = y.?.next;
                left -= 1;
            }) {
                if (left == 0) return true;
                if (!try convertible(c, depth, x.?.value, y.?.value)) return false;
            }
            return x == null and y == null;
        },
    }
}

/// How many of the first arguments of the built-in `b` follow from the type
/// of a later one, so that well-typed calls with the same later arguments
/// have the same first ones, and how many arguments it takes in all, as Kind
/// erases them (design D7). Provisional name.
pub fn implied(b: core.Builtin) struct { count: usize, of: usize } {
    return switch (b) {
        .len => .{ .count = 1, .of = 2 },
        .fst, .snd, .value, .proof => .{ .count = 2, .of = 3 },
        .load => .{ .count = 1, .of = 3 },
        .at => .{ .count = 1, .of = 6 },
        .slice => .{ .count = 1, .of = 7 },
        .atArray => .{ .count = 2, .of = 6 },
        else => .{ .count = 0, .of = 0 },
    };
}

/// How many of the arguments of the built-in `b` are proofs, which come
/// last, and how many arguments it takes in all. Provisional name.
pub fn proofs(b: core.Builtin) struct { count: usize, of: usize } {
    return switch (b) {
        .at, .atArray => .{ .count = 2, .of = 6 },
        .slice => .{ .count = 3, .of = 7 },
        .div => .{ .count = 2, .of = 4 },
        .floorDiv => .{ .count = 1, .of = 3 },
        else => .{ .count = 0, .of = 0 },
    };
}

/// Whether two lists of entries have the same names, in order, with
/// convertible values.
fn sameEntries(c: *Core, depth: u32, a: []const normalize.Entry, b: []const normalize.Entry) Allocator.Error!bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.name, y.name)) return false;
        if (!try convertible(c, depth, x.value, y.value)) return false;
    }
    return true;
}

/// Whether two stuck `switch`es have convertible scrutinees and branches.
/// Scrutinees of the same sum type have their branches in the same order.
/// The motives only type the branches: two `switch`es that differ only there
/// give the same result for every injection, so they are not compared.
fn sameMatch(c: *Core, depth: u32, a: anytype, b: @TypeOf(a)) Allocator.Error!bool {
    if (!try convertible(c, depth, a.scrutinee, b.scrutinee)) return false;
    const x = c.get(a.closure.term).match;
    const y = c.get(b.closure.term).match;
    if (x.branches.len != y.branches.len) return false;
    const v = try variable(c, depth);
    for (x.branches, y.branches) |p, q| {
        if (!try convertible(
            c,
            depth + 1,
            try instantiate(c, .{ .env = a.closure.env, .term = p.body }, v),
            try instantiate(c, .{ .env = b.closure.env, .term = q.body }, v),
        )) return false;
    }
    return true;
}

/// `b` without its borrow tag.
pub fn untagged(b: core.Builtin) core.Builtin {
    return switch (b) {
        .SliceConst => .Slice,
        .PtrConst => .Ptr,
        else => b,
    };
}

fn sameClosure(a: normalize.Closure, b: normalize.Closure) bool {
    return a.term == b.term and a.env == b.env;
}
