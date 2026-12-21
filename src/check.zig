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

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const normalize = @import("normalize.zig");
const syntax = @import("syntax.zig");
const Core = core.Core;
const Term = core.Term;
const Value = normalize.Value;
const eval = normalize.eval;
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
    /// `Type1` is used where its type would be needed.
    Type1HasNoType,
    /// The term needs an expected type, as a lambda does.
    CannotInfer,
    /// Holes are filled by the arithmetic procedure, which comes later.
    UnfilledHole,
    /// Recursive definitions are checked once their measures can be.
    Unsupported,
    /// A field access on a value whose type has no field of that name.
    NoSuchField,
};

/// The binders in scope: their values and their types, innermost first.
pub const Context = struct {
    env: normalize.Env = null,
    types: normalize.Env = null,
    depth: u32 = 0,

    pub const empty: Context = .{};

    /// `ctx` with one more binder, of type `ty` and value `value`.
    fn bind(ctx: Context, c: *Core, value: *const Value, ty: *const Value) Allocator.Error!Context {
        return .{
            .env = try push(c, ctx.env, value),
            .types = try push(c, ctx.types, ty),
            .depth = ctx.depth + 1,
        };
    }

    /// `ctx` with one more binder whose value is unknown.
    fn assume(ctx: Context, c: *Core, ty: *const Value) Allocator.Error!Context {
        return ctx.bind(c, try variable(c, ctx.depth), ty);
    }
};

pub fn infer(c: *Core, ctx: Context, t: Term) Error!*const Value {
    switch (c.get(t)) {
        .sort => |s| return switch (s) {
            .type0 => make(c, .{ .sort = .type1 }),
            .type1 => error.Type1HasNoType,
        },
        .variable => |i| {
            var cell = ctx.types.?;
            for (0..i) |_| cell = cell.next.?;
            return cell.value;
        },
        .pi => |n| {
            const domain_sort = try sortOf(c, ctx, n.domain);
            const inner = try ctx.assume(c, try eval(c, ctx.env, n.domain));
            const codomain_sort = try sortOf(c, inner, n.codomain);
            const larger: core.Sort = if (domain_sort == .type1 or codomain_sort == .type1) .type1 else .type0;
            return make(c, .{ .sort = larger });
        },
        .app => |n| {
            const func_ty = try infer(c, ctx, n.func);
            if (func_ty.* != .pi) return error.NotAFunction;
            const pi = func_ty.pi;
            try check(c, ctx, n.arg, pi.domain);
            return instantiate(c, pi.codomain, try eval(c, ctx.env, n.arg));
        },
        .let => |n| {
            const value_ty = try infer(c, ctx, n.value);
            const value = try eval(c, ctx.env, n.value);
            return infer(c, try ctx.bind(c, value, value_ty), n.body);
        },
        .ann => |n| {
            // `Type1` has no type, but it is a type: the type of `Type`.
            if (c.get(n.ty) != .sort or c.get(n.ty).sort != .type1) _ = try sortOf(c, ctx, n.ty);
            const ty = try eval(c, ctx.env, n.ty);
            try check(c, ctx, n.term, ty);
            return ty;
        },
        .lambda, .hole, .record, .inject => return error.CannotInfer,
        .rec => return error.Unsupported,
        .int => return make(c, .{ .neutral = .{ .head = .{ .builtin = .Int }, .spine = null } }),
        .builtin => |b| return eval(c, null, try builtinType(c, b)),
        // A record or sum type lives in the largest sort of its members.
        .record_type, .sum_type => |fields| {
            var larger: core.Sort = .type0;
            for (fields) |f| {
                if (try sortOf(c, ctx, f.term) == .type1) larger = .type1;
            }
            return make(c, .{ .sort = larger });
        },
        .field => |n| {
            const ty = try infer(c, ctx, n.record);
            if (ty.* != .record_type) return error.NoSuchField;
            return normalize.find(ty.record_type, n.name) orelse error.NoSuchField;
        },
        .match => |n| {
            const ty = try infer(c, ctx, n.scrutinee);
            if (ty.* != .sum_type) return error.TypeMismatch;
            const variants = ty.sum_type;
            _ = try sortOf(c, try ctx.assume(c, ty), n.motive);
            if (n.branches.len != variants.len) return error.TypeMismatch;
            for (n.branches, variants) |b, v| {
                if (!std.mem.eql(u8, b.name, v.name)) return error.TypeMismatch;
                // The branch proves the motive for this variant applied to its
                // payload. A payload of type `struct {}` is `.{}`, its one value.
                const unit = v.value.* == .record_type and v.value.record_type.len == 0;
                const payload = if (unit) try make(c, .{ .record = &.{} }) else try variable(c, ctx.depth);
                const injected = try make(c, .{ .inject = .{ .name = v.name, .payload = payload } });
                const goal = try eval(c, try push(c, ctx.env, injected), n.motive);
                try check(c, try ctx.bind(c, payload, v.value), b.body, goal);
            }
            return eval(c, try push(c, ctx.env, try eval(c, ctx.env, n.scrutinee)), n.motive);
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
        .add, .sub, .mul => "Int -> Int -> Int",
        .le, .lt => "Int -> Int -> Type",
        .Eq => "(A: Type) -> A -> A -> Type",
        .refl => "(A: Type) -> (x: A) -> Eq(A, x, x)",
        .rewrite => "(A: Type) -> (x: A) -> (y: A) -> (P: A -> Type) -> Eq(A, x, y) -> P(x) -> P(y)",
        .Pair, .Subset => "(A: Type) -> (A -> Type) -> Type",
        .pair => "(A: Type) -> (B: A -> Type) -> (a: A) -> B(a) -> Pair(A, B)",
        .fst => "(A: Type) -> (B: A -> Type) -> Pair(A, B) -> A",
        .snd => "(A: Type) -> (B: A -> Type) -> (p: Pair(A, B)) -> B(fst(A, B, p))",
        .refine => "(A: Type) -> (P: A -> Type) -> (a: A) -> P(a) -> Subset(A, P)",
        .value => "(A: Type) -> (P: A -> Type) -> Subset(A, P) -> A",
        .proof => "(A: Type) -> (P: A -> Type) -> (s: Subset(A, P)) -> P(value(A, P, s))",
        .Slice, .SliceConst, .Ptr, .PtrConst => "Type -> Type",
        .len => "(T: Type) -> Slice(T) -> Int",
        .at => "(T: Type) -> (s: Slice(T)) -> (i: Int) -> le(0, i) -> lt(i, len(T, s)) -> T",
        .Array => "Int -> Type -> Type",
        .Bool, .Empty => "Type",
        .Option => "Type -> Type",
        .Result => "Type -> Type -> Type",
        .absurd => "(A: Type) -> Empty -> A",
    };
}

pub fn check(c: *Core, ctx: Context, t: Term, ty: *const Value) Error!void {
    switch (c.get(t)) {
        .lambda => |n| {
            if (ty.* != .pi) return error.TypeMismatch;
            const pi = ty.pi;
            const inner = try ctx.assume(c, pi.domain);
            const codomain = try instantiate(c, pi.codomain, try variable(c, ctx.depth));
            return check(c, inner, n.body, codomain);
        },
        .let => |n| {
            const value_ty = try infer(c, ctx, n.value);
            const value = try eval(c, ctx.env, n.value);
            return check(c, try ctx.bind(c, value, value_ty), n.body, ty);
        },
        .hole => return error.UnfilledHole,
        .record => |fields| {
            if (ty.* != .record_type or ty.record_type.len != fields.len) return error.TypeMismatch;
            for (fields, ty.record_type) |f, e| {
                if (!std.mem.eql(u8, f.name, e.name)) return error.TypeMismatch;
                try check(c, ctx, f.term, e.value);
            }
        },
        .inject => |n| {
            if (ty.* != .sum_type) return error.TypeMismatch;
            const payload_ty = normalize.find(ty.sum_type, n.name) orelse return error.TypeMismatch;
            try check(c, ctx, n.payload, payload_ty);
        },
        else => {
            const inferred = try infer(c, ctx, t);
            if (!try convertible(c, ctx.depth, inferred, ty)) return error.TypeMismatch;
        },
    }
}

/// The sort of `t`, which must be a type.
fn sortOf(c: *Core, ctx: Context, t: Term) Error!core.Sort {
    const ty = try infer(c, ctx, t);
    return switch (ty.*) {
        .sort => |s| s,
        else => error.NotAType,
    };
}

/// Whether `a` and `b` have the same normal form, under `depth` binders.
pub fn convertible(c: *Core, depth: u32, a: *const Value, b: *const Value) Allocator.Error!bool {
    switch (a.*) {
        .sort => |s| return b.* == .sort and b.sort == s,
        .int => |n| return b.* == .int and b.int == n,
        .pi => |p| {
            if (b.* != .pi) return false;
            if (!try convertible(c, depth, p.domain, b.pi.domain)) return false;
            const v = try variable(c, depth);
            return convertible(c, depth + 1, try instantiate(c, p.codomain, v), try instantiate(c, b.pi.codomain, v));
        },
        .lambda => |l| {
            if (b.* != .lambda) return false;
            const v = try variable(c, depth);
            return convertible(c, depth + 1, try instantiate(c, l.body, v), try instantiate(c, b.lambda.body, v));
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
            if (b.* != .neutral) return false;
            const same_head = switch (n.head) {
                .level => |l| b.neutral.head == .level and b.neutral.head.level == l,
                .hole => |h| b.neutral.head == .hole and b.neutral.head.hole == h,
                .rec => |r| b.neutral.head == .rec and sameClosure(r, b.neutral.head.rec),
                .builtin => |x| b.neutral.head == .builtin and untagged(b.neutral.head.builtin) == untagged(x),
                .field => |f| b.neutral.head == .field and std.mem.eql(u8, f.name, b.neutral.head.field.name) and
                    try convertible(c, depth, f.record, b.neutral.head.field.record),
                .match => |m| b.neutral.head == .match and try sameMatch(c, depth, m, b.neutral.head.match),
            };
            if (!same_head) return false;
            var x = n.spine;
            var y = b.neutral.spine;
            while (x != null and y != null) : ({
                x = x.?.next;
                y = y.?.next;
            }) {
                if (!try convertible(c, depth, x.?.value, y.?.value)) return false;
            }
            return x == null and y == null;
        },
    }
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
fn untagged(b: core.Builtin) core.Builtin {
    return switch (b) {
        .SliceConst => .Slice,
        .PtrConst => .Ptr,
        else => b,
    };
}

fn sameClosure(a: normalize.Closure, b: normalize.Closure) bool {
    return a.term == b.term and a.env == b.env;
}
