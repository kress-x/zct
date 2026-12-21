//! The normalizer (design D6), by evaluation: terms evaluate to values,
//! where binders become closures, and values read back to terms in normal
//! form. Values are allocated from the core's arena.
//!
//! A recursive definition unfolds one level when applied: inside the
//! unfolded body, its own recursive calls stay folded. Checking only ever
//! needs one level at a time, and stopping there is what keeps it finite.
//! Annotations have no effect on a value and are dropped.
//!
//! A built-in applied to all its arguments reduces when its rule applies:
//! `add`, `sub` and `mul` on two literals, and each eliminator on its
//! constructor. Otherwise it stays a neutral value, as a variable would.

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const Core = core.Core;
const Term = core.Term;

pub const Value = union(enum) {
    sort: core.Sort,
    int: i128,
    pi: struct { name: []const u8, domain: *const Value, codomain: Closure },
    lambda: struct { name: []const u8, body: Closure },
    /// A recursive definition not yet applied; `term` is its `rec` node.
    rec: Closure,
    /// A head that cannot reduce, applied to the arguments in `spine`.
    neutral: struct { head: Head, spine: Spine },
};

/// A term whose free variables take their values from `env`.
pub const Closure = struct { env: Env, term: Term };

/// Values of the enclosing binders, innermost first.
pub const Env = ?*const Cell;
/// Arguments of a neutral value, last argument first.
pub const Spine = ?*const Cell;
pub const Cell = struct { value: *const Value, next: ?*const Cell };

pub const Head = union(enum) {
    /// A variable bound outside the term being evaluated, as a de Bruijn
    /// level: 0 is the outermost binder.
    level: u32,
    /// The `hole` node itself.
    hole: Term,
    /// A recursive call left folded by one-level unfolding; `term` is the
    /// `rec` node.
    rec: Closure,
    builtin: core.Builtin,
};

/// `t` in normal form. `t` must be closed and well typed.
pub fn normalize(c: *Core, t: Term) Allocator.Error!Term {
    return quote(c, 0, try eval(c, null, t));
}

pub fn eval(c: *Core, env: Env, t: Term) Allocator.Error!*const Value {
    return switch (c.get(t)) {
        .sort => |s| make(c, .{ .sort = s }),
        .variable => |i| lookup(env, i),
        .pi => |n| make(c, .{ .pi = .{
            .name = n.name,
            .domain = try eval(c, env, n.domain),
            .codomain = .{ .env = env, .term = n.codomain },
        } }),
        .lambda => |n| make(c, .{ .lambda = .{ .name = n.name, .body = .{ .env = env, .term = n.body } } }),
        .app => |n| apply(c, try eval(c, env, n.func), try eval(c, env, n.arg)),
        .let => |n| eval(c, try push(c, env, try eval(c, env, n.value)), n.body),
        .ann => |n| eval(c, env, n.term),
        .hole => make(c, .{ .neutral = .{ .head = .{ .hole = t }, .spine = null } }),
        .rec => make(c, .{ .rec = .{ .env = env, .term = t } }),
        .int => |n| make(c, .{ .int = n }),
        .builtin => |b| make(c, .{ .neutral = .{ .head = .{ .builtin = b }, .spine = null } }),
    };
}

pub fn apply(c: *Core, func: *const Value, arg: *const Value) Allocator.Error!*const Value {
    return switch (func.*) {
        .lambda => |l| instantiate(c, l.body, arg),
        .neutral => |n| {
            const spine = try push(c, n.spine, arg);
            if (n.head == .builtin) {
                if (try reduce(c, n.head.builtin, spine)) |v| return v;
            }
            return make(c, .{ .neutral = .{ .head = n.head, .spine = spine } });
        },
        .rec => |r| apply(c, try unfold(c, r), arg),
        .sort, .int, .pi => unreachable, // the checker rejects applying these
    };
}

/// Built-in `b` applied to `spine`, reduced if `spine` holds all its
/// arguments and its rule applies; null otherwise.
fn reduce(c: *Core, b: core.Builtin, spine: Spine) Allocator.Error!?*const Value {
    switch (b) {
        .add, .sub, .mul => {
            const args = saturated(spine, 2) orelse return null;
            if (args[0].* != .int or args[1].* != .int) return null;
            const x = args[0].int;
            const y = args[1].int;
            // A result past i128 stays unreduced: still an Int, just not a known one.
            const result = switch (b) {
                .add => std.math.add(i128, x, y),
                .sub => std.math.sub(i128, x, y),
                .mul => std.math.mul(i128, x, y),
                else => unreachable,
            } catch return null;
            return try make(c, .{ .int = result });
        },
        // rewrite(A, x, y, P, refl(A, x), px) is px.
        .rewrite => {
            const args = saturated(spine, 6) orelse return null;
            _ = constructor(args[4], .refl, 2) orelse return null;
            return args[5];
        },
        .fst, .snd => {
            const args = saturated(spine, 3) orelse return null;
            const p = constructor(args[2], .pair, 4) orelse return null;
            return if (b == .fst) p[2] else p[3];
        },
        .value, .proof => {
            const args = saturated(spine, 3) orelse return null;
            const r = constructor(args[2], .refine, 4) orelse return null;
            return if (b == .value) r[2] else r[3];
        },
        else => return null,
    }
}

/// The arguments in `spine`, first argument first, if there are exactly `n`.
fn saturated(spine: Spine, comptime n: usize) ?[n]*const Value {
    var args: [n]*const Value = undefined;
    var cell = spine;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        const next = cell orelse return null;
        args[i] = next.value;
        cell = next.next;
    }
    return if (cell == null) args else null;
}

/// The arguments of `v`, if it is built-in `b` applied to exactly `n`.
fn constructor(v: *const Value, b: core.Builtin, comptime n: usize) ?[n]*const Value {
    if (v.* != .neutral or v.neutral.head != .builtin or v.neutral.head.builtin != b) return null;
    return saturated(v.neutral.spine, n);
}

/// The body of a recursive definition, with its own name bound to itself
/// folded, so recursive calls inside do not unfold again.
pub fn unfold(c: *Core, r: Closure) Allocator.Error!*const Value {
    const folded = try make(c, .{ .neutral = .{ .head = .{ .rec = r }, .spine = null } });
    return eval(c, try push(c, r.env, folded), c.get(r.term).rec.body);
}

/// Reads `v` back as a term, under `depth` enclosing binders.
pub fn quote(c: *Core, depth: u32, v: *const Value) Allocator.Error!Term {
    return switch (v.*) {
        .sort => |s| c.sort(s),
        .int => |n| c.int(n),
        .pi => |p| c.pi(p.name, try quote(c, depth, p.domain), try quoteUnder(c, depth, p.codomain)),
        .lambda => |l| c.lambda(l.name, try quoteUnder(c, depth, l.body)),
        .rec => |r| quoteRec(c, depth, r),
        .neutral => |n| quoteSpine(c, depth, n.head, n.spine),
    };
}

/// Reads back a closure over one more binder, bound to a fresh variable.
fn quoteUnder(c: *Core, depth: u32, closure: Closure) Allocator.Error!Term {
    return quote(c, depth + 1, try instantiate(c, closure, try variable(c, depth)));
}

fn quoteRec(c: *Core, depth: u32, r: Closure) Allocator.Error!Term {
    const node = c.get(r.term).rec;
    return c.rec(
        node.name,
        try quote(c, depth, try eval(c, r.env, node.ty)),
        try quote(c, depth, try eval(c, r.env, node.measure)),
        try quoteUnder(c, depth, .{ .env = r.env, .term = node.body }),
    );
}

fn quoteSpine(c: *Core, depth: u32, head: Head, spine: Spine) Allocator.Error!Term {
    const cell = spine orelse return switch (head) {
        .level => |l| c.variable(depth - 1 - l),
        .hole => |t| t,
        .rec => |r| quoteRec(c, depth, r),
        .builtin => |b| c.builtin(b),
    };
    return c.app(try quoteSpine(c, depth, head, cell.next), try quote(c, depth, cell.value));
}

/// The body of `closure` with its binder bound to `arg`.
pub fn instantiate(c: *Core, closure: Closure, arg: *const Value) Allocator.Error!*const Value {
    return eval(c, try push(c, closure.env, arg), closure.term);
}

/// The variable bound at de Bruijn `level`.
pub fn variable(c: *Core, level: u32) Allocator.Error!*const Value {
    return make(c, .{ .neutral = .{ .head = .{ .level = level }, .spine = null } });
}

fn lookup(env: Env, index: u32) *const Value {
    var cell = env.?; // the checker only evaluates terms whose variables are bound
    for (0..index) |_| cell = cell.next.?;
    return cell.value;
}

pub fn push(c: *Core, list: ?*const Cell, value: *const Value) Allocator.Error!*const Cell {
    const cell = try c.arena.create(Cell);
    cell.* = .{ .value = value, .next = list };
    return cell;
}

pub fn make(c: *Core, value: Value) Allocator.Error!*const Value {
    const v = try c.arena.create(Value);
    v.* = value;
    return v;
}
