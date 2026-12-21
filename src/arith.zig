//! The arithmetic procedure (design D7): whether the facts in scope prove a
//! goal in linear integer arithmetic. Provisional name.
//!
//! Facts and goals are types. Comparisons on `Int`, which are `le`, `lt`
//! and `Eq(Int, a, b)`, are what it reads; a sum type is a disjunction, a
//! record type a conjunction, and a function into `Empty` a negation. Any
//! other type tells it nothing: as a fact it is ignored, and as a goal it
//! cannot be proven.
//!
//! An `Int` term is linear in its atoms. Atoms are every term that is not a
//! literal, `add`, `sub` or a `mul` with a literal side: variables,
//! `len(T, xs)`, a product of two non-literals such as `mul(a, b)`, and so
//! on. Two atoms are the same when they are convertible.
//!
//! The goal is proven when the facts and the negated goal have no solution.
//! Their disjunctions split into cases, each a set of constraints
//! `c1*x1 + ... + cn*xn <= b`, and Fourier-Motzkin elimination must refute
//! every case. `a < b` is read as `a + 1 <= b`, and a constraint whose
//! coefficients share a factor is divided by it, rounding its bound down.
//! Both are sound only because atoms are integers, and so is every proof;
//! some goals that hold for integers stay unproven.
//!
//! Only facts that share an atom with the goal, directly or through other
//! facts, take part. When the cases or the constraints of a case outgrow
//! their limit, or a coefficient outgrows `i128`, the procedure gives up,
//! which is an error, never a proof.

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const normalize = @import("normalize.zig");
const check = @import("check.zig");
const Core = core.Core;
const Value = normalize.Value;

/// Provisional name.
pub const Limits = struct {
    /// The most constraints one case may hold, at the start and after each
    /// elimination step.
    constraints: usize = 256,
    /// The most cases the disjunctions may split into.
    cases: usize = 64,
};

/// Provisional name.
pub const Verdict = enum { proven, unproven };

pub const Error = Allocator.Error || error{
    /// The procedure stopped at a limit before it could decide. Provisional
    /// name.
    GaveUp,
};

/// Whether `facts` prove `goal`, all of them well-typed types under `depth`
/// binders.
/// `gpa` holds the procedure's own data until it returns.
pub fn prove(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, goal: *const Value, limits: Limits) Error!Verdict {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var p: Prover = .{ .c = c, .arena = arena.allocator(), .depth = depth };

    // The negated goal comes first, and the facts connected to it follow.
    var parts: std.ArrayList(Formula) = .empty;
    try parts.append(p.arena, try p.formula(goal, false));
    const translated = try p.arena.alloc(Formula, facts.len);
    for (facts, translated) |fact, *f| f.* = try p.formula(fact, true);

    const related = try p.arena.alloc(bool, p.atoms.items.len);
    @memset(related, false);
    mark(parts.items[0], related);
    const taken = try p.arena.alloc(bool, facts.len);
    @memset(taken, false);
    var grew = true;
    while (grew) {
        grew = false;
        for (translated, taken) |f, *t| {
            if (t.* or !touches(f, related)) continue;
            t.* = true;
            mark(f, related);
            try parts.append(p.arena, f);
            grew = true;
        }
    }

    const whole: Formula = .{ .all = parts.items };
    if (count(whole, limits.cases) > limits.cases) return error.GaveUp;

    // Constraints hold one column per related atom.
    const column = try p.arena.alloc(u32, related.len);
    var columns: u32 = 0;
    for (related, column) |r, *col| if (r) {
        col.* = columns;
        columns += 1;
    };
    for (try p.cases(whole)) |case| {
        if (case.len > limits.constraints) return error.GaveUp;
        if (!try p.refute(case, column, columns, limits.constraints)) return .unproven;
    }
    return .proven;
}

/// `coefs` times their atoms, summed, `<= bound`.
const Leaf = struct { coefs: []const Coef, bound: i128 };
const Coef = struct { atom: u32, value: i128 };

/// In negation normal form: negations are pushed into the leaves.
const Formula = union(enum) {
    leaf: Leaf,
    /// True when empty.
    all: []const Formula,
    /// False when empty.
    any: []const Formula,
};

/// A linear `Int` term: `coefs` times their atoms, summed, plus `constant`.
const Linear = struct {
    coefs: std.ArrayList(Coef) = .empty,
    constant: i128 = 0,
};

/// A leaf with one coefficient per column.
const Row = struct { coefs: []i128, bound: i128 };

const Prover = struct {
    c: *Core,
    arena: Allocator,
    depth: u32,
    /// Each atom met so far, once, by index.
    atoms: std.ArrayList(*const Value) = .empty,

    /// What type `ty` says, or its negation when `positive` is false.
    fn formula(p: *Prover, ty: *const Value, positive: bool) Error!Formula {
        if (builtinArgs(ty, .le, 2)) |a| return p.compare(a[0], a[1], 0, positive);
        if (builtinArgs(ty, .lt, 2)) |a| return p.compare(a[0], a[1], 1, positive);
        if (builtinArgs(ty, .Eq, 3)) |a| {
            if (a[0].* == .neutral and a[0].neutral.head == .builtin and a[0].neutral.head.builtin == .Int) {
                const both = try p.arena.alloc(Formula, 2);
                both[0] = try p.compare(a[1], a[2], 0, positive);
                both[1] = try p.compare(a[2], a[1], 0, positive);
                return junction(both, positive);
            }
        }
        switch (ty.*) {
            .sum_type => |entries| return junction(try p.formulas(entries, positive), !positive),
            .record_type => |entries| return junction(try p.formulas(entries, positive), positive),
            .pi => |f| {
                const codomain = try normalize.instantiate(p.c, f.codomain, try normalize.variable(p.c, p.depth));
                if (codomain.* == .sum_type and codomain.sum_type.len == 0) return p.formula(f.domain, !positive);
            },
            else => {},
        }
        return .{ .all = &.{} };
    }

    fn formulas(p: *Prover, entries: []const normalize.Entry, positive: bool) Error![]const Formula {
        const out = try p.arena.alloc(Formula, entries.len);
        for (entries, out) |e, *f| f.* = try p.formula(e.value, positive);
        return out;
    }

    /// `a + offset <= b`, or its negation `b + 1 - offset <= a`.
    fn compare(p: *Prover, a: *const Value, b: *const Value, offset: i128, positive: bool) Error!Formula {
        if (!positive) return p.compare(b, a, 1 - offset, true);
        var sum: Linear = .{};
        try p.linear(&sum, a, 1);
        try p.linear(&sum, b, -1);
        return .{ .leaf = .{ .coefs = sum.coefs.items, .bound = try sub(-offset, sum.constant) } };
    }

    /// Adds `k` times the `Int` value `v` to `sum`.
    fn linear(p: *Prover, sum: *Linear, v: *const Value, k: i128) Error!void {
        if (v.* == .int) {
            sum.constant = try add(sum.constant, try mul(k, v.int));
            return;
        }
        if (builtinArgs(v, .add, 2)) |a| {
            try p.linear(sum, a[0], k);
            return p.linear(sum, a[1], k);
        }
        if (builtinArgs(v, .sub, 2)) |a| {
            try p.linear(sum, a[0], k);
            return p.linear(sum, a[1], try sub(0, k));
        }
        if (builtinArgs(v, .mul, 2)) |a| {
            if (a[0].* == .int) return p.linear(sum, a[1], try mul(k, a[0].int));
            if (a[1].* == .int) return p.linear(sum, a[0], try mul(k, a[1].int));
        }
        const id = try p.atom(v);
        for (sum.coefs.items) |*cf| if (cf.atom == id) {
            cf.value = try add(cf.value, k);
            return;
        };
        try sum.coefs.append(p.arena, .{ .atom = id, .value = k });
    }

    fn atom(p: *Prover, v: *const Value) Allocator.Error!u32 {
        for (p.atoms.items, 0..) |a, i| if (try check.convertible(p.c, p.depth, a, v)) return @intCast(i);
        try p.atoms.append(p.arena, v);
        return @intCast(p.atoms.items.len - 1);
    }

    /// The cases `f` splits into, each the leaves of one conjunction.
    fn cases(p: *Prover, f: Formula) Allocator.Error![]const []const Leaf {
        switch (f) {
            .leaf => |l| return p.arena.dupe([]const Leaf, &.{try p.arena.dupe(Leaf, &.{l})}),
            .any => |parts| {
                var out: std.ArrayList([]const Leaf) = .empty;
                for (parts) |part| try out.appendSlice(p.arena, try p.cases(part));
                return out.items;
            },
            .all => |parts| {
                // A part with no cases leaves none, and splitting the parts
                // before it could outgrow the limit.
                for (parts) |part| if (count(part, 0) == 0) return &.{};
                var out: []const []const Leaf = &.{&.{}};
                for (parts) |part| {
                    const choices = try p.cases(part);
                    var next: std.ArrayList([]const Leaf) = .empty;
                    for (out) |prefix| for (choices) |choice| {
                        try next.append(p.arena, try std.mem.concat(p.arena, Leaf, &.{ prefix, choice }));
                    };
                    out = next.items;
                }
                return out;
            },
        }
    }

    /// Whether `leaves` have no solution, by Fourier-Motzkin elimination.
    /// Each step eliminates the atom that leaves the fewest constraints.
    fn refute(p: *Prover, leaves: []const Leaf, column: []const u32, columns: u32, limit: usize) Error!bool {
        var rows: std.ArrayList(Row) = .empty;
        for (leaves) |leaf| {
            const coefs = try p.arena.alloc(i128, columns);
            @memset(coefs, 0);
            for (leaf.coefs) |cf| coefs[column[cf.atom]] = cf.value;
            if (!try keep(p.arena, &rows, .{ .coefs = coefs, .bound = leaf.bound })) return true;
        }
        while (true) {
            var best: ?usize = null;
            var best_size: usize = 0;
            for (0..columns) |j| {
                var up: usize = 0;
                var down: usize = 0;
                for (rows.items) |r| {
                    if (r.coefs[j] > 0) up += 1;
                    if (r.coefs[j] < 0) down += 1;
                }
                if (up + down == 0) continue;
                const size = rows.items.len - up - down + up * down;
                if (best == null or size < best_size) {
                    best = j;
                    best_size = size;
                }
            }
            const j = best orelse return false;
            if (best_size > limit) return error.GaveUp;
            var next: std.ArrayList(Row) = .empty;
            for (rows.items) |r| if (r.coefs[j] == 0) try next.append(p.arena, r);
            for (rows.items) |up| if (up.coefs[j] > 0) for (rows.items) |down| if (down.coefs[j] < 0) {
                if (!try keep(p.arena, &next, try combine(p.arena, up, down, j))) return true;
            };
            rows = next;
        }
    }
};

fn junction(parts: []const Formula, conjunction: bool) Formula {
    return if (conjunction) .{ .all = parts } else .{ .any = parts };
}

/// The `n` arguments of `v` when it is built-in `b`, first argument first.
/// Well-typed facts and `Int` terms apply `b` to all `n` of them.
fn builtinArgs(v: *const Value, b: core.Builtin, comptime n: usize) ?[n]*const Value {
    if (v.* != .neutral or v.neutral.head != .builtin or v.neutral.head.builtin != b) return null;
    var out: [n]*const Value = undefined;
    var spine = v.neutral.spine;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        out[i] = spine.?.value;
        spine = spine.?.next;
    }
    return out;
}

fn mark(f: Formula, related: []bool) void {
    switch (f) {
        .leaf => |l| for (l.coefs) |cf| {
            related[cf.atom] = true;
        },
        .any, .all => |parts| for (parts) |part| mark(part, related),
    }
}

fn touches(f: Formula, related: []const bool) bool {
    return switch (f) {
        .leaf => |l| for (l.coefs) |cf| {
            if (related[cf.atom]) break true;
        } else false,
        .any, .all => |parts| for (parts) |part| {
            if (touches(part, related)) break true;
        } else false,
    };
}

/// How many cases `f` splits into, or `cap + 1` when that is more.
fn count(f: Formula, cap: usize) usize {
    switch (f) {
        .leaf => return 1,
        .any => |parts| {
            var n: usize = 0;
            for (parts) |part| n = @min(cap +| 1, n +| count(part, cap));
            return n;
        },
        .all => |parts| {
            var n: usize = 1;
            for (parts) |part| n = @min(cap +| 1, n *| count(part, cap));
            return n;
        },
    }
}

/// Adds `row` to `rows`, divided by the common factor of its coefficients
/// with its bound rounded down. A row without atoms is left out: false
/// when it has no solution.
fn keep(arena: Allocator, rows: *std.ArrayList(Row), row: Row) Error!bool {
    var g: u128 = 0;
    for (row.coefs) |x| g = gcd(g, @abs(x));
    if (g == 0) return row.bound >= 0;
    var kept = row;
    if (g > 1) {
        const d = std.math.cast(i128, g) orelse return error.GaveUp;
        for (kept.coefs) |*x| x.* = @divExact(x.*, d);
        kept.bound = @divFloor(kept.bound, d);
    }
    try rows.append(arena, kept);
    return true;
}

/// `up` and `down`, with positive and negative coefficients in column `j`,
/// scaled so that column `j` cancels, and added.
fn combine(arena: Allocator, up: Row, down: Row, j: usize) Error!Row {
    const a = up.coefs[j];
    const b = try sub(0, down.coefs[j]);
    // Both are positive i128 values, so their common factor is one too.
    const g: i128 = @intCast(gcd(@abs(a), @abs(b)));
    const scale_up = @divExact(b, g);
    const scale_down = @divExact(a, g);
    const coefs = try arena.alloc(i128, up.coefs.len);
    for (coefs, up.coefs, down.coefs) |*x, u, d| x.* = try add(try mul(scale_up, u), try mul(scale_down, d));
    return .{ .coefs = coefs, .bound = try add(try mul(scale_up, up.bound), try mul(scale_down, down.bound)) };
}

fn gcd(a: u128, b: u128) u128 {
    var x = a;
    var y = b;
    while (y != 0) {
        const r = x % y;
        x = y;
        y = r;
    }
    return x;
}

fn add(a: i128, b: i128) error{GaveUp}!i128 {
    return std.math.add(i128, a, b) catch error.GaveUp;
}

fn sub(a: i128, b: i128) error{GaveUp}!i128 {
    return std.math.sub(i128, a, b) catch error.GaveUp;
}

fn mul(a: i128, b: i128) error{GaveUp}!i128 {
    return std.math.mul(i128, a, b) catch error.GaveUp;
}
