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
//! facts, take part. A goal with no atoms, such as `Empty` on a path that
//! must be impossible, holds only when the facts contradict each other, so
//! each group of facts connected through their atoms is tried alone. When the
//! cases or the constraints of a case outgrow their limit, or a coefficient
//! outgrows `Number`, the procedure gives up, which is an error, never a
//! proof.
//!
//! When a case has a solution, going back through its elimination steps
//! gives each atom an integer value, the one nearest 0 that the constraints
//! allow. The values are a counterexample only if the facts and the negated
//! goal evaluate to true on them, each product computed from its factors.

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const normalize = @import("normalize.zig");
const check = @import("check.zig");
const timing = @import("timing.zig");
const Core = core.Core;
const Number = core.Number;
const Value = normalize.Value;

/// Provisional name.
pub const Limits = struct {
    /// The most constraints one case may hold, at the start and after each
    /// elimination step.
    constraints: usize = 256,
    /// The most cases to try while splitting the disjunctions.
    cases: usize = 64,
};

/// Provisional name.
pub const Verdict = union(enum) {
    proven,
    unproven: Unproven,
};

/// What the procedure knew about a goal it could not prove. Provisional name.
pub const Unproven = struct {
    /// The facts that share an atom with the goal, or with the operands of
    /// a product, quotient or shift in it, directly or through other facts,
    /// in the order they were given.
    facts: []const *const Value,
    /// The values, when the procedure finds them, that satisfy the facts
    /// and break the goal.
    values: ?[]const Assignment,
};

/// A value for an atom that the facts or the goal read. Products are left
/// out, since their factors give their values. Provisional name.
pub const Assignment = struct { atom: *const Value, value: Number };

pub const Error = Allocator.Error || error{
    /// The procedure stopped at a limit before it could decide. Provisional
    /// name.
    GaveUp,
};

/// Whether `facts` prove `goal`, all of them well-typed types under `depth`
/// binders.
/// `gpa` holds the procedure's own data until it returns; what it returns
/// is allocated from the core's arena.
pub fn prove(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, goal: *const Value, limits: Limits) Error!Verdict {
    const outer = timing.enter(.arith);
    defer timing.leave(outer);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var p: Prover = .{ .c = c, .arena = arena.allocator(), .depth = depth };

    const negated = try p.formula(goal, false);
    var graph = try p.connections(facts);

    // The negated goal comes first, and the facts connected to it follow.
    var parts: std.ArrayList(Formula) = .empty;
    try parts.append(p.arena, negated);
    try graph.mark(negated);
    if (graph.related.items.len > 0) {
        // The facts about the goal's own atoms prove most goals, and are few.
        try graph.follow(&parts, graph.related.items.len);
        const near = p.decide(parts.items, graph.related.items, limits) catch |err| switch (err) {
            error.GaveUp => null,
            else => |other| return other,
        };
        if (near) |outcome| if (outcome == .refuted) return .proven;
        try graph.connect(&parts);
        const values = switch (try p.decide(parts.items, graph.related.items, limits)) {
            .refuted => return .proven,
            .open => |values| values,
        };
        // The verdict also lists the facts about the operands of a product
        // in the goal, which the decision does not need, since it treats
        // the product as an atom of its own.
        try graph.markOperands();
        try graph.connect(&parts);
        return unproven(c, facts, graph.taken, values);
    }

    // A goal with no atoms, such as `Empty` on a path that must be
    // impossible, holds only when the facts contradict each other, and
    // facts that share no atom cannot. Each group of facts connected
    // through their atoms is tried alone, after the negated goal alone.
    var gave_up = false;
    var seed: usize = 0;
    while (true) {
        if (p.decide(parts.items, graph.related.items, limits)) |outcome| {
            if (outcome == .refuted) return .proven;
        } else |err| switch (err) {
            error.GaveUp => gave_up = true,
            else => |other| return other,
        }
        while (seed < facts.len and graph.taken[seed]) seed += 1;
        if (seed == facts.len) break;
        graph.unmark();
        parts.clearRetainingCapacity();
        try parts.append(p.arena, negated);
        try graph.take(seed, &parts);
        try graph.connect(&parts);
    }
    if (gave_up) return error.GaveUp;
    return unproven(c, facts, graph.taken, null);
}

/// The facts of `facts` that share an atom with `goal`, or with the
/// operands of a product, quotient or shift in it, directly or through
/// other facts, in the order given: those `prove` would have listed, for a
/// note when it gives up. All of them when the goal has no atoms, or when a
/// fact or the goal does not translate. Allocated from the core's arena.
pub fn relatedFacts(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, goal: *const Value) Allocator.Error![]const *const Value {
    const outer = timing.enter(.arith);
    defer timing.leave(outer);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var p: Prover = .{ .c = c, .arena = arena.allocator(), .depth = depth };
    const all = facts;
    const negated = p.formula(goal, false) catch |err| switch (err) {
        error.GaveUp => return all,
        error.OutOfMemory => return error.OutOfMemory,
    };
    var graph = p.connections(facts) catch |err| switch (err) {
        error.GaveUp => return all,
        error.OutOfMemory => return error.OutOfMemory,
    };
    try graph.mark(negated);
    if (graph.related.items.len == 0) return all;
    try graph.markOperands();
    var parts: std.ArrayList(Formula) = .empty;
    try graph.connect(&parts);
    var kept: std.ArrayList(*const Value) = .empty;
    for (facts, graph.taken) |f, t| if (t) try kept.append(c.arena, f);
    return kept.items;
}

/// What the facts below `floor` say about a claim that the facts from
/// `floor` up deny, as on the failing path of an `assert`, but for the
/// `claims` among them, such as an index of it in bounds: the facts below
/// `floor` that share an atom with the denial, or with the operands of a
/// product, quotient or shift in it, directly or through other facts, in
/// the order given, and values that satisfy all of them, when the procedure
/// finds them. Never gives up: at a limit, it gives every fact below
/// `floor` and no values. Allocated from the core's arena.
pub fn denial(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, claims: []const bool, floor: u32, limits: Limits) Allocator.Error!Unproven {
    const outer = timing.enter(.arith);
    defer timing.leave(outer);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var p: Prover = .{ .c = c, .arena = arena.allocator(), .depth = depth };
    var graph = p.connections(facts) catch |err| switch (err) {
        error.GaveUp => return .{ .facts = facts[0..floor], .values = null },
        error.OutOfMemory => return error.OutOfMemory,
    };

    // The denial comes first, and the facts connected to it follow.
    var parts: std.ArrayList(Formula) = .empty;
    for (floor..facts.len) |i| if (!claims[i]) try graph.take(i, &parts);
    try graph.connect(&parts);
    const values = if (p.decide(parts.items, graph.related.items, limits)) |outcome| switch (outcome) {
        .refuted => null,
        .open => |values| values,
    } else |err| switch (err) {
        error.GaveUp => null,
        error.OutOfMemory => return error.OutOfMemory,
    };
    try graph.markOperands();
    try graph.connect(&parts);
    var kept: std.ArrayList(*const Value) = .empty;
    for (facts[0..floor], graph.taken[0..floor]) |f, t| if (t) try kept.append(c.arena, f);
    return .{ .facts = kept.items, .values = values };
}

/// The facts of a goal, and the atoms related to it so far. Finding the
/// facts that share an atom takes a step for each, instead of a pass over
/// all facts: a long function has a thousand, few of them about any one
/// goal. Provisional name.
const Graph = struct {
    p: *Prover,
    facts: []const *const Fact,
    /// The facts related to the goal.
    taken: []bool,
    /// The atoms related to the goal, in the order they were met, and
    /// whether each atom is one.
    related: std.ArrayList(u32) = .empty,
    marked: std.ArrayList(bool),
    /// How many of `related` have had their facts taken.
    followed: usize = 0,
    /// For each atom that had a number when the facts were read, the last
    /// link of a list of the facts that mention it.
    heads: []?u32,
    links: []const Link,

    const Link = struct { fact: u32, next: ?u32 };

    fn markAtom(g: *Graph, atom: u32) Allocator.Error!void {
        if (g.marked.items.len <= atom) try g.marked.appendNTimes(g.p.arena, false, g.p.c.atoms.items.len - g.marked.items.len);
        if (g.marked.items[atom]) return;
        g.marked.items[atom] = true;
        try g.related.append(g.p.arena, atom);
    }

    fn mark(g: *Graph, f: Formula) Allocator.Error!void {
        switch (f) {
            .leaf => |l| for (l.coefs) |cf| try g.markAtom(cf.atom),
            .any, .all => |parts| for (parts) |part| try g.mark(part),
        }
    }

    /// Marks the atoms of the operands of each related product, quotient or
    /// shift, and theirs in turn. A product is an atom of its own, which
    /// shares no atom with the facts about its operands, though those are
    /// about the same variables.
    fn markOperands(g: *Graph) Allocator.Error!void {
        var i: usize = 0;
        while (i < g.related.items.len) : (i += 1) {
            for (operands(g.p.value(g.related.items[i])) orelse continue) |operand| {
                var sum: Linear = .{};
                g.p.linear(&sum, operand, 1) catch |err| switch (err) {
                    error.GaveUp => continue,
                    error.OutOfMemory => return error.OutOfMemory,
                };
                for (sum.coefs.items) |cf| try g.markAtom(cf.atom);
            }
        }
    }

    fn unmark(g: *Graph) void {
        for (g.related.items) |atom| g.marked.items[atom] = false;
        g.related.clearRetainingCapacity();
        g.followed = 0;
    }

    fn take(g: *Graph, i: usize, parts: *std.ArrayList(Formula)) Allocator.Error!void {
        g.taken[i] = true;
        for (g.facts[i].atoms) |atom| try g.markAtom(atom);
        try parts.append(g.p.arena, g.facts[i].formula);
    }

    /// Appends to `parts` each fact not yet taken that shares a related
    /// atom, directly or through other facts, marking its atoms.
    fn connect(g: *Graph, parts: *std.ArrayList(Formula)) Allocator.Error!void {
        while (g.followed < g.related.items.len) try g.follow(parts, g.related.items.len);
    }

    /// Appends to `parts` each fact not yet taken that mentions one of the
    /// first `end` related atoms.
    fn follow(g: *Graph, parts: *std.ArrayList(Formula), end: usize) Allocator.Error!void {
        while (g.followed < end) : (g.followed += 1) {
            const atom = g.related.items[g.followed];
            if (atom >= g.heads.len) continue;
            var link = g.heads[atom];
            while (link) |l| : (link = g.links[l].next) {
                if (!g.taken[g.links[l].fact]) try g.take(g.links[l].fact, parts);
            }
        }
    }
};

/// What a fact says, and the atoms it mentions, each once.
const Fact = struct { formula: Formula, atoms: []const u32 };

/// Whether some formulas have no solution, and if they have one, the values
/// that satisfy them when the procedure finds them.
const Outcome = union(enum) { refuted, open: ?[]const Assignment };

/// The verdict for a goal left unproven, with the `facts` that were `taken`.
fn unproven(c: *Core, facts: []const *const Value, taken: []const bool, values: ?[]const Assignment) Allocator.Error!Verdict {
    var kept: std.ArrayList(*const Value) = .empty;
    for (facts, taken) |f, t| if (t) try kept.append(c.arena, f);
    return .{ .unproven = .{ .facts = kept.items, .values = values } };
}

/// `coefs` times their atoms, summed, `<= bound`.
const Leaf = struct { coefs: []const Coef, bound: Number };
const Coef = struct { atom: u32, value: Number };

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
    constant: Number = 0,
};

/// A leaf with one coefficient per column.
const Row = struct { coefs: []Number, bound: Number };

/// One elimination step: the rows before it, and the column it eliminated.
const Step = struct { rows: []const Row, column: usize };

const Prover = struct {
    c: *Core,
    arena: Allocator,
    depth: u32,

    /// What the fact `ty` says. Each obligation reads the facts of those
    /// before it again, so this is kept for all of them.
    fn fact(p: *Prover, ty: *const Value) Error!*const Fact {
        if (p.c.facts.get(ty)) |f| return @ptrCast(@alignCast(f));
        var kept: Prover = .{ .c = p.c, .arena = p.c.arena, .depth = p.depth };
        const f = try p.c.arena.create(Fact);
        const says = try kept.formula(ty, true);
        var atoms: std.ArrayList(u32) = .empty;
        try mentioned(p.c.arena, &atoms, says);
        f.* = .{ .formula = says, .atoms = atoms.items };
        try p.c.facts.put(p.c.arena, ty, f);
        return f;
    }

    /// What each of `types` says, with no atom related to a goal yet.
    fn connections(p: *Prover, types: []const *const Value) Error!Graph {
        const facts = try p.arena.alloc(*const Fact, types.len);
        var count: usize = 0;
        for (types, facts) |ty, *f| {
            f.* = try p.fact(ty);
            count += f.*.atoms.len;
        }
        const heads = try p.arena.alloc(?u32, p.c.atoms.items.len);
        @memset(heads, null);
        const links = try p.arena.alloc(Graph.Link, count);
        var next: u32 = 0;
        // Backward, so that each list has the first fact first.
        var i = facts.len;
        while (i > 0) {
            i -= 1;
            for (facts[i].atoms) |atom| {
                links[next] = .{ .fact = @intCast(i), .next = heads[atom] };
                heads[atom] = next;
                next += 1;
            }
        }
        const taken = try p.arena.alloc(bool, types.len);
        @memset(taken, false);
        return .{ .p = p, .facts = facts, .taken = taken, .marked = .empty, .heads = heads, .links = links };
    }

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
    fn compare(p: *Prover, a: *const Value, b: *const Value, offset: Number, positive: bool) Error!Formula {
        if (!positive) return p.compare(b, a, 1 - offset, true);
        var sum: Linear = .{};
        try p.linear(&sum, a, 1);
        try p.linear(&sum, b, -1);
        return .{ .leaf = .{ .coefs = sum.coefs.items, .bound = try sub(-offset, sum.constant) } };
    }

    /// Adds `k` times the `Int` value `v` to `sum`.
    fn linear(p: *Prover, sum: *Linear, v: *const Value, k: Number) Error!void {
        if (v.* == .int) {
            sum.constant = try add(sum.constant, try mul(k, v.int));
            return;
        }
        if (try p.form(v)) |f| {
            sum.constant = try add(sum.constant, try mul(k, f.constant));
            for (f.coefs.items) |cf| try p.term(sum, cf.atom, try mul(k, cf.value));
            return;
        }
        return p.term(sum, try p.number(v), k);
    }

    fn term(p: *Prover, sum: *Linear, atom: u32, k: Number) Error!void {
        for (sum.coefs.items) |*cf| if (cf.atom == atom) {
            cf.value = try add(cf.value, k);
            return;
        };
        try sum.coefs.append(p.arena, .{ .atom = atom, .value = k });
    }

    /// The linear form of `v`, if it is a sum, a difference or a product by
    /// a number. It is kept for the function's other obligations: values
    /// share their parts, and `x` twice in each `y = x +% x` of a chain
    /// would take exponential time to read as a tree.
    fn form(p: *Prover, v: *const Value) Error!?*const Linear {
        if (v.* != .neutral or v.neutral.head != .builtin) return null;
        switch (v.neutral.head.builtin) {
            .add, .sub, .mul => {},
            else => return null,
        }
        if (p.c.linear.get(v)) |f| return @ptrCast(@alignCast(f));
        var kept: Prover = .{ .c = p.c, .arena = p.c.arena, .depth = p.depth };
        var sum: Linear = .{};
        if (builtinArgs(v, .add, 2)) |a| {
            try kept.linear(&sum, a[0], 1);
            try kept.linear(&sum, a[1], 1);
        } else if (builtinArgs(v, .sub, 2)) |a| {
            try kept.linear(&sum, a[0], 1);
            try kept.linear(&sum, a[1], -1);
        } else if (builtinArgs(v, .mul, 2)) |a| {
            const n, const x = if (a[0].* == .int) .{ a[0].int, a[1] } else if (a[1].* == .int) .{ a[1].int, a[0] } else return null;
            try kept.linear(&sum, x, n);
        } else return null;
        const f = try p.c.arena.create(Linear);
        f.* = sum;
        try p.c.linear.put(p.c.arena, v, f);
        return f;
    }

    /// The number of the atom `v`, which convertible values share. Whether
    /// two values are convertible does not depend on the facts, so the
    /// numbers are kept for all the obligations of a function.
    fn number(p: *Prover, v: *const Value) Allocator.Error!u32 {
        if (p.c.numbered.get(v)) |n| return n;
        const like = try p.c.like.getOrPutValue(p.c.arena, try shape(p.c, v), .empty);
        const n = for (like.value_ptr.items) |n| {
            if (try check.convertible(p.c, p.depth, p.value(n), v)) break n;
        } else n: {
            const n: u32 = @intCast(p.c.atoms.items.len);
            try p.c.atoms.append(p.c.arena, v);
            try like.value_ptr.append(p.c.arena, n);
            break :n n;
        };
        try p.c.numbered.put(p.c.arena, v, n);
        return n;
    }

    /// The first value met of the atom numbered `n`.
    fn value(p: *const Prover, n: u32) *const Value {
        return @ptrCast(@alignCast(p.c.atoms.items[n]));
    }

    /// Whether `parts`, which read only the `related` atoms, have no
    /// solution.
    fn decide(p: *Prover, parts: []const Formula, related: []const u32, limits: Limits) Error!Outcome {
        // Constraints hold one column per related atom.
        const columns: u32 = @intCast(related.len);
        const column = try p.arena.alloc(?u32, p.c.atoms.items.len);
        @memset(column, null);
        for (related, 0..) |atom, i| column[atom] = @intCast(i);
        var search: Search = .{ .p = p, .column = column, .columns = columns, .limits = limits };
        var case: Case = .{};
        if (!try search.include(&case, .{ .all = parts })) return .refuted;
        const values = switch (try search.solve(case)) {
            .refuted => return .refuted,
            .open => |values| values orelse return .{ .open = null },
        };
        var e: Evaluation = .{ .p = p, .column = column, .values = values };
        const holds = e.holds(.{ .all = parts }) catch |err| switch (err) {
            error.GaveUp => false,
            else => |other| return other,
        };
        if (!holds) return .{ .open = null };
        const out = try p.c.arena.alloc(Assignment, e.read.items.len);
        for (e.read.items, out) |a, *o| o.* = .{ .atom = p.value(a), .value = e.free(a) };
        return .{ .open = out };
    }

    /// Whether `leaves` have no solution, by Fourier-Motzkin elimination.
    /// Each step eliminates the atom that leaves the fewest constraints, and
    /// is added to `steps`.
    fn refute(p: *Prover, leaves: []const Leaf, column: []const ?u32, columns: u32, limit: usize, steps: *std.ArrayList(Step)) Error!bool {
        var rows: std.ArrayList(Row) = .empty;
        for (leaves) |leaf| {
            const coefs = try p.arena.alloc(Number, columns);
            @memset(coefs, 0);
            for (leaf.coefs) |cf| coefs[column[cf.atom].?] = cf.value;
            if (!try keep(p.arena, &rows, .{ .coefs = coefs, .bound = leaf.bound })) return true;
        }
        while (true) {
            // The next column is the one that leaves the fewest rows, within
            // the limit, among those whose elimination is exact if any are:
            // every upper bound on it, or every lower bound, has coefficient
            // 1, so the rows left have an integer solution exactly when the
            // rows before had one. Otherwise only a rational solution is
            // certain, and a contradiction found by integer rounding later,
            // such as `256 * k == 1`, can be missed.
            var best: ?struct { column: usize, size: usize, over: bool, inexact: bool } = null;
            for (0..columns) |j| {
                var up: usize = 0;
                var down: usize = 0;
                var unit_up = true;
                var unit_down = true;
                for (rows.items) |r| {
                    if (r.coefs[j] > 0) {
                        up += 1;
                        unit_up = unit_up and r.coefs[j] == 1;
                    }
                    if (r.coefs[j] < 0) {
                        down += 1;
                        unit_down = unit_down and r.coefs[j] == -1;
                    }
                }
                if (up + down == 0) continue;
                const size = rows.items.len - up - down + up * down;
                const over = size > limit;
                const inexact = !(unit_up or unit_down);
                if (best) |b| {
                    if (over != b.over) {
                        if (over) continue;
                    } else if (inexact != b.inexact) {
                        if (inexact) continue;
                    } else if (size >= b.size) continue;
                }
                best = .{ .column = j, .size = size, .over = over, .inexact = inexact };
            }
            const chosen = best orelse return false;
            const j = chosen.column;
            try steps.append(p.arena, .{ .rows = rows.items, .column = j });
            var next: std.ArrayList(Row) = .empty;
            for (rows.items) |r| if (r.coefs[j] == 0) try next.append(p.arena, r);
            for (rows.items) |up| if (up.coefs[j] > 0) for (rows.items) |down| if (down.coefs[j] < 0) {
                if (!try keep(p.arena, &next, try combine(p.arena, up, down, j))) return true;
                // The estimate counts rows that `keep` merges, so only the
                // rows kept are held to the limit.
                if (next.items.len > limit) return error.GaveUp;
            };
            rows = next;
        }
    }
};

/// A conjunction: constraints, and disjunctions of which one part each must
/// hold too. Provisional name.
const Case = struct {
    leaves: std.ArrayList(Leaf) = .empty,
    disjunctions: std.ArrayList([]const Formula) = .empty,
};

/// Whether a case has a solution. A disjunction is split only when the
/// values found without it break it, so one that says nothing about a goal,
/// such as `a != 3` where `a` is 0, costs nothing, and a branch that is
/// already impossible is left at once. Provisional name.
const Search = struct {
    p: *Prover,
    column: []const ?u32,
    columns: u32,
    limits: Limits,
    /// The conjunctions tried so far.
    tried: usize = 0,

    const Found = union(enum) { refuted, open: ?[]const Number };

    /// Adds `f` to `case`: false if nothing satisfies it.
    fn include(s: *Search, case: *Case, f: Formula) Allocator.Error!bool {
        switch (f) {
            .leaf => |l| try case.leaves.append(s.p.arena, l),
            .all => |parts| for (parts) |part| {
                if (!try s.include(case, part)) return false;
            },
            .any => |parts| switch (parts.len) {
                0 => return false,
                1 => return s.include(case, parts[0]),
                else => try case.disjunctions.append(s.p.arena, parts),
            },
        }
        return true;
    }

    fn solve(s: *Search, case: Case) Error!Found {
        if (s.tried == s.limits.cases or case.leaves.items.len > s.limits.constraints) return error.GaveUp;
        s.tried += 1;
        var steps: std.ArrayList(Step) = .empty;
        if (try s.p.refute(case.leaves.items, s.column, s.columns, s.limits.constraints, &steps)) return .refuted;
        const values = try backSubstitute(s.p.arena, steps.items, s.columns);
        const broken = for (case.disjunctions.items, 0..) |parts, i| {
            if (values == null or !s.satisfied(.{ .any = parts }, values.?)) break i;
        } else return .{ .open = values };
        for (case.disjunctions.items[broken]) |part| {
            var next: Case = .{
                .leaves = try case.leaves.clone(s.p.arena),
                .disjunctions = try case.disjunctions.clone(s.p.arena),
            };
            _ = next.disjunctions.orderedRemove(broken);
            if (!try s.include(&next, part)) continue;
            const found = try s.solve(next);
            if (found == .open) return found;
        }
        return .refuted;
    }

    /// Whether `f` holds where each atom has the value of its column. A sum
    /// that outgrows `Number` counts as one that does not.
    fn satisfied(s: *const Search, f: Formula, values: []const Number) bool {
        switch (f) {
            .leaf => |l| {
                var sum: Number = 0;
                for (l.coefs) |cf| sum = add(sum, mul(cf.value, values[s.column[cf.atom].?]) catch return false) catch return false;
                return sum <= l.bound;
            },
            .all => |parts| {
                for (parts) |part| if (!s.satisfied(part, values)) return false;
                return true;
            },
            .any => |parts| {
                for (parts) |part| if (s.satisfied(part, values)) return true;
                return false;
            },
        }
    }
};

/// Evaluates formulas and `Int` terms, with the values of a case's
/// columns for the free atoms, which are those that are not products.
const Evaluation = struct {
    p: *Prover,
    column: []const ?u32,
    values: []const Number,
    /// The free atoms read so far, by index, each once.
    read: std.ArrayList(u32) = .empty,

    fn holds(e: *Evaluation, f: Formula) Error!bool {
        switch (f) {
            .leaf => |l| {
                var sum: Number = 0;
                for (l.coefs) |cf| sum = try add(sum, try mul(cf.value, try e.term(e.p.value(cf.atom))));
                return sum <= l.bound;
            },
            .all => |parts| {
                for (parts) |part| if (!try e.holds(part)) return false;
                return true;
            },
            .any => |parts| {
                for (parts) |part| if (try e.holds(part)) return true;
                return false;
            },
        }
    }

    fn term(e: *Evaluation, v: *const Value) Error!Number {
        if (v.* == .int) return v.int;
        if (builtinArgs(v, .add, 2)) |a| return add(try e.term(a[0]), try e.term(a[1]));
        if (builtinArgs(v, .sub, 2)) |a| return sub(try e.term(a[0]), try e.term(a[1]));
        if (builtinArgs(v, .mul, 2)) |a| return mul(try e.term(a[0]), try e.term(a[1]));
        const i = try e.p.number(v);
        if (std.mem.indexOfScalar(u32, e.read.items, i) == null) try e.read.append(e.p.arena, i);
        return e.free(i);
    }

    /// The value of free atom `i`: its column's, or 0 when it has none,
    /// as for an atom met only inside a product.
    fn free(e: *const Evaluation, i: u32) Number {
        return if (i < e.column.len) e.values[e.column[i] orelse return 0] else 0;
    }
};

/// Integer values for the columns that satisfy the rows of every step, found
/// by going back from the last step: each eliminated column takes the value
/// nearest 0 between the bounds its rows give it, and any other column 0.
/// Null when a column has no integer between its bounds, or a number
/// outgrows `Number`.
fn backSubstitute(arena: Allocator, steps: []const Step, columns: u32) Allocator.Error!?[]Number {
    const values = try arena.alloc(Number, columns);
    @memset(values, 0);
    var i = steps.len;
    while (i > 0) {
        i -= 1;
        const j = steps[i].column;
        var lo: Number = std.math.minInt(Number);
        var hi: Number = std.math.maxInt(Number);
        for (steps[i].rows) |r| {
            const c = r.coefs[j];
            if (c == 0) continue;
            // c times the value of column j <= rest. Column j is eliminated
            // only once, so its value is still 0 here.
            var rest = r.bound;
            for (r.coefs, values) |k, v| rest = sub(rest, mul(k, v) catch return null) catch return null;
            if (c > 0) {
                hi = @min(hi, std.math.divFloor(Number, rest, c) catch return null);
            } else {
                lo = @max(lo, std.math.divCeil(Number, rest, c) catch return null);
            }
        }
        if (lo > hi) return null;
        values[j] = std.math.clamp(0, lo, hi);
    }
    return values;
}

fn junction(parts: []const Formula, conjunction: bool) Formula {
    return if (conjunction) .{ .all = parts } else .{ .any = parts };
}

/// The `n` arguments of `v` when it is built-in `b`, first argument first.
/// Well-typed facts and `Int` terms apply `b` to all `n` of them.
/// A number that is the same for values that are convertible, and seldom for
/// others: what the value is a variable of, a field of or a call of. Most
/// atoms differ there, and comparing them in full takes most of the time.
fn shape(c: *Core, v: *const Value) Allocator.Error!u64 {
    switch (v.*) {
        .int => |n| return std.hash.int(@as(u64, @truncate(@as(u256, @bitCast(n))))),
        .neutral, .inject, .record => {},
        // A definition and what it stands for are convertible, and only
        // types have names.
        else => return 0,
    }
    // Kept for each value, since values share their parts.
    if (c.shapes.get(v)) |n| return n;
    const n = try shapeOf(c, v);
    try c.shapes.put(c.arena, v, n);
    return n;
}

fn shapeOf(c: *Core, v: *const Value) Allocator.Error!u64 {
    switch (v.*) {
        .neutral => {},
        .inject => |n| return std.hash.Wyhash.hash(0, n.name) +% try shape(c, n.payload),
        .record => |entries| {
            var sum: u64 = entries.len;
            for (entries) |e| sum = sum *% 31 +% try shape(c, e.value);
            return sum;
        },
        else => unreachable,
    }
    const own: u64 = @backingInt(std.meta.activeTag(v.neutral.head));
    const inner: u64 = switch (v.neutral.head) {
        .level => |l| l,
        .builtin => |b| builtin: {
            var sum: u64 = @backingInt(check.untagged(b));
            var spine = v.neutral.spine;
            // The last two arguments of a read are proofs, which may differ.
            if (b == .at or b == .atArray) for (0..2) |_| {
                spine = (spine orelse break).next;
            };
            while (spine) |cell| : (spine = cell.next) sum = sum *% 31 +% try shape(c, cell.value);
            break :builtin sum;
        },
        .field => |f| try shape(c, f.record) +% std.hash.Wyhash.hash(0, f.name),
        .match => |m| try shape(c, m.scrutinee),
        .hole, .rec => 0,
    };
    return (inner *% 31 +% own) *% 0x9e3779b97f4a7c15;
}

/// The two integers that the product, quotient or shift `v` is computed
/// from, if it is one.
fn operands(v: *const Value) ?[2]*const Value {
    if (builtinArgs(v, .div, 4)) |a| return a[0..2].*;
    if (builtinArgs(v, .floorDiv, 3)) |a| return a[0..2].*;
    for ([_]core.Builtin{ .mul, .divTrunc, .divFloor, .shl, .shr }) |b| {
        if (builtinArgs(v, b, 2)) |a| return a;
    }
    return null;
}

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

/// Adds to `atoms` those that `f` mentions, each once.
fn mentioned(arena: Allocator, atoms: *std.ArrayList(u32), f: Formula) Allocator.Error!void {
    switch (f) {
        .leaf => |l| for (l.coefs) |cf| {
            if (std.mem.indexOfScalar(u32, atoms.items, cf.atom) == null) try atoms.append(arena, cf.atom);
        },
        .any, .all => |parts| for (parts) |part| try mentioned(arena, atoms, part),
    }
}

/// Adds `row` to `rows`, divided by the common factor of its coefficients
/// with its bound rounded down, or lowers the bound of the row with the same
/// coefficients. A row without atoms is left out: false when it has no
/// solution.
fn keep(arena: Allocator, rows: *std.ArrayList(Row), row: Row) Error!bool {
    var g: u256 = 0;
    for (row.coefs) |x| g = gcd(g, @abs(x));
    if (g == 0) return row.bound >= 0;
    var kept = row;
    if (g > 1) {
        const d = std.math.cast(Number, g) orelse return error.GaveUp;
        for (kept.coefs) |*x| x.* = @divExact(x.*, d);
        kept.bound = @divFloor(kept.bound, d);
    }
    for (rows.items) |*r| if (std.mem.eql(Number, r.coefs, kept.coefs)) {
        r.bound = @min(r.bound, kept.bound);
        return true;
    };
    try rows.append(arena, kept);
    return true;
}

/// `up` and `down`, with positive and negative coefficients in column `j`,
/// scaled so that column `j` cancels, and added.
fn combine(arena: Allocator, up: Row, down: Row, j: usize) Error!Row {
    const a = up.coefs[j];
    const b = try sub(0, down.coefs[j]);
    // Both are positive numbers, so their common factor is one too.
    const g: Number = @intCast(gcd(@abs(a), @abs(b)));
    const scale_up = @divExact(b, g);
    const scale_down = @divExact(a, g);
    const coefs = try arena.alloc(Number, up.coefs.len);
    for (coefs, up.coefs, down.coefs) |*x, u, d| x.* = try add(try mul(scale_up, u), try mul(scale_down, d));
    return .{ .coefs = coefs, .bound = try add(try mul(scale_up, up.bound), try mul(scale_down, down.bound)) };
}

fn gcd(a: u256, b: u256) u256 {
    var x = a;
    var y = b;
    while (y != 0) {
        const r = x % y;
        x = y;
        y = r;
    }
    return x;
}

fn add(a: Number, b: Number) error{GaveUp}!Number {
    return std.math.add(Number, a, b) catch error.GaveUp;
}

fn sub(a: Number, b: Number) error{GaveUp}!Number {
    return std.math.sub(Number, a, b) catch error.GaveUp;
}

fn mul(a: Number, b: Number) error{GaveUp}!Number {
    return std.math.mul(Number, a, b) catch error.GaveUp;
}
