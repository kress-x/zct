//! λ-terms, and their translation to interaction nets and back.
//!
//! Ported from abstract-algorithm by Victor Taelin (MIT license),
//! https://github.com/VictorTaelin/abstract-algorithm, files `src/comp.js`
//! and `src/core.js` at commit 4772fc75da016f7807dca0ab3304658a6cad2c17.
//! `Compiler` is its `compile`, which gives each duplicator a label of its
//! own, and `Reader` its `decompile`, with these changes:
//!
//! - it reduces each value before reading it;
//! - it remembers by which slot it entered each duplicator per label, where
//!   the original keeps one stack for all;
//! - it also reads the nodes that `net.zig` adds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const net = @import("net.zig");
const Budget = net.Budget;
const Constant = net.Constant;
const Error = net.Error;
const Net = net.Net;
const Port = net.Port;

/// Tells one binder from another.
pub const Binder = u32;

pub const Lambda = union(enum) {
    variable: Binder,
    /// `data` marks the λs and applications of encoded data; the two sorts
    /// never meet.
    lambda: struct { data: bool = false, name: []const u8 = "", binder: Binder, body: *const Lambda },
    apply: struct { data: bool = false, function: *const Lambda, argument: *const Lambda },
    constant: Constant,
    /// A recursive definition, which reads back as `folded` and acts as
    /// `unfolded` when applied.
    recursive: struct { folded: *const Lambda, unfolded: *const Lambda },
};

/// `term`, which is closed, in normal form.
pub fn normalize(arena: Allocator, term: *const Lambda, budget: *Budget) Error!*const Lambda {
    var n: Net = try .init(arena, budget);
    var names: std.ArrayList([]const u8) = .empty;
    try names.append(arena, "");
    var c: Compiler = .{ .arena = arena, .net = &n, .names = &names };
    try c.compile(term, Net.root);
    const stuck = try n.reduce(Net.root);
    budget.head = std.Io.Clock.awake.now(budget.io);
    var r: Reader = .{ .arena = arena, .net = &n, .names = names.items };
    return r.read(Net.root, stuck);
}

const Compiler = struct {
    arena: Allocator,
    net: *Net,
    names: *std.ArrayList([]const u8),
    /// The ports that use each variable in scope.
    uses: std.AutoHashMapUnmanaged(Binder, std.ArrayList(Port)) = .empty,
    labels: u32 = 0,
    depth: u32 = 0,

    /// Adds the nodes of `term` and links its value to `consumer`.
    fn compile(c: *Compiler, term: *const Lambda, consumer: Port) Error!void {
        const n = c.net;
        c.depth += 1;
        defer c.depth -= 1;
        if (c.depth > n.budget.depth) return error.TooLarge;
        try n.budget.step();
        switch (term.*) {
            .variable => |binder| try c.uses.getPtr(binder).?.append(c.arena, consumer), // the term is closed
            .lambda => |l| {
                var name: u32 = 0;
                if (l.name.len > 0) {
                    name = @intCast(c.names.items.len);
                    try c.names.append(c.arena, l.name);
                }
                const at = try n.add(if (l.data) .data else .function, name);
                n.link(.of(at, 0), consumer);
                try c.uses.put(c.arena, l.binder, .empty);
                try c.compile(l.body, .of(at, 2));
                const uses = c.uses.fetchRemove(l.binder).?.value.items;
                if (uses.len == 0) return;
                var variable: Port = .of(at, 1);
                for (uses[1..]) |use| {
                    c.labels += 1;
                    const copy = try n.add(.duplicator, c.labels);
                    n.link(.of(copy, 0), variable);
                    n.link(.of(copy, 1), use);
                    variable = .of(copy, 2);
                }
                n.link(variable, uses[0]);
            },
            .apply => |a| {
                const at = try n.add(if (a.data) .data else .function, 0);
                n.link(.of(at, 2), consumer);
                try c.compile(a.function, .of(at, 0));
                try c.compile(a.argument, .of(at, 1));
            },
            .constant => |value| n.link(.of(try n.addConstant(value), 0), consumer),
            .recursive => |r| {
                const at = try n.add(.folded, 0);
                n.link(.of(at, 0), consumer);
                try c.compile(r.folded, .of(at, 1));
                try c.compile(r.unfolded, .of(at, 2));
            },
        }
    }
};

const Reader = struct {
    arena: Allocator,
    net: *Net,
    names: []const []const u8,
    /// The λ-nodes around the value being read, outermost first.
    variables: std.ArrayList(struct { node: u30, binder: Binder }) = .empty,
    /// The slots by which reading entered duplicators, by label.
    entered: std.ArrayList(Entry) = .empty,
    binders: Binder = 0,
    depth: u32 = 0,

    const Entry = struct { label: u32, slot: u2 };

    /// The term at the other end of `start`'s wire. `reduced` says that it
    /// is stuck, so only its arguments are left to reduce.
    fn read(r: *Reader, start: Port, reduced: bool) Error!*const Lambda {
        const n = r.net;
        r.depth += 1;
        defer r.depth -= 1;
        if (r.depth > n.budget.depth) return error.TooLarge;
        try n.budget.step();
        const stuck = reduced or try n.reduce(start);
        const at = n.enter(start);
        const node = n.node(at.node);
        switch (node.kind) {
            .function, .data => switch (at.slot) {
                0 => {
                    r.binders += 1;
                    const binder = r.binders;
                    try r.variables.append(r.arena, .{ .node = at.node, .binder = binder });
                    defer _ = r.variables.pop();
                    const body = try r.read(.of(at.node, 2), false);
                    return r.make(.{ .lambda = .{ .data = node.kind == .data, .name = r.names[node.value], .binder = binder, .body = body } });
                },
                1 => {
                    var i = r.variables.items.len;
                    while (i > 0) {
                        i -= 1;
                        if (r.variables.items[i].node == at.node) return r.make(.{ .variable = r.variables.items[i].binder });
                    }
                    return error.BrokenNet;
                },
                2 => {
                    const function = try r.read(.of(at.node, 0), stuck);
                    const argument = try r.read(.of(at.node, 1), false);
                    return r.make(.{ .apply = .{ .data = node.kind == .data, .function = function, .argument = argument } });
                },
                3 => unreachable,
            },
            .duplicator => {
                if (at.slot != 0) {
                    try r.entered.append(r.arena, .{ .label = node.value, .slot = at.slot });
                    defer _ = r.entered.pop();
                    return r.read(.of(at.node, 0), stuck);
                }
                // Two values share what is here; the way in says which one
                // is being read.
                var i = r.entered.items.len;
                while (i > 0) {
                    i -= 1;
                    if (r.entered.items[i].label != node.value) continue;
                    const entry = r.entered.orderedRemove(i);
                    const value = try r.read(.of(at.node, entry.slot), false);
                    try r.entered.insert(r.arena, i, entry);
                    return value;
                }
                return error.BrokenNet;
            },
            .constant => return r.make(.{ .constant = n.constants.items[node.value] }),
            .operation => {
                const function = try r.make(.{ .constant = n.constants.items[node.value] });
                return r.make(.{ .apply = .{ .function = function, .argument = try r.read(.of(at.node, 0), stuck) } });
            },
            .folded => return r.read(.of(at.node, 1), false),
            .root => return error.BrokenNet,
        }
    }

    fn make(r: *Reader, term: Lambda) Error!*const Lambda {
        const t = try r.arena.create(Lambda);
        t.* = term;
        return t;
    }
};
