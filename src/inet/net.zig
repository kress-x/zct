//! Interaction nets and their reduction, one half of the evaluator that
//! `zig build compare` compares with the normalizer (design D12).
//! Provisional names, here and in the rest of `src/inet/`.
//!
//! Ported from abstract-algorithm by Victor Taelin (MIT license),
//! https://github.com/VictorTaelin/abstract-algorithm, file `src/inet.js`
//! at commit 4772fc75da016f7807dca0ab3304658a6cad2c17. The ports, `link`,
//! `unlink`, `annihilate`, `commute` and the walk that finds the next pair
//! to rewrite are its own. Added here:
//!
//! - nodes for constants, for arithmetic on literals and for recursive
//!   definitions that unfold when applied;
//! - a second kind of λ and application, for encoded data;
//! - pairs that no rule rewrites, such as a constant applied to an argument;
//! - reduction to a head normal form only, so that reading a net back
//!   reduces what it reads and nothing else;
//! - a limit on time and size.
//!
//! Like abstract-algorithm it leaves out Lamping's oracle: two duplicators
//! with the same label annihilate even when they come from different copies
//! of a term, so a term that copies a copy of itself may give a wrong
//! result, or none.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Number = @import("../core.zig").Number;

pub const Error = Allocator.Error || error{
    /// The time limit passed.
    TimedOut,
    /// The net grew past `Budget.nodes`, or the term past `Budget.depth`.
    TooLarge,
    /// The net does not spell a term, or two nodes met that no term makes
    /// meet: a sign that duplicators of different copies annihilated.
    BrokenNet,
};

/// What one evaluation may spend.
pub const Budget = struct {
    io: Io,
    deadline: Io.Timestamp,
    nodes: u32 = 1 << 24,
    depth: u32 = 4096,
    steps: u64 = 0,
    /// The pairs of nodes rewritten.
    rewrites: u64 = 0,
    /// When the head of the result was known, which is all that a check for
    /// equal types needs before it looks at the parts.
    head: ?Io.Timestamp = null,

    pub fn init(io: Io, limit: Io.Duration) Budget {
        return .{ .io = io, .deadline = Io.Clock.awake.now(io).addDuration(limit) };
    }

    /// Counts one step, and reads the clock every 1024.
    pub fn step(b: *Budget) Error!void {
        b.steps += 1;
        if (b.steps % 1024 == 0 and Io.Clock.awake.now(b.io).nanoseconds > b.deadline.nanoseconds) return error.TimedOut;
    }
};

pub const Kind = enum(u8) {
    /// Holds the net's result at slot 1.
    root,
    /// A λ or an application of the λ-calculus. A λ has its consumer at slot
    /// 0, its variable at slot 1 and its body at slot 2; an application has
    /// its function at slot 0, its argument at slot 1 and its consumer at
    /// slot 2.
    function,
    /// The same for encoded data: a constructor or an eliminator.
    data,
    /// The value it copies is at slot 0. Its `value` is a label: two
    /// duplicators annihilate when their labels are equal.
    duplicator,
    /// A constant, by index in `Net.constants`.
    constant,
    /// Integer arithmetic waiting for the operand at slot 0, with its
    /// consumer at slot 1. Its `value` is the constant that was applied.
    operation,
    /// A recursive definition: at slot 1 as it reads back, at slot 2 the
    /// function it becomes when applied.
    folded,

    fn slots(k: Kind) u2 {
        return switch (k) {
            .function, .data, .duplicator, .folded => 3,
            .operation, .root => 2,
            .constant => 1,
        };
    }
};

pub const Port = packed struct(u32) {
    node: u30,
    slot: u2,

    pub fn of(node: u30, slot: u2) Port {
        return .{ .node = node, .slot = slot };
    }
};

pub const Node = struct {
    kind: Kind,
    /// A duplicator's label, a constant's index, or for a λ the index of
    /// its name, which only reading back uses.
    value: u32 = 0,
    ports: [3]Port,
};

pub const Operation = enum { add, sub, mul };

pub const Constant = union(enum) {
    /// Whatever the constant stands for; the net only copies it.
    symbol: u32,
    int: Number,
    operation: Operation,
    /// An operation applied to its first operand.
    partial: struct { operation: Operation, first: Number },
};

pub const Net = struct {
    gpa: Allocator,
    budget: *Budget,
    nodes: std.ArrayList(Node) = .empty,
    /// Rewritten nodes, to use again.
    free: std.ArrayList(u30) = .empty,
    constants: std.ArrayList(Constant) = .empty,
    /// The slots by which `reduce` entered the nodes on its way, the last
    /// one on top.
    exits: std.ArrayList(u2) = .empty,

    pub const root: Port = .of(0, 1);

    /// A net that holds nothing at `root` yet.
    pub fn init(gpa: Allocator, budget: *Budget) Error!Net {
        var n: Net = .{ .gpa = gpa, .budget = budget };
        _ = try n.add(.root, 0);
        return n;
    }

    pub fn deinit(n: *Net) void {
        n.nodes.deinit(n.gpa);
        n.free.deinit(n.gpa);
        n.constants.deinit(n.gpa);
        n.exits.deinit(n.gpa);
    }

    /// A new node whose ports lead to themselves.
    pub fn add(n: *Net, kind: Kind, value: u32) Error!u30 {
        const at: u30 = n.free.pop() orelse at: {
            if (n.nodes.items.len >= n.budget.nodes) return error.TooLarge;
            _ = try n.nodes.addOne(n.gpa);
            break :at @intCast(n.nodes.items.len - 1);
        };
        n.nodes.items[at] = .{ .kind = kind, .value = value, .ports = .{ .of(at, 0), .of(at, 1), .of(at, 2) } };
        return at;
    }

    pub fn addConstant(n: *Net, c: Constant) Error!u30 {
        try n.constants.append(n.gpa, c);
        return n.add(.constant, @intCast(n.constants.items.len - 1));
    }

    pub fn node(n: *const Net, at: u30) Node {
        return n.nodes.items[at];
    }

    /// The port at the other end of `p`'s wire.
    pub fn enter(n: *const Net, p: Port) Port {
        return n.nodes.items[p.node].ports[p.slot];
    }

    pub fn link(n: *Net, a: Port, b: Port) void {
        n.nodes.items[a.node].ports[a.slot] = b;
        n.nodes.items[b.node].ports[b.slot] = a;
    }

    /// Takes `a` off its wire, whose other end then leads to itself: that is
    /// how a value nobody uses is dropped.
    fn unlink(n: *Net, a: Port) void {
        const b = n.enter(a);
        if (n.enter(b) == a) {
            n.nodes.items[a.node].ports[a.slot] = a;
            n.nodes.items[b.node].ports[b.slot] = b;
        }
    }

    fn annihilate(n: *Net, a: u30, b: u30) void {
        for ([_]u2{ 1, 2 }) |slot| n.link(n.enter(.of(a, slot)), n.enter(.of(b, slot)));
    }

    /// Passes `a` and `b` through each other: `a` is copied to each port of
    /// `b`, and `b` to each port of `a`.
    fn commute(n: *Net, a: u30, b: u30) Error!void {
        const of_a = n.node(a);
        const of_b = n.node(b);
        var copies_of_a: [3]u30 = undefined;
        var copies_of_b: [3]u30 = undefined;
        const a_slots: usize = of_a.kind.slots();
        const b_slots: usize = of_b.kind.slots();
        for (1..b_slots) |i| copies_of_a[i] = try n.add(of_a.kind, of_a.value);
        for (1..a_slots) |i| copies_of_b[i] = try n.add(of_b.kind, of_b.value);
        for (1..b_slots) |i| {
            for (1..a_slots) |j| n.link(.of(copies_of_a[i], @intCast(j)), .of(copies_of_b[j], @intCast(i)));
        }
        for (1..a_slots) |i| n.link(.of(copies_of_b[i], 0), n.enter(.of(a, @intCast(i))));
        for (1..b_slots) |i| n.link(.of(copies_of_a[i], 0), n.enter(.of(b, @intCast(i))));
    }

    /// Rewrites `a` and `b`, which meet at their slots 0, or returns false
    /// if no rule does. `a` is the one that consumes `b`.
    fn rewrite(n: *Net, a: u30, b: u30) Error!bool {
        const of_a = n.node(a);
        const of_b = n.node(b);
        if (of_a.kind == .duplicator or of_b.kind == .duplicator) {
            if (of_a.kind == of_b.kind and of_a.value == of_b.value) n.annihilate(a, b) else try n.commute(a, b);
        } else switch (of_a.kind) {
            .function => switch (of_b.kind) {
                .function => n.annihilate(a, b),
                .constant => {
                    switch (n.constants.items[of_b.value]) {
                        .symbol => return false,
                        .int => return error.BrokenNet,
                        .operation, .partial => {},
                    }
                    const waiting = try n.add(.operation, of_b.value);
                    n.link(.of(waiting, 0), n.enter(.of(a, 1)));
                    n.link(.of(waiting, 1), n.enter(.of(a, 2)));
                },
                .folded => {
                    const call = try n.add(.function, of_a.value);
                    n.link(.of(call, 0), n.enter(.of(b, 2)));
                    n.link(.of(call, 1), n.enter(.of(a, 1)));
                    n.link(.of(call, 2), n.enter(.of(a, 2)));
                },
                else => return error.BrokenNet,
            },
            .data => switch (of_b.kind) {
                .data => n.annihilate(a, b),
                .constant => return if (n.constants.items[of_b.value] == .symbol) false else error.BrokenNet,
                else => return error.BrokenNet,
            },
            .operation => {
                if (of_b.kind != .constant) return error.BrokenNet;
                const second = switch (n.constants.items[of_b.value]) {
                    .int => |i| i,
                    .symbol => return false,
                    .operation, .partial => return error.BrokenNet,
                };
                const result: Constant = switch (n.constants.items[of_a.value]) {
                    .operation => |o| .{ .partial = .{ .operation = o, .first = second } },
                    .partial => |p| .{ .int = switch (p.operation) {
                        .add => std.math.add(Number, p.first, second),
                        .sub => std.math.sub(Number, p.first, second),
                        .mul => std.math.mul(Number, p.first, second),
                    } catch return false },
                    .symbol, .int => unreachable, // only an applied operation waits
                };
                n.link(.of(try n.addConstant(result), 0), n.enter(.of(a, 1)));
            },
            .root, .duplicator, .constant, .folded => return error.BrokenNet,
        }
        for ([_]u30{ a, b }) |old| {
            for (0..n.node(old).kind.slots()) |slot| n.unlink(.of(old, @intCast(slot)));
            try n.free.append(n.gpa, old);
        }
        n.budget.rewrites += 1;
        return true;
    }

    /// Reduces what is at the other end of `start`'s wire until its head is
    /// a λ, a constant or a variable, and returns whether the value there is
    /// stuck: one whose head no rule can reach.
    pub fn reduce(n: *Net, start: Port) Error!bool {
        const base = n.exits.items.len;
        defer n.exits.shrinkRetainingCapacity(base);
        var next = n.enter(start);
        while (true) {
            try n.budget.step();
            const previous = n.enter(next);
            const kind = n.node(next.node).kind;
            if (next.slot == 0) {
                if (previous.slot != 0) return false;
                if (n.exits.items.len == base) return error.BrokenNet; // `start` is no slot 0
                const back = n.enter(.of(previous.node, n.exits.items[n.exits.items.len - 1]));
                if (!try n.rewrite(previous.node, next.node)) return true;
                _ = n.exits.pop();
                next = n.enter(back);
                continue;
            }
            switch (kind) {
                // A λ's variable. The argument of an application is never
                // entered from inside.
                .function, .data => if (next.slot == 1) return true,
                .duplicator, .operation => {},
                .root, .constant, .folded => return error.BrokenNet,
            }
            try n.exits.append(n.gpa, next.slot);
            next = n.enter(.of(next.node, 0));
        }
    }
};
