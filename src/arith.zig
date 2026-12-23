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
//! literal, `add`, `sub` or a `mul` that can be multiplied out: variables,
//! `len(T, xs)`, a product of two atoms such as `mul(a, b)`, and so on. Two
//! atoms are the same when they are convertible.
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
//! Equal arguments give equal results: where a solution gives two atoms the
//! same arguments, such as `xs[i]` and `xs[0]` with `i` at 0, but not the
//! same value, the procedure adds that the arguments differ or the atoms are
//! equal, and tries again.
//!
//! A product is an atom, so linear facts about its factors say nothing about
//! it. When a goal about one stays open, the procedure adds that products of
//! two values that are at least 0 are too, for the facts about the factors
//! where the solution found breaks this, and tries again.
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
    /// The most pairs of atoms to relate because their arguments may be
    /// equal.
    congruences: usize = 8,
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

/// What a call of the procedure allocates until it returns: in the arena that
/// the core keeps for that, or else in one of its own (design D1).
/// Provisional name.
const Scratch = struct {
    kept: ?*std.heap.ArenaAllocator,
    own: std.heap.ArenaAllocator,

    /// Most proofs need far less, and the next one uses it again.
    const max_kept = 8 << 20;

    fn init(c: *Core, gpa: Allocator) Scratch {
        return .{ .kept = c.scratch, .own = .init(gpa) };
    }

    fn allocator(s: *Scratch) Allocator {
        return (s.kept orelse &s.own).allocator();
    }

    fn deinit(s: *Scratch) void {
        if (s.kept) |arena| _ = arena.reset(.{ .retain_with_limit = max_kept });
        s.own.deinit();
    }
};

/// Whether `facts` prove `goal`, all of them well-typed types under `depth`
/// binders.
/// The procedure's own data is in `Core.scratch`, or from `gpa` without one,
/// until it returns; what it returns is allocated from the core's arena.
pub fn prove(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, goal: *const Value, limits: Limits) Error!Verdict {
    const outer = timing.enter(.arith);
    defer timing.leave(outer);
    var scratch: Scratch = .init(c, gpa);
    defer scratch.deinit();
    var p: Prover = .{ .c = c, .arena = scratch.allocator(), .depth = depth };

    const negated = try p.formula(goal, false);
    var graph = try p.connections(facts);
    defer graph.unmark();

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
        const values = switch (try p.settleProducts(&graph, &parts, 1, limits)) {
            .refuted => return .proven,
            .open => |open| open.values,
        };
        // The verdict also lists the facts about the operands of a product,
        // quotient or shift in the goal, which the decision may not have
        // read, since each is an atom of its own.
        try graph.connectOperands(&parts);
        return unproven(c, facts, graph.taken, values);
    }

    // A goal with no atoms, such as `Empty` on a path that must be
    // impossible, holds only when the facts contradict each other, and
    // facts that share no atom cannot. One that says nothing contradicts
    // nothing, so it starts no group. Each group of facts connected
    // through their atoms is tried alone, after the negated goal alone.
    // Equal arguments may still bring in the facts of another group.
    var gave_up = false;
    var seed: usize = 0;
    const tried = try p.arena.alloc(bool, facts.len);
    @memset(tried, false);
    while (true) {
        if (p.settleProducts(&graph, &parts, parts.items.len, limits)) |outcome| {
            if (outcome == .refuted) return .proven;
        } else |err| switch (err) {
            error.GaveUp => gave_up = true,
            else => |other| return other,
        }
        for (tried, graph.taken) |*t, taken| t.* = t.* or taken;
        while (seed < facts.len and (tried[seed] or vacuous(graph.facts[seed].formula))) seed += 1;
        if (seed == facts.len) break;
        graph.unmark();
        @memset(graph.taken, false);
        parts.clearRetainingCapacity();
        try parts.append(p.arena, negated);
        try graph.take(seed, &parts);
        try graph.connect(&parts);
    }
    if (gave_up) return error.GaveUp;
    return unproven(c, facts, tried, null);
}

/// Whether the facts of `facts` that are not `claims`, which may be false,
/// contradict each other, so that no run reaches this place, whatever is
/// claimed there. False at a limit. Only facts after those that the last
/// call for them found to agree start a search. Provisional name.
pub fn contradictory(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, claims: []const bool, limits: Limits) Allocator.Error!bool {
    const outer = timing.enter(.arith);
    defer timing.leave(outer);
    var scratch: Scratch = .init(c, gpa);
    defer scratch.deinit();
    var p: Prover = .{ .c = c, .arena = scratch.allocator(), .depth = depth };
    var graph = p.connections(facts) catch |err| switch (err) {
        error.GaveUp => return false,
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer graph.unmark();
    const tried = try p.arena.dupe(bool, claims);
    var parts: std.ArrayList(Formula) = .empty;
    for (c.fact_index.consistent..facts.len) |seed| {
        if (tried[seed] or vacuous(graph.facts[seed].formula)) continue;
        graph.unmark();
        // A claim counts as taken, so that no search takes it.
        @memcpy(graph.taken, claims);
        parts.clearRetainingCapacity();
        try graph.take(seed, &parts);
        try graph.connect(&parts);
        for (tried, graph.taken) |*t, taken| t.* = t.* or taken;
        const outcome = p.decide(parts.items, graph.related.items, limits) catch |err| switch (err) {
            error.GaveUp => continue,
            error.OutOfMemory => return error.OutOfMemory,
        };
        if (outcome == .refuted) return true;
    }
    c.fact_index.consistent = facts.len;
    return false;
}

/// The facts of `facts` that share an atom with `goal`, or with the
/// operands of a product, quotient or shift in it, directly or through
/// other facts, in the order given: those `prove` would have listed, for a
/// note when it gives up. All of them when the goal has no atoms, or when a
/// fact or the goal does not translate. Allocated from the core's arena.
pub fn relatedFacts(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, goal: *const Value) Allocator.Error![]const *const Value {
    const outer = timing.enter(.arith);
    defer timing.leave(outer);
    var scratch: Scratch = .init(c, gpa);
    defer scratch.deinit();
    var p: Prover = .{ .c = c, .arena = scratch.allocator(), .depth = depth };
    const all = facts;
    const negated = p.formula(goal, false) catch |err| switch (err) {
        error.GaveUp => return all,
        error.OutOfMemory => return error.OutOfMemory,
    };
    var graph = p.connections(facts) catch |err| switch (err) {
        error.GaveUp => return all,
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer graph.unmark();
    try graph.mark(negated);
    if (graph.related.items.len == 0) return all;
    var parts: std.ArrayList(Formula) = .empty;
    try graph.connectOperands(&parts);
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
    var scratch: Scratch = .init(c, gpa);
    defer scratch.deinit();
    var p: Prover = .{ .c = c, .arena = scratch.allocator(), .depth = depth };
    var graph = p.connections(facts) catch |err| switch (err) {
        error.GaveUp => return .{ .facts = facts[0..floor], .values = null },
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer graph.unmark();

    // The denial comes first, and the facts connected to it follow.
    var parts: std.ArrayList(Formula) = .empty;
    for (floor..facts.len) |i| if (!claims[i]) try graph.take(i, &parts);
    const own = parts.items.len;
    try graph.connect(&parts);
    const values = if (p.settleProducts(&graph, &parts, own, limits)) |outcome| switch (outcome) {
        .refuted => null,
        .open => |open| open.values,
    } else |err| switch (err) {
        error.GaveUp => null,
        error.OutOfMemory => return error.OutOfMemory,
    };
    try graph.connectOperands(&parts);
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
    /// The atoms related to the goal, in the order they were met. The place
    /// of each here is its entry in `Core.columns` until `unmark`.
    related: std.ArrayList(u32) = .empty,
    /// How many of `related` have had their facts taken.
    followed: usize = 0,
    fn markAtom(g: *Graph, atom: u32) Allocator.Error!void {
        const columns = try columnsOf(g.p.c);
        if (columns[atom] != null) return;
        columns[atom] = @intCast(g.related.items.len);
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
        for (g.related.items) |atom| g.p.c.columns.items[atom] = null;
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

    /// `connect`, with the operands of each related product, quotient or
    /// shift, and of those that the facts about them bring in.
    fn connectOperands(g: *Graph, parts: *std.ArrayList(Formula)) Allocator.Error!void {
        while (true) {
            const before = g.related.items.len;
            try g.markOperands();
            try g.connect(parts);
            if (g.related.items.len == before) return;
        }
    }

    /// Appends to `parts` each fact not yet taken that mentions one of the
    /// first `end` related atoms.
    fn follow(g: *Graph, parts: *std.ArrayList(Formula), end: usize) Allocator.Error!void {
        while (g.followed < end) : (g.followed += 1) {
            const index = &g.p.c.fact_index;
            var link = firstMention(index, g.related.items[g.followed]);
            while (link) |l| : (link = index.links.items[l].next) {
                const i = index.links.items[l].fact;
                if (!g.taken[i]) try g.take(i, parts);
            }
        }
    }
};

fn orderOf(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

/// The first link of the facts that mention `atom`, if one does.
fn firstMention(index: *const core.FactIndex, atom: u32) ?u32 {
    return if (atom < index.lists.items.len) (index.lists.items[atom] orelse return null).first else null;
}

/// `Core.columns` with an entry for each atom there is.
fn columnsOf(c: *Core) Allocator.Error![]?u32 {
    try c.columns.appendNTimes(c.arena, null, c.atoms.items.len - c.columns.items.len);
    return c.columns.items;
}

/// What a fact says, and the atoms it mentions, each once.
const Fact = struct { formula: Formula, atoms: []const u32 };

/// Whether some formulas have no solution, and if they have one, the values
/// that satisfy them when the procedure finds them. `model` holds those of
/// the constraints alone, where each product is an atom of its own.
const Outcome = union(enum) {
    refuted,
    open: struct { values: ?[]const Assignment = null, model: ?Model = null },
};

/// A value for each atom that had a column when it was found, as long as
/// the graph keeps the columns it gave out. Provisional name.
const Model = struct {
    column: []const ?u32,
    values: []const Number,

    fn get(m: Model, atom: u32) ?Number {
        const column = if (atom < m.column.len) m.column[atom] orelse return null else return null;
        return if (column < m.values.len) m.values[column] else null;
    }

    /// 0 for an atom that nothing says anything about.
    fn of(m: Model, atom: u32) Number {
        return m.get(atom) orelse 0;
    }
};

/// The verdict for a goal left unproven, with the `facts` that were `taken`.
/// What facts say of an integer. Provisional name.
pub const Known = struct {
    of: *const Value,
    /// Those that share an atom with it, directly or through others, in the
    /// order they were given.
    facts: []const *const Value,
    /// Its value, when they allow only one.
    value: ?Number,
};

/// What `facts` say of `a`, where `goal` is `a < a`. Such a goal holds only
/// if the facts contradict each other, and keeps `a`. Null if it is another
/// goal. Provisional name.
pub fn known(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, goal: *const Value) Allocator.Error!?Known {
    const a = (builtinArgs(goal, .lt, 2) orelse return null)[0];
    if (a.* == .int) return .{ .of = a, .facts = &.{}, .value = a.int.* };
    const zero = try integer(c, 0);
    const related = try relatedFacts(c, gpa, depth, facts, try applied(c, .le, &.{ a, zero }));
    const only = onlyValue(c, gpa, depth, related, a, zero) catch |err| switch (err) {
        error.GaveUp => null,
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .of = a, .facts = related, .value = only };
}

/// The only value of `a` that `facts` allow, if there is just one: that of
/// a counterexample to `a <= 0`, or else to `a > 0`, once proven.
fn onlyValue(c: *Core, gpa: Allocator, depth: u32, facts: []const *const Value, a: *const Value, zero: *const Value) Error!?Number {
    // A counterexample gives the values of atoms, so `a` gets one.
    const atom = try normalize.variable(c, depth);
    const int = try applied(c, .Int, &.{});
    const all = try std.mem.concat(c.arena, *const Value, &.{ facts, &.{ int, try applied(c, .Eq, &.{ int, atom, a }) } });
    const values = for ([_]*const Value{ try applied(c, .le, &.{ atom, zero }), try applied(c, .lt, &.{ zero, atom }) }) |goal| {
        switch (try prove(c, gpa, depth + 1, all, goal, .{})) {
            .proven => {},
            .unproven => |u| break u.values orelse return null,
        }
    } else return null;
    const found = for (values) |v| {
        if (v.atom == atom) break v.value;
    } else return null;
    const value = try integer(c, found);
    for ([_][2]*const Value{ .{ atom, value }, .{ value, atom } }) |sides| {
        if (try prove(c, gpa, depth + 1, all, try applied(c, .le, &sides), .{}) != .proven) return null;
    }
    return found;
}

fn integer(c: *Core, n: Number) Allocator.Error!*const Value {
    const p = try c.arena.create(Number);
    p.* = n;
    return normalize.make(c, .{ .int = p });
}

fn applied(c: *Core, b: core.Builtin, args: []const *const Value) Allocator.Error!*const Value {
    var v = try normalize.eval(c, null, try c.builtin(b));
    for (args) |arg| v = try normalize.apply(c, v, arg);
    return v;
}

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

/// The atom that `sum` is, if it is one.
fn loneAtom(sum: Linear) ?u32 {
    const coefs = sum.coefs.items;
    return if (sum.constant == 0 and coefs.len == 1 and coefs[0].value == 1) coefs[0].atom else null;
}

/// A leaf with one coefficient per column.
const Row = struct { coefs: []Number, bound: Number };

/// One elimination step: the rows before it, and the column it eliminated.
const Step = struct { rows: []const Row, column: usize };

/// The most products of two atoms that a product is multiplied out into.
/// Provisional name.
const max_monomials = 16;
/// How often to multiply facts when a goal about a product stays open, and
/// the most products of two facts to add each time. Provisional names.
const product_rounds = 2;
const max_products = 24;

/// In `Core.linear`, for a product that is an atom itself.
const no_form: Linear = .{};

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

    /// What each of `types` says, with no atom related to a goal yet. Only
    /// the facts after those that the last goal had too are read.
    fn connections(p: *Prover, types: []const *const Value) Error!Graph {
        const m = &p.c.fact_index;
        const both = @min(types.len, m.types.items.len);
        const shared = for (types[0..both], m.types.items[0..both], 0..) |x, y, i| {
            if (@as(*const anyopaque, x) != y) break i;
        } else both;
        while (m.links.items.len > 0 and m.links.items[m.links.items.len - 1].fact >= shared) {
            const link = m.links.pop().?;
            const list = &m.lists.items[link.atom];
            if (link.previous) |previous| {
                m.links.items[previous].next = null;
                list.*.?.last = previous;
            } else {
                list.* = null;
                if (p.c.forms.items[link.atom]) |outline| {
                    const alike = p.c.alike.getPtr(outline).?;
                    _ = alike.orderedRemove(std.sort.lowerBound(u32, alike.items, link.atom, orderOf));
                }
            }
        }
        m.consistent = @min(m.consistent, shared);
        m.types.shrinkRetainingCapacity(shared);
        m.facts.shrinkRetainingCapacity(shared);
        for (types[shared..], shared..) |ty, i| {
            const f = try p.fact(ty);
            try m.lists.appendNTimes(p.c.arena, null, p.c.atoms.items.len - m.lists.items.len);
            for (f.atoms) |atom| {
                const link: u32 = @intCast(m.links.items.len);
                const list = &m.lists.items[atom];
                try m.links.append(p.c.arena, .{ .fact = @intCast(i), .atom = atom, .previous = if (list.*) |l| l.last else null });
                if (list.*) |*l| {
                    m.links.items[l.last].next = link;
                    l.last = link;
                } else {
                    list.* = .{ .first = link, .last = link };
                    if (p.c.forms.items[atom]) |outline| {
                        const alike = try p.c.alike.getOrPutValue(p.c.arena, outline, .empty);
                        try alike.value_ptr.insert(p.c.arena, std.sort.lowerBound(u32, alike.value_ptr.items, atom, orderOf), atom);
                    }
                }
            }
            try m.types.append(p.c.arena, ty);
            try m.facts.append(p.c.arena, f);
        }
        const taken = try p.arena.alloc(bool, types.len);
        @memset(taken, false);
        return .{ .p = p, .facts = @ptrCast(m.facts.items), .taken = taken };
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
                const codomain = try normalize.instantiate(p.c, normalize.codomainOf(p.c, ty), try normalize.variable(p.c, p.depth));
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
            sum.constant = try add(sum.constant, try mul(k, v.int.*));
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

    /// The linear form of `v`, if it is a sum, a difference, a product that
    /// is not an atom itself or the length of `s[a..b]`, which is `b - a`.
    /// It is kept for the function's other obligations: values share their
    /// parts, and `x` twice in each `y = x +% x` of a chain would take
    /// exponential time to read as a tree.
    fn form(p: *Prover, v: *const Value) Error!?*const Linear {
        if (v.* != .neutral or v.neutral.head != .builtin) return null;
        switch (v.neutral.head.builtin) {
            .add, .sub, .mul, .len => {},
            else => return null,
        }
        if (p.c.linear.get(v)) |f| return if (f == @as(*const anyopaque, &no_form)) null else @ptrCast(@alignCast(f));
        var kept: Prover = .{ .c = p.c, .arena = p.c.arena, .depth = p.depth };
        var sum: Linear = .{};
        if (builtinArgs(v, .add, 2)) |a| {
            try kept.linear(&sum, a[0], 1);
            try kept.linear(&sum, a[1], 1);
        } else if (builtinArgs(v, .sub, 2)) |a| {
            try kept.linear(&sum, a[0], 1);
            try kept.linear(&sum, a[1], -1);
        } else if (scaled(v)) |a| {
            try kept.linear(&sum, a.of, a.by);
        } else if (builtinArgs(v, .mul, 2)) |a| {
            if (!try kept.product(&sum, a[0], a[1])) {
                try p.c.linear.put(p.c.arena, v, &no_form);
                return null;
            }
        } else if (builtinArgs(v, .len, 2)) |a| {
            const s = slicing(a[1]) orelse return null;
            try kept.linear(&sum, s[3], 1);
            try kept.linear(&sum, s[2], -1);
        } else return null;
        const f = try p.c.arena.create(Linear);
        f.* = sum;
        try p.c.linear.put(p.c.arena, v, f);
        return f;
    }

    /// Adds `a * b` to `sum`, multiplied out: `(x + 1) * y` is `x * y + y`.
    /// False if it is an atom as it stands: a product of two atoms in the
    /// order of their numbers, or one with too many parts (design D1 of
    /// fix-false-alarms). Provisional name.
    fn product(p: *Prover, sum: *Linear, a: *const Value, b: *const Value) Error!bool {
        var x: Linear = .{};
        var y: Linear = .{};
        try p.linear(&x, a, 1);
        try p.linear(&y, b, 1);
        if (loneAtom(x)) |m| if (loneAtom(y)) |n| if (m <= n) return false;
        if (x.coefs.items.len * y.coefs.items.len > max_monomials) return false;
        try p.multiply(sum, x, y, 1);
        return true;
    }

    /// Adds `k * x * y` to `sum`. Provisional name.
    fn multiply(p: *Prover, sum: *Linear, x: Linear, y: Linear, k: Number) Error!void {
        sum.constant = try add(sum.constant, try mul(k, try mul(x.constant, y.constant)));
        for (x.coefs.items) |cx| {
            if (y.constant != 0) try p.term(sum, cx.atom, try mul(k, try mul(cx.value, y.constant)));
            for (y.coefs.items) |cy| try p.term(sum, try p.monomial(cx.atom, cy.atom), try mul(k, try mul(cx.value, cy.value)));
        }
        if (x.constant != 0) for (y.coefs.items) |cy| try p.term(sum, cy.atom, try mul(k, try mul(cy.value, x.constant)));
    }

    /// The atom that is the product of the atoms `a` and `b`. Provisional
    /// name.
    fn monomial(p: *Prover, a: u32, b: u32) Error!u32 {
        const factors = [2]u32{ @min(a, b), @max(a, b) };
        if (p.c.monomials.get(factors)) |n| return n;
        const times = try normalize.eval(p.c, null, try p.c.builtin(.mul));
        const n = try p.number(try normalize.apply(p.c, try normalize.apply(p.c, times, p.value(factors[0])), p.value(factors[1])));
        try p.c.monomials.put(p.c.arena, factors, n);
        return n;
    }

    /// `sameSums`.
    fn same(p: *Prover, a: *const Value, b: *const Value) Error!?bool {
        if (try p.form(a) != null or try p.form(b) != null) {
            var sum: Linear = .{};
            try p.linear(&sum, a, 1);
            return try p.isSum(&sum, b);
        }
        if (slicing(a) != null or slicing(b) != null) return try p.sameSpan(a, b, null);
        const x = builtinArgs(a, .at, 6) orelse return null;
        const y = builtinArgs(b, .at, 6) orelse return null;
        if (slicing(x[1]) == null and slicing(y[1]) == null) return null;
        if (!try p.equal(x[2], y[2])) return false;
        return try p.sameSpan(x[1], y[1], .{ x[3], y[3] });
    }

    /// Whether the elements `at` of `a` and `b` are the same, or if it is
    /// null, whether `a` and `b` are.
    fn sameSpan(p: *Prover, a: *const Value, b: *const Value, at: ?[2]*const Value) Error!bool {
        var x: Span = try .of(p, a);
        var y: Span = try .of(p, b);
        if (!try check.convertible(p.c, p.depth, x.base, y.base)) return false;
        if (at) |i| {
            try p.linear(&x.start, i[0], 1);
            try p.linear(&y.start, i[1], 1);
        }
        if (!try p.sameLinear(&x.start, y.start)) return false;
        if (at != null) return true;
        if (x.end == null and y.end == null) return true;
        const elem = (slicing(a) orelse slicing(b).?)[0];
        for ([_]*Span{ &x, &y }) |span| if (span.end == null) {
            const len = try normalize.apply(p.c, try normalize.apply(p.c, try normalize.eval(p.c, null, try p.c.builtin(.len)), elem), span.base);
            span.end = .{};
            try p.linear(&span.end.?, len, 1);
        };
        return p.sameLinear(&x.end.?, y.end.?);
    }

    fn isSum(p: *Prover, sum: *Linear, v: *const Value) Error!bool {
        try p.linear(sum, v, -1);
        return p.sameLinear(sum, .{});
    }

    /// Whether `a` is `b`; changes `a`.
    fn sameLinear(p: *Prover, a: *Linear, b: Linear) Error!bool {
        for (b.coefs.items) |cf| try p.term(a, cf.atom, try mul(-1, cf.value));
        for (a.coefs.items) |cf| if (cf.value != 0) return false;
        return a.constant == b.constant;
    }

    /// The number of the atom `v`, which convertible values share. Whether
    /// two values are convertible does not depend on the facts, so the
    /// numbers are kept for all the obligations of a function.
    fn number(p: *Prover, v: *const Value) Allocator.Error!u32 {
        if (p.c.numbered.get(v)) |n| return n;
        const key = try shape(p.c, v);
        // Comparing two values may number others, their parts.
        var i: usize = 0;
        const n = while (p.c.like.get(key)) |like| : (i += 1) {
            if (i == like.items.len) break null;
            if (try check.convertible(p.c, p.depth, p.value(like.items[i]), v)) break like.items[i];
        } else null;
        if (n) |found| {
            try p.c.numbered.put(p.c.arena, v, found);
            return found;
        }
        const new: u32 = @intCast(p.c.atoms.items.len);
        try p.c.atoms.append(p.c.arena, v);
        try p.c.forms.append(p.c.arena, try outlineOf(p.c, v, true));
        const like = try p.c.like.getOrPutValue(p.c.arena, key, .empty);
        try like.value_ptr.append(p.c.arena, new);
        try p.c.numbered.put(p.c.arena, v, new);
        return new;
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
        const column = try columnsOf(p.c);
        var search: Search = .{ .p = p, .column = column, .columns = columns, .limits = limits };
        var case: Case = .{};
        if (!try search.include(&case, .{ .all = parts })) return .refuted;
        const values = switch (try search.solve(case)) {
            .refuted => return .refuted,
            .open => |values| values orelse return .{ .open = .{} },
        };
        const model: Model = .{ .column = column, .values = values };
        return .{ .open = .{ .values = try p.counterexample(parts, model), .model = model } };
    }

    /// The values of the atoms that `parts` read, if `parts` hold on them,
    /// each product computed from its factors.
    fn counterexample(p: *Prover, parts: []const Formula, model: Model) Allocator.Error!?[]const Assignment {
        var e: Evaluation = .{ .p = p, .model = model };
        const holds = e.holds(.{ .all = parts }) catch |err| switch (err) {
            error.GaveUp => false,
            error.OutOfMemory => return error.OutOfMemory,
        };
        if (!holds) return null;
        const out = try p.c.arena.alloc(Assignment, e.read.items.len);
        for (e.read.items, out) |a, *o| o.* = .{ .atom = p.value(a), .value = model.of(a) };
        return out;
    }

    /// `decide` on the facts related to the goal so far, which are `parts`,
    /// with equal arguments giving equal results.
    fn settle(p: *Prover, graph: *Graph, parts: *std.ArrayList(Formula), limits: Limits) Error!Outcome {
        var outcome = try p.decide(parts.items, graph.related.items, limits);
        for (0..limits.congruences) |_| {
            if (outcome == .refuted) return .refuted;
            const model = outcome.open.model orelse return outcome;
            const lemma = try p.congruence(graph, model) orelse return outcome;
            try graph.mark(lemma);
            try parts.append(p.arena, lemma);
            try graph.connect(parts);
            outcome = p.decide(parts.items, graph.related.items, limits) catch |err| switch (err) {
                error.GaveUp => return .{ .open = .{} },
                error.OutOfMemory => return error.OutOfMemory,
            };
        }
        return if (outcome == .refuted) .refuted else .{ .open = .{} };
    }

    /// `settle`, and when that leaves a goal about a product open, another
    /// try with the products of facts about its factors: two values of at
    /// least 0 have a product of at least 0, so `x < w` and `y < h` give
    /// `y * w + x < h * w` (design D2 of fix-false-alarms). The goal is the
    /// first `own` of `parts`. This takes the facts about the factors too,
    /// and the values of a counterexample satisfy all facts taken.
    /// Provisional name.
    fn settleProducts(p: *Prover, graph: *Graph, parts: *std.ArrayList(Formula), own: usize, limits: Limits) Error!Outcome {
        const first = try p.settle(graph, parts, limits);
        if (first == .refuted) return first;
        for (graph.related.items) |a| {
            if (builtinArgs(p.value(a), .mul, 2) != null) break;
        } else return first;
        try graph.connectOperands(parts);
        if (first.open.values != null) if (try p.counterexample(parts.items, first.open.model.?)) |values| return .{ .open = .{ .values = values } };

        // The products prove a goal from the facts about its own atoms and
        // factors, or seldom at all: others make the search slow.
        const taken = try p.arena.dupe(bool, graph.taken);
        defer {
            graph.unmark();
            @memcpy(graph.taken, taken);
        }
        graph.unmark();
        @memset(graph.taken, false);
        const outcome = p.multiplied(graph, parts.items[0..own], limits) catch |err| switch (err) {
            // The goal is as open as without the products.
            error.GaveUp => return .{ .open = .{} },
            error.OutOfMemory => return error.OutOfMemory,
        };
        if (outcome == .refuted) return .refuted;
        const model = outcome.open.model orelse return .{ .open = .{} };
        if (try p.congruence(graph, model) != null) return .{ .open = .{} };
        return .{ .open = .{ .values = try p.counterexample(parts.items, model) } };
    }

    /// Whether `goal`, the facts that mention its atoms or their factors,
    /// and products of those facts have no solution.
    fn multiplied(p: *Prover, graph: *Graph, goal: []const Formula, limits: Limits) Error!Outcome {
        var parts: std.ArrayList(Formula) = .empty;
        try parts.appendSlice(p.arena, goal);
        for (goal) |f| try graph.mark(f);
        try graph.follow(&parts, graph.related.items.len);
        try graph.markOperands();
        try graph.follow(&parts, graph.related.items.len);
        const few: Limits = .{ .constraints = @min(limits.constraints, 96), .cases = @min(limits.cases, 16) };
        for (0..product_rounds) |_| {
            const outcome = try p.decide(parts.items, graph.related.items, few);
            if (outcome == .refuted) return outcome;
            const more = try p.products(graph, parts.items, outcome.open.model orelse return outcome);
            if (more.len == 0) return outcome;
            for (more) |f| try graph.mark(f);
            try parts.appendSlice(p.arena, more);
        }
        return p.decide(parts.items, graph.related.items, few);
    }

    /// Products of two of the constraints in `parts` about the factors of
    /// related products, for those that `model` breaks: the others would not
    /// rule it out. Provisional name.
    fn products(p: *Prover, graph: *const Graph, parts: []const Formula, model: Model) Error![]const Formula {
        var factors: std.ArrayList(u32) = .empty;
        for (graph.related.items) |a| for (builtinArgs(p.value(a), .mul, 2) orelse continue) |v| {
            var sum: Linear = .{};
            try p.linear(&sum, v, 1);
            const factor = loneAtom(sum) orelse continue;
            if (std.mem.indexOfScalar(u32, factors.items, factor) == null) try factors.append(p.arena, factor);
        };
        var bounds: std.ArrayList(Linear) = .empty;
        for (parts) |f| try p.boundsOn(&bounds, factors.items, f);
        var out: std.ArrayList(Formula) = .empty;
        for (bounds.items, 1..) |x, n| for (bounds.items[0..n]) |y| {
            // `x * y >= 0` is `-x * y <= 0`.
            var sum: Linear = .{};
            try p.multiply(&sum, x, y, -1);
            const leaf: Leaf = .{ .coefs = sum.coefs.items, .bound = try sub(0, sum.constant) };
            var total: Number = 0;
            for (leaf.coefs) |cf| total = try add(total, try mul(cf.value, try p.worth(model, cf.atom)));
            if (total <= leaf.bound) continue;
            try out.append(p.arena, .{ .leaf = leaf });
            if (out.items.len == max_products) return out.items;
        };
        return out.items;
    }

    /// The value of `atom` in `model`: for a product that it has no value
    /// for, the product of its factors' values.
    fn worth(p: *Prover, model: Model, atom: u32) Error!Number {
        if (model.get(atom)) |v| return v;
        const a = builtinArgs(p.value(atom), .mul, 2) orelse return 0;
        return mul(model.of(try p.number(a[0])), model.of(try p.number(a[1])));
    }

    /// Adds to `out` what each constraint in `f` that must hold says is at
    /// least 0, for those with few atoms, all of them in `factors`.
    fn boundsOn(p: *Prover, out: *std.ArrayList(Linear), factors: []const u32, f: Formula) Error!void {
        switch (f) {
            .leaf => |l| {
                if (l.coefs.len == 0 or l.coefs.len > 3) return;
                var sum: Linear = .{ .constant = l.bound };
                for (l.coefs) |cf| {
                    if (std.mem.indexOfScalar(u32, factors, cf.atom) == null) return;
                    try p.term(&sum, cf.atom, try sub(0, cf.value));
                }
                try out.append(p.arena, sum);
            },
            .all => |parts| for (parts) |part| try p.boundsOn(out, factors, part),
            .any => {},
        }
    }

    /// That two atoms are equal or an argument of theirs differs, for two
    /// that break this in `model`: both related to the goal, or one that is
    /// and one that a fact not taken yet mentions. Null if there are none.
    fn congruence(p: *Prover, graph: *const Graph, model: Model) Error!?Formula {
        for (graph.related.items) |a| {
            const outline = p.c.forms.items[a] orelse continue;
            // In the order of their numbers.
            var from: u32 = 0;
            while (true) {
                var next: ?u32 = null;
                for (graph.related.items) |b| {
                    if (b >= from and b < @min(a, next orelse a) and p.c.forms.items[b] == outline and model.of(a) != model.of(b)) next = b;
                }
                const b = next orelse break;
                if (try p.congruent(a, b, model)) |lemma| return lemma;
                from = b + 1;
            }
        }
        // Only a fact not taken yet tells more about `a`.
        for (graph.related.items) |a| {
            const alike = p.c.alike.get(p.c.forms.items[a] orelse continue) orelse continue;
            for (alike.items) |b| {
                if (p.c.columns.items[b] != null) continue;
                if (try p.congruent(a, b, model)) |lemma| return lemma;
            }
        }
        return null;
    }

    /// That the atoms `a` and `b` are equal or an argument of theirs
    /// differs, if `model` gives them the same arguments.
    fn congruent(p: *Prover, a: u32, b: u32, model: Model) Error!?Formula {
        var differences: std.ArrayList(Linear) = .empty;
        if (!try p.differ(p.value(a), p.value(b), &differences, true)) return null;
        const parts = try p.arena.alloc(Formula, 1 + 2 * differences.items.len);
        for (differences.items, 0..) |*d, k| {
            var sum: Number = d.constant;
            for (d.coefs.items) |cf| sum = try add(sum, try mul(cf.value, model.of(cf.atom)));
            if (sum != 0) return null;
            const opposite = try p.arena.dupe(Coef, d.coefs.items);
            for (opposite) |*cf| cf.value = try sub(0, cf.value);
            parts[1 + 2 * k] = .{ .leaf = .{ .coefs = d.coefs.items, .bound = try sub(-1, d.constant) } };
            parts[2 + 2 * k] = .{ .leaf = .{ .coefs = opposite, .bound = try add(-1, d.constant) } };
        }
        const both = try p.arena.alloc(Formula, 2);
        for (both, [_]Number{ 1, -1 }) |*f, sign| {
            f.* = .{ .leaf = .{ .coefs = try p.arena.dupe(Coef, &.{ .{ .atom = a, .value = sign }, .{ .atom = b, .value = -sign } }), .bound = 0 } };
        }
        parts[0] = .{ .all = both };
        return .{ .any = parts };
    }

    /// Whether `a` and `b` are the same value once each of `differences`,
    /// which this adds to, is 0. At the `top` they are atoms known to
    /// differ.
    fn differ(p: *Prover, a: *const Value, b: *const Value, differences: *std.ArrayList(Linear), top: bool) Error!bool {
        if (!top) {
            if (try p.isInt(a) or try p.isInt(b)) return p.difference(differences, .{}, a, .{}, b);
            if (try p.equal(a, b)) return true;
        }
        if (a.* == .record and b.* == .record) return p.entriesDiffer(a.record, b.record, differences);
        if (a.* == .inject and b.* == .inject) return std.mem.eql(u8, a.inject.name, b.inject.name) and try p.differ(a.inject.payload, b.inject.payload, differences, false);
        if (a.* != .neutral or b.* != .neutral) return false;
        if (builtinArgs(a, .at, 6)) |x| if (builtinArgs(b, .at, 6)) |y| {
            const v: Span = try .of(p, x[1]);
            const w: Span = try .of(p, y[1]);
            return try p.differ(v.base, w.base, differences, false) and try p.equal(x[2], y[2]) and
                try p.difference(differences, v.start, x[3], w.start, y[3]);
        };
        // Two versions of memory are never compared: nothing tells that they
        // are the same.
        if (builtinArgs(a, .load, 3)) |x| if (builtinArgs(b, .load, 3)) |y| {
            return try p.equal(x[2], y[2]) and try p.differ(x[1], y[1], differences, false);
        };
        var skipped: usize = 0;
        switch (a.neutral.head) {
            .level => |l| if (b.neutral.head != .level or b.neutral.head.level != l) return false,
            .builtin => |x| {
                if (b.neutral.head != .builtin or check.untagged(b.neutral.head.builtin) != check.untagged(x)) return false;
                skipped = check.proofs(x).count;
            },
            .field => |f| {
                if (b.neutral.head != .field or !std.mem.eql(u8, f.name, b.neutral.head.field.name)) return false;
                if (!try p.differ(f.record, b.neutral.head.field.record, differences, false)) return false;
            },
            .hole, .rec, .match => return false,
        }
        return p.spinesDiffer(a.neutral.spine, b.neutral.spine, skipped, differences);
    }

    /// `differ` for each argument but the last `skipped`. The first goes
    /// first: only where the earlier ones agree do the others have one type,
    /// and an `Int` compared with a slice would make the slice an atom.
    fn spinesDiffer(p: *Prover, a: normalize.Spine, b: normalize.Spine, skipped: usize, differences: *std.ArrayList(Linear)) Error!bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        if (!try p.spinesDiffer(x.next, y.next, skipped -| 1, differences)) return false;
        return skipped > 0 or try p.differ(x.value, y.value, differences, false);
    }

    /// Whether `a` and `b` are convertible, by their shapes when those tell.
    fn equal(p: *Prover, a: *const Value, b: *const Value) Allocator.Error!bool {
        if (a == b) return true;
        if (try shape(p.c, a) != try shape(p.c, b)) return false;
        return check.convertible(p.c, p.depth, a, b);
    }

    fn entriesDiffer(p: *Prover, a: []const normalize.Entry, b: []const normalize.Entry, differences: *std.ArrayList(Linear)) Error!bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!std.mem.eql(u8, x.name, y.name) or !try p.differ(x.value, y.value, differences, false)) return false;
        return true;
    }

    /// Adds `a + x - (b + y)` to `differences`, unless it is 0. False if it
    /// never is.
    fn difference(p: *Prover, differences: *std.ArrayList(Linear), a: Linear, x: *const Value, b: Linear, y: *const Value) Error!bool {
        var sum: Linear = .{ .constant = try sub(a.constant, b.constant) };
        for (a.coefs.items) |cf| try p.term(&sum, cf.atom, cf.value);
        for (b.coefs.items) |cf| try p.term(&sum, cf.atom, try sub(0, cf.value));
        try p.linear(&sum, x, 1);
        try p.linear(&sum, y, -1);
        for (sum.coefs.items) |cf| {
            if (cf.value != 0) break;
        } else return sum.constant == 0;
        try differences.append(p.arena, sum);
        return true;
    }

    /// Whether `v` is known to be an `Int`: a number, a sum, or a value that
    /// a fact or a goal compares. Provisional name.
    fn isInt(p: *Prover, v: *const Value) Error!bool {
        if (v.* == .int or p.c.numbered.contains(v) or try p.form(v) != null) return true;
        if (v.* != .neutral) return false;
        const like = p.c.like.get(try shape(p.c, v)) orelse return false;
        const n = like.items.len;
        for (0..n) |i| if (try check.convertible(p.c, p.depth, p.value(p.c.like.get(try shape(p.c, v)).?.items[i]), v)) return true;
        return false;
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
    model: Model,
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
        if (v.* == .int) return v.int.*;
        if (builtinArgs(v, .add, 2)) |a| return add(try e.term(a[0]), try e.term(a[1]));
        if (builtinArgs(v, .sub, 2)) |a| return sub(try e.term(a[0]), try e.term(a[1]));
        if (builtinArgs(v, .mul, 2)) |a| return mul(try e.term(a[0]), try e.term(a[1]));
        if (builtinArgs(v, .len, 2)) |a| if (slicing(a[1])) |s| return sub(try e.term(s[3]), try e.term(s[2]));
        const i = try e.p.number(v);
        if (std.mem.indexOfScalar(u32, e.read.items, i) == null) try e.read.append(e.p.arena, i);
        // An atom met only inside a product may have no column.
        return e.model.of(i);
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

/// `s[a..b]` as a part of a value that is no such slice itself: from
/// `start` to `end`, or all of `base` if `end` is null. Provisional name.
const Span = struct {
    base: *const Value,
    start: Linear = .{},
    end: ?Linear = null,

    fn of(p: *Prover, v: *const Value) Error!Span {
        const outer = slicing(v) orelse return .{ .base = v };
        var span: Span = .{ .base = outer[1], .end = .{} };
        try p.linear(&span.start, outer[2], 1);
        try p.linear(&span.end.?, outer[3], 1);
        while (slicing(span.base)) |a| : (span.base = a[1]) {
            try p.linear(&span.start, a[2], 1);
            try p.linear(&span.end.?, a[2], 1);
        }
        return span;
    }
};

/// Whether `a` and `b` are the same value because sums are, however they are
/// written: `1 + (i - 1)` is `i`, `xs[1..][i]` is `xs[1 + i]`, and
/// `xs[1..][1..]` is `xs[2..]`. Null if neither is a sum, a slice of a slice
/// or an element of one, which compare part by part, or if a number in them
/// outgrows `Number`. Provisional name.
pub fn sameSums(c: *Core, depth: u32, a: *const Value, b: *const Value) Allocator.Error!?bool {
    var p: Prover = .{ .c = c, .arena = c.arena, .depth = depth };
    return p.same(a, b) catch |err| switch (err) {
        error.GaveUp => null,
        error.OutOfMemory => error.OutOfMemory,
    };
}

/// The arguments `T`, `s`, `a` and `b` of the slice `s[a..b]`, if `v` is
/// one.
fn slicing(v: *const Value) ?[4]*const Value {
    const a = builtinArgs(v, .value, 3) orelse return null;
    const s = builtinArgs(a[2], .slice, 7) orelse return null;
    return s[0..4].*;
}

/// The factors of `v`, if it is a product by a number.
fn scaled(v: *const Value) ?struct { by: Number, of: *const Value } {
    const a = builtinArgs(v, .mul, 2) orelse return null;
    if (a[0].* == .int) return .{ .by = a[0].int.*, .of = a[1] };
    if (a[1].* == .int) return .{ .by = a[1].int.*, .of = a[0] };
    return null;
}

fn junction(parts: []const Formula, conjunction: bool) Formula {
    return if (conjunction) .{ .all = parts } else .{ .any = parts };
}

/// A number that is the same for values that are convertible, and seldom for
/// others: what the value is a variable of, a field of or a call of. Most
/// atoms differ there, and comparing them in full takes most of the time.
/// The number of a sum is the sum of those of its terms, and that of a
/// product their product, scaled, so that every way to write one has the
/// same.
fn shape(c: *Core, v: *const Value) Allocator.Error!u64 {
    switch (v.*) {
        .int => |n| return literalShape(n.*),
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

fn literalShape(n: Number) u64 {
    return @as(u64, @truncate(@as(u256, @bitCast(n)))) *% shape_of_one;
}

const shape_of_one: u64 = 0xd6e8feb86659fd93;
/// Its inverse, so that a product by 1 has the shape of the other factor.
const inverse_of_one: u64 = 14982988110149298331;
comptime {
    std.debug.assert(shape_of_one *% inverse_of_one == 1);
}

/// The shape of the value that `Span.of(v)` is a part of, and how far into
/// it that part starts, with what tells its end apart. Provisional name.
fn spanShape(c: *Core, v: *const Value) Allocator.Error!struct { base: u64, start: u64, end: u64 } {
    const outer = slicing(v) orelse return .{ .base = try shape(c, v), .start = 0, .end = 0 };
    var base = outer[1];
    var start = try shape(c, outer[2]);
    var end = try shape(c, outer[3]);
    while (slicing(base)) |a| : (base = a[1]) {
        const more = try shape(c, a[2]);
        start +%= more;
        end +%= more;
    }
    const inner = try shape(c, base);
    return .{ .base = inner, .start = start, .end = end -% builtinShape(.len, &.{ try shape(c, outer[0]), inner }) };
}

/// The shape of the built-in `b` applied to arguments with the shapes
/// `args`, but for its proofs.
fn builtinShape(b: core.Builtin, args: []const u64) u64 {
    var sum: u64 = @backingInt(check.untagged(b));
    for (args) |a| sum = sum *% 31 +% a;
    return (sum *% 31 +% @backingInt(std.meta.Tag(normalize.Head).builtin)) *% 0x9e3779b97f4a7c15;
}

fn shapeOf(c: *Core, v: *const Value) Allocator.Error!u64 {
    if (builtinArgs(v, .add, 2)) |a| return try shape(c, a[0]) +% try shape(c, a[1]);
    if (builtinArgs(v, .sub, 2)) |a| return try shape(c, a[0]) -% try shape(c, a[1]);
    if (builtinArgs(v, .mul, 2)) |a| return try shape(c, a[0]) *% try shape(c, a[1]) *% inverse_of_one;
    if (builtinArgs(v, .len, 2)) |a| if (slicing(a[1])) |s| return try shape(c, s[3]) -% try shape(c, s[2]);
    if (builtinArgs(v, .at, 6)) |a| {
        const span = try spanShape(c, a[1]);
        return builtinShape(.at, &.{ span.base, try shape(c, a[2]), span.start +% try shape(c, a[3]) });
    }
    if (slicing(v) != null) {
        const span = try spanShape(c, v);
        return span.base +% span.start *% 0x9fb21c651e98df25 +% span.end *% 0xe7037ed1a0b428db;
    }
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
        .builtin => |b| {
            var args: std.ArrayList(u64) = .empty;
            var spine = v.neutral.spine;
            // The last arguments of some are proofs, which may differ.
            for (0..check.proofs(b).count) |_| {
                spine = (spine orelse break).next;
            }
            while (spine) |cell| : (spine = cell.next) try args.append(c.arena, try shape(c, cell.value));
            std.mem.reverse(u64, args.items);
            return builtinShape(b, args.items);
        },
        .field => |f| try shape(c, f.record) +% std.hash.Wyhash.hash(0, f.name),
        .match => |m| try shape(c, m.scrutinee),
        .hole, .rec => 0,
    };
    return (inner *% 31 +% own) *% 0x9e3779b97f4a7c15;
}

/// A number that two values share if they may be the same but for integers
/// in them, such as `xs[i]` and `xs[j]` in one version of memory. Null for a
/// variable at the `top`, and for a value that has no such parts.
/// Provisional name.
fn outlineOf(c: *Core, v: *const Value, top: bool) Allocator.Error!?u64 {
    if (v.* != .neutral) return if (top) null else 0;
    if (builtinArgs(v, .value, 3)) |a| if (slicing(v) == null) return outlineOf(c, a[2], top);
    if (builtinArgs(v, .at, 6)) |a| {
        var base = a[1];
        while (slicing(base)) |s| base = s[1];
        return builtinShape(.at, &.{ (try outlineOf(c, base, false)).?, try shape(c, a[2]) });
    }
    if (builtinArgs(v, .load, 3)) |a| return builtinShape(.load, &.{ (try outlineOf(c, a[1], false)).?, try shape(c, a[2]) });
    if (builtinArgs(v, .atArray, 6)) |a| return builtinShape(.atArray, &.{(try outlineOf(c, a[2], false)).?});
    return switch (v.neutral.head) {
        .level => |l| if (top and v.neutral.spine == null) null else (@as(u64, l) *% 31 +% normalize.spineLength(v.neutral.spine)) *% 0x9e3779b97f4a7c15,
        .builtin => |b| builtinShape(b, &.{}),
        .field => |f| (try outlineOf(c, f.record, false)).? *% 31 +% std.hash.Wyhash.hash(0, f.name),
        .hole, .rec, .match => if (top) null else 0,
    };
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
        const cell = spine orelse return null;
        out[i] = cell.value;
        spine = cell.next;
    }
    // A function of the code is a `load`, and a call of it has more.
    return if (spine == null) out else null;
}

/// Whether `f` holds whatever its atoms are, so that it says nothing.
fn vacuous(f: Formula) bool {
    return switch (f) {
        .leaf => false,
        .all => |parts| for (parts) |part| {
            if (!vacuous(part)) break false;
        } else true,
        .any => |parts| for (parts) |part| {
            if (vacuous(part)) break true;
        } else false,
    };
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
    for (row.coefs) |x| {
        if (x == 0) continue;
        g = gcd(g, @abs(x));
        // Nothing divides more than 1 does.
        if (g == 1) break;
    }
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
    if (a == 1 or b == 1) return 1;
    if (std.math.cast(u64, a)) |small_a| if (std.math.cast(u64, b)) |small_b| {
        var x = small_a;
        var y = small_b;
        while (y != 0) {
            const r = x % y;
            x = y;
            y = r;
        }
        return x;
    };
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
    // Most factors are 0, 1 or small, and 256 bits take many instructions.
    if (a == 1) return b;
    if (b == 1) return a;
    if (std.math.cast(i64, a)) |x| if (std.math.cast(i64, b)) |y| return @as(i128, x) * y;
    return std.math.mul(Number, a, b) catch error.GaveUp;
}
