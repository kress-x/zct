//! Core terms as λ-terms, and back: what lets the interaction-net evaluator
//! normalize what the checker's normalizer does (design D12).
//!
//! Functions, applications and `let` are those of the λ-calculus. Types and
//! everything else no rule reduces are constants applied to their parts, so
//! `(x: A) -> B` is `pi(A, |x| B)`. Data is encoded by what it does with the
//! code that takes it apart, as in Scott's encoding, with `Λ` and `@` the λ
//! and application of data (`Lambda.lambda.data`):
//!
//! - `pair(A, B, a, b)` is `Λ_ Λs s @ #pair @ A @ B @ a @ b`, and `fst(A, B, p)`
//!   is `p @ #fst(A, B) @ (Λ_ ΛA ΛB Λa Λb a)`. The first argument is there
//!   for a stuck `p`, to read the term back from, and a pair drops it.
//!   `refine`, `refl` and records do the same.
//! - `.a(x)` is `Λ_ Λa Λb (a @ #a)(x)`, with one parameter for each variant
//!   it may be told apart from, and a `switch` gives each of them the prong
//!   for its variant.
//!
//! A projection and a `switch` do not say which record or sum they take
//! apart, so names used together in one term share an order (`Classes`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("../core.zig");
const normalizer = @import("../normalize.zig");
const lambda = @import("lambda.zig");
const net = @import("net.zig");
const Binder = lambda.Binder;
const Core = core.Core;
const Error = net.Error;
const Lambda = lambda.Lambda;
const Term = core.Term;

/// `t`, which is closed and well typed, in normal form.
pub fn normalize(c: *Core, arena: Allocator, t: Term, budget: *net.Budget) Error!Term {
    var e: Encoder = .{ .core = c, .arena = arena, .budget = budget };
    try e.collect(t);
    const encoded = try e.encode(t);
    const normal = try lambda.normalize(arena, encoded, budget);
    var d: Decoder = .{ .core = c, .arena = arena, .budget = budget, .symbols = e.symbols.items };
    return d.decode(normal);
}

/// Whether two terms are the same but for the names of their binders.
pub fn same(c: *const Core, a: Term, b: Term) bool {
    if (a == b) return true;
    const x = c.get(a);
    const y = c.get(b);
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .sort => |s| s == y.sort,
        .variable => |i| i == y.variable,
        .hole => |i| i == y.hole,
        .int => |i| i == y.int,
        .builtin => |i| i == y.builtin,
        .named => |i| i == y.named,
        .pi => |n| n.multiplicity == y.pi.multiplicity and samePair(c, n.domain, y.pi.domain, n.codomain, y.pi.codomain),
        .lambda => |n| same(c, n.body, y.lambda.body),
        .app => |n| samePair(c, n.func, y.app.func, n.arg, y.app.arg),
        .let => |n| n.multiplicity == y.let.multiplicity and samePair(c, n.value, y.let.value, n.body, y.let.body),
        .ann => |n| samePair(c, n.term, y.ann.term, n.ty, y.ann.ty),
        .rec => |n| samePair(c, n.ty, y.rec.ty, n.body, y.rec.body) and
            (if (n.measure) |m| y.rec.measure != null and same(c, m, y.rec.measure.?) else y.rec.measure == null),
        inline .record_type, .record, .sum_type => |fields, tag| {
            const others = @field(y, @tagName(tag));
            if (fields.len != others.len) return false;
            for (fields, others) |f, g| {
                if (!std.mem.eql(u8, f.name, g.name) or !same(c, f.term, g.term)) return false;
            }
            return true;
        },
        .field => |n| std.mem.eql(u8, n.name, y.field.name) and same(c, n.record, y.field.record),
        .inject => |n| std.mem.eql(u8, n.name, y.inject.name) and same(c, n.payload, y.inject.payload),
        .match => |n| {
            const m = y.match;
            if (n.multiplicity != m.multiplicity or n.branches.len != m.branches.len) return false;
            if (!samePair(c, n.scrutinee, m.scrutinee, n.motive, m.motive)) return false;
            for (n.branches, m.branches) |f, g| {
                if (!std.mem.eql(u8, f.name, g.name) or !same(c, f.body, g.body)) return false;
            }
            return true;
        },
    };
}

fn samePair(c: *const Core, a: Term, b: Term, x: Term, y: Term) bool {
    return same(c, a, b) and same(c, x, y);
}

/// What a constant of the encoded term stands for.
const Symbol = union(enum) {
    /// A term that no rule reduces and that has no parts.
    term: Term,
    builtin: core.Builtin,
    pi: core.Multiplicity,
    /// Whether the definition has a measure.
    rec: bool,
    record_type: []const core.Field,
    sum_type: []const core.Field,
    /// A record's fields; field `i` is argument `slots[i]` of the encoding.
    record: struct { fields: []const core.Field, slots: []const u32 },
    field: []const u8,
    variant: []const u8,
    /// A `switch`; it gives prong `i` at `slots[i]` of `size` places.
    match: struct { multiplicity: core.Multiplicity, branches: []const core.Branch, slots: []const u32, size: usize },
    /// The place of a name that a record or `switch` does not have.
    absent,
};

/// Names that must share one order: those of one record, or of one `switch`.
const Classes = struct {
    parents: std.StringArrayHashMapUnmanaged(usize) = .empty,

    fn find(s: *Classes, arena: Allocator, name: []const u8) Allocator.Error!usize {
        const entry = try s.parents.getOrPut(arena, name);
        if (!entry.found_existing) entry.value_ptr.* = entry.index;
        return s.top(entry.index);
    }

    fn top(s: *const Classes, from: usize) usize {
        var i = from;
        while (s.parents.values()[i] != i) i = s.parents.values()[i];
        return i;
    }

    fn join(s: *Classes, arena: Allocator, a: []const u8, b: []const u8) Allocator.Error!void {
        const x = try s.find(arena, a);
        const y = try s.find(arena, b);
        s.parents.values()[y] = x;
    }

    /// The place of `name` in its class, and the size of the class.
    fn place(s: *Classes, arena: Allocator, name: []const u8) Allocator.Error!struct { slot: u32, size: u32 } {
        const class = try s.find(arena, name);
        const at = s.parents.getIndex(name).?;
        var slot: u32 = 0;
        var size: u32 = 0;
        for (0..s.parents.count()) |i| {
            if (s.top(i) != class) continue;
            if (i == at) slot = size;
            size += 1;
        }
        return .{ .slot = slot, .size = size };
    }
};

/// How many arguments a built-in with a rule takes, or one that a rule
/// takes apart. `add`, `sub` and `mul` are nodes of the net instead.
fn arity(b: core.Builtin) ?usize {
    return switch (b) {
        .pair, .refine => 4,
        .fst, .snd, .value, .proof => 3,
        .refl => 2,
        .rewrite => 6,
        else => null,
    };
}

const Encoder = struct {
    core: *Core,
    arena: Allocator,
    budget: *net.Budget,
    symbols: std.ArrayList(Symbol) = .empty,
    /// The binders in scope, innermost last.
    scope: std.ArrayList(Binder) = .empty,
    binders: Binder = 0,
    fields: Classes = .{},
    variants: Classes = .{},
    seen: std.AutoHashMapUnmanaged(Term, void) = .empty,
    depth: u32 = 0,

    /// Reads the names that `t` uses together.
    fn collect(e: *Encoder, t: Term) Error!void {
        if ((try e.seen.getOrPut(e.arena, t)).found_existing) return;
        e.depth += 1;
        defer e.depth -= 1;
        if (e.depth > e.budget.depth) return error.TooLarge;
        try e.budget.step();
        switch (e.core.get(t)) {
            .sort, .variable, .hole, .int, .builtin, .named => {},
            .pi => |n| {
                try e.collect(n.domain);
                try e.collect(n.codomain);
            },
            .lambda => |n| try e.collect(n.body),
            .app => |n| {
                try e.collect(n.func);
                try e.collect(n.arg);
            },
            .let => |n| {
                try e.collect(n.value);
                try e.collect(n.body);
            },
            .ann => |n| try e.collect(n.term),
            .rec => |n| {
                try e.collect(n.ty);
                if (n.measure) |m| try e.collect(m);
                try e.collect(n.body);
            },
            .record_type, .sum_type => |fields| for (fields) |f| try e.collect(f.term),
            .record => |fields| for (fields) |f| {
                try e.fields.join(e.arena, fields[0].name, f.name);
                try e.collect(f.term);
            },
            .field => |n| {
                _ = try e.fields.find(e.arena, n.name);
                try e.collect(n.record);
            },
            .inject => |n| {
                _ = try e.variants.find(e.arena, n.name);
                try e.collect(n.payload);
            },
            .match => |n| {
                try e.collect(n.scrutinee);
                try e.collect(n.motive);
                for (n.branches) |b| {
                    try e.variants.join(e.arena, n.branches[0].name, b.name);
                    try e.collect(b.body);
                }
            },
        }
    }

    fn encode(e: *Encoder, t: Term) Error!*const Lambda {
        e.depth += 1;
        defer e.depth -= 1;
        if (e.depth > e.budget.depth) return error.TooLarge;
        try e.budget.step();
        switch (e.core.get(t)) {
            .sort, .hole, .named => return e.symbol(.{ .term = t }),
            .int => |n| return e.make(.{ .constant = .{ .int = n } }),
            .variable => |i| return e.variable(e.scope.items[e.scope.items.len - 1 - i]),
            .pi => |n| return e.call(.{ .pi = n.multiplicity }, &.{ try e.encode(n.domain), try e.under(n.name, n.codomain) }),
            .lambda => |n| return e.under(n.name, n.body),
            .app => {
                var arguments: std.ArrayList(*const Lambda) = .empty;
                var head = t;
                while (e.core.get(head) == .app) : (head = e.core.get(head).app.func) {
                    try arguments.append(e.arena, try e.encode(e.core.get(head).app.arg));
                }
                std.mem.reverse(*const Lambda, arguments.items);
                const node = e.core.get(head);
                if (node == .builtin) return e.applied(node.builtin, arguments.items);
                return e.apply(false, try e.encode(head), arguments.items);
            },
            .let => |n| return e.apply(false, try e.under(n.name, n.body), &.{try e.encode(n.value)}),
            .ann => |n| return e.encode(n.term),
            .rec => |n| {
                const ty = try e.encode(n.ty);
                const body = try e.under(n.name, n.body);
                const measure = try e.encode(n.measure orelse return e.call(.{ .rec = false }, &.{ ty, body }));
                // One level unfolds, and calls in it stay folded. `body` is
                // in the term twice, so its duplicators have two labels.
                const folded = e.fresh();
                const recursive = try e.make(.{ .recursive = .{
                    .folded = try e.variable(folded),
                    .unfolded = try e.apply(false, body, &.{try e.variable(folded)}),
                } });
                const given = try e.call(.{ .rec = true }, &.{ ty, measure, body });
                return e.apply(false, try e.bind(false, folded, recursive), &.{given});
            },
            .builtin => |b| return e.applied(b, &.{}),
            .record_type => |fields| return e.call(.{ .record_type = fields }, try e.terms(fields)),
            .sum_type => |fields| return e.call(.{ .sum_type = fields }, try e.terms(fields)),
            .record => |fields| {
                const slots = try e.arena.alloc(u32, fields.len);
                var arguments: []*const Lambda = &.{};
                for (fields, slots, 0..) |f, *slot, i| {
                    const place = try e.fields.place(e.arena, f.name);
                    if (i == 0) arguments = try e.absentees(place.size);
                    slot.* = place.slot;
                    arguments[place.slot] = try e.encode(f.term);
                }
                return e.construct(.{ .record = .{ .fields = fields, .slots = slots } }, arguments);
            },
            .field => |n| {
                const place = try e.fields.place(e.arena, n.name);
                return e.apply(true, try e.encode(n.record), &.{
                    try e.symbol(.{ .field = n.name }),
                    try e.select(place.size, place.slot),
                });
            },
            .inject => |n| {
                const place = try e.variants.place(e.arena, n.name);
                const prong = e.fresh();
                const chosen = try e.apply(true, try e.variable(prong), &.{try e.symbol(.{ .variant = n.name })});
                var body = try e.apply(false, chosen, &.{try e.encode(n.payload)});
                var i = place.size;
                while (i > 0) {
                    i -= 1;
                    body = try e.bind(true, if (i == place.slot) prong else e.fresh(), body);
                }
                return e.bind(true, e.fresh(), body);
            },
            .match => |n| {
                const slots = try e.arena.alloc(u32, n.branches.len);
                var prongs: []*const Lambda = &.{};
                for (n.branches, slots, 0..) |b, *slot, i| {
                    const place = try e.variants.place(e.arena, b.name);
                    if (i == 0) prongs = try e.absentees(place.size);
                    slot.* = place.slot;
                    prongs[place.slot] = try e.bind(true, e.fresh(), try e.under(b.binder, b.body));
                }
                const kept = try e.call(
                    .{ .match = .{ .multiplicity = n.multiplicity, .branches = n.branches, .slots = slots, .size = prongs.len } },
                    &.{try e.under(n.motive_name, n.motive)},
                );
                return e.apply(true, try e.apply(true, try e.encode(n.scrutinee), &.{kept}), prongs);
            },
        }
    }

    /// Built-in `b` applied to `arguments`.
    fn applied(e: *Encoder, b: core.Builtin, arguments: []const *const Lambda) Error!*const Lambda {
        if (try normalizer.builtinDefinition(e.core, b)) |definition| {
            const scope = e.scope;
            defer e.scope = scope;
            e.scope = .empty;
            return e.apply(false, try e.encode(definition), arguments);
        }
        const operation: ?net.Operation = switch (b) {
            .add => .add,
            .sub => .sub,
            .mul => .mul,
            else => null,
        };
        if (operation) |o| return e.apply(false, try e.make(.{ .constant = .{ .operation = o } }), arguments);
        const n = arity(b) orelse return e.call(.{ .builtin = b }, arguments);
        if (arguments.len < n) {
            // It reads back as it is, and one more argument may complete it.
            const next = e.fresh();
            const more = try std.mem.concat(e.arena, *const Lambda, &.{ arguments, &.{try e.variable(next)} });
            return e.make(.{ .recursive = .{
                .folded = try e.call(.{ .builtin = b }, arguments),
                .unfolded = try e.bind(false, next, try e.applied(b, more)),
            } });
        }
        const a = arguments[0..n];
        const whole = switch (b) {
            .pair, .refine, .refl => try e.construct(.{ .builtin = b }, a),
            .fst, .value => try e.takeApart(b, a[2], a[0..2], try e.select(4, 2)),
            .snd, .proof => try e.takeApart(b, a[2], a[0..2], try e.select(4, 3)),
            // The result, for any proof that is `refl(A, x)`.
            .rewrite => try e.takeApart(b, a[4], a[0..4], try e.bind(true, e.fresh(), try e.bind(true, e.fresh(), try e.bind(true, e.fresh(), a[5])))),
            else => unreachable, // `arity` has no other
        };
        return e.apply(false, whole, arguments[n..]);
    }

    /// Data made of `parts`: `Λ_ Λs s @ symbol @ parts...`.
    fn construct(e: *Encoder, s: Symbol, parts: []const *const Lambda) Error!*const Lambda {
        const taker = e.fresh();
        const tagged = try e.apply(true, try e.variable(taker), &.{try e.symbol(s)});
        return e.bind(true, e.fresh(), try e.bind(true, taker, try e.apply(true, tagged, parts)));
    }

    /// `subject` taken apart by `taker`; `b` and `kept` are for reading a
    /// stuck one back.
    fn takeApart(e: *Encoder, b: core.Builtin, subject: *const Lambda, kept: []const *const Lambda, taker: *const Lambda) Error!*const Lambda {
        return e.apply(true, subject, &.{ try e.call(.{ .builtin = b }, kept), taker });
    }

    /// The function that takes data's symbol and `size` parts and gives part
    /// `slot`.
    fn select(e: *Encoder, size: u32, slot: u32) Error!*const Lambda {
        const chosen = e.fresh();
        var body = try e.variable(chosen);
        var i = size;
        while (i > 0) {
            i -= 1;
            body = try e.bind(true, if (i == slot) chosen else e.fresh(), body);
        }
        return e.bind(true, e.fresh(), body);
    }

    fn absentees(e: *Encoder, n: usize) Error![]*const Lambda {
        const all = try e.arena.alloc(*const Lambda, n);
        const absent = try e.symbol(.absent);
        @memset(all, absent);
        return all;
    }

    fn terms(e: *Encoder, fields: []const core.Field) Error![]const *const Lambda {
        const all = try e.arena.alloc(*const Lambda, fields.len);
        for (fields, all) |f, *l| l.* = try e.encode(f.term);
        return all;
    }

    /// `|name| body`, where `body` is a term under one more binder.
    fn under(e: *Encoder, name: []const u8, body: Term) Error!*const Lambda {
        const binder = e.fresh();
        try e.scope.append(e.arena, binder);
        defer _ = e.scope.pop();
        return e.make(.{ .lambda = .{ .name = name, .binder = binder, .body = try e.encode(body) } });
    }

    fn call(e: *Encoder, s: Symbol, arguments: []const *const Lambda) Error!*const Lambda {
        return e.apply(false, try e.symbol(s), arguments);
    }

    fn apply(e: *Encoder, data: bool, function: *const Lambda, arguments: []const *const Lambda) Error!*const Lambda {
        var t = function;
        for (arguments) |a| t = try e.make(.{ .apply = .{ .data = data, .function = t, .argument = a } });
        return t;
    }

    fn bind(e: *Encoder, data: bool, binder: Binder, body: *const Lambda) Error!*const Lambda {
        return e.make(.{ .lambda = .{ .data = data, .binder = binder, .body = body } });
    }

    fn variable(e: *Encoder, binder: Binder) Error!*const Lambda {
        return e.make(.{ .variable = binder });
    }

    fn symbol(e: *Encoder, s: Symbol) Error!*const Lambda {
        try e.symbols.append(e.arena, s);
        return e.make(.{ .constant = .{ .symbol = @intCast(e.symbols.items.len - 1) } });
    }

    fn fresh(e: *Encoder) Binder {
        e.binders += 1;
        return e.binders;
    }

    fn make(e: *Encoder, term: Lambda) Error!*const Lambda {
        const t = try e.arena.create(Lambda);
        t.* = term;
        return t;
    }
};

const Decoder = struct {
    core: *Core,
    arena: Allocator,
    budget: *net.Budget,
    symbols: []const Symbol,
    /// The de Bruijn level of each binder that is one in the core term.
    levels: std.AutoHashMapUnmanaged(Binder, u32) = .empty,
    depth: u32 = 0,

    fn decode(d: *Decoder, t: *const Lambda) Error!Term {
        const c = d.core;
        try d.budget.step();
        switch (t.*) {
            .variable => |binder| return c.variable(d.depth - 1 - (d.levels.get(binder) orelse return error.BrokenNet)),
            .lambda => |l| {
                if (l.data) return d.made(t);
                return c.lambda(l.name, (try d.under(t)).body);
            },
            .constant => |constant| switch (constant) {
                .int => |n| return c.int(n),
                .operation => |o| return d.operation(o),
                .partial => |p| return c.app(try d.operation(p.operation), try c.int(p.first)),
                .symbol => return d.called(constant.symbol, &.{}),
            },
            .apply => |a| {
                const head, const arguments = try d.spine(t, a.data);
                if (a.data) return d.takenApart(head, arguments);
                if (head.* == .constant and head.constant == .symbol) return d.called(head.constant.symbol, arguments);
                return d.apply(try d.decode(head), arguments);
            },
            .recursive => return error.BrokenNet, // reading a net back gives none
        }
    }

    /// The head of an application and its arguments, all of one sort.
    fn spine(d: *Decoder, t: *const Lambda, data: bool) Error!struct { *const Lambda, []const *const Lambda } {
        var arguments: std.ArrayList(*const Lambda) = .empty;
        var head = t;
        while (head.* == .apply and head.apply.data == data) : (head = head.apply.function) {
            try arguments.append(d.arena, head.apply.argument);
        }
        std.mem.reverse(*const Lambda, arguments.items);
        return .{ head, arguments.items };
    }

    /// Constant `at` applied to `arguments`.
    fn called(d: *Decoder, at: u32, arguments: []const *const Lambda) Error!Term {
        const c = d.core;
        switch (d.symbols[at]) {
            .term => |t| return d.apply(t, arguments),
            .builtin => |b| return d.apply(try c.builtin(b), arguments),
            .pi => |multiplicity| {
                if (arguments.len != 2) return error.BrokenNet;
                const domain = try d.decode(arguments[0]);
                const codomain = try d.under(arguments[1]);
                return c.pi(multiplicity, codomain.name, domain, codomain.body);
            },
            .rec => |measured| {
                const parts: usize = if (measured) 3 else 2;
                if (arguments.len < parts) return error.BrokenNet;
                const ty = try d.decode(arguments[0]);
                const measure = if (measured) try d.decode(arguments[1]) else null;
                const body = try d.under(arguments[parts - 1]);
                return d.apply(try c.rec(body.name, ty, measure, body.body), arguments[parts..]);
            },
            inline .record_type, .sum_type => |fields, tag| {
                if (arguments.len != fields.len) return error.BrokenNet;
                const parts = try c.arena.alloc(core.Field, fields.len);
                for (fields, arguments, parts) |f, a, *p| p.* = .{ .name = f.name, .term = try d.decode(a) };
                return if (tag == .record_type) c.recordType(parts) else c.sumType(parts);
            },
            .record, .field, .variant, .match, .absent => return error.BrokenNet,
        }
    }

    /// The data that `t` makes.
    fn made(d: *Decoder, t: *const Lambda) Error!Term {
        const c = d.core;
        var body = t;
        while (body.* == .lambda and body.lambda.data) body = body.lambda.body;
        if (body.* == .apply and !body.apply.data) {
            _, const arguments = try d.spine(body.apply.function, true);
            if (arguments.len != 1) return error.BrokenNet;
            const s = try d.symbolOf(arguments[0]);
            if (s != .variant) return error.BrokenNet;
            return c.inject(s.variant, try d.decode(body.apply.argument));
        }
        _, const parts = try d.spine(body, true);
        if (parts.len == 0) return error.BrokenNet;
        switch (try d.symbolOf(parts[0])) {
            .builtin => |b| return d.apply(try c.builtin(b), parts[1..]),
            .record => |r| {
                const fields = try c.arena.alloc(core.Field, r.fields.len);
                for (r.fields, r.slots, fields) |f, slot, *new| {
                    if (slot + 1 >= parts.len) return error.BrokenNet;
                    new.* = .{ .name = f.name, .term = try d.decode(parts[slot + 1]) };
                }
                return c.record(fields);
            },
            else => return error.BrokenNet,
        }
    }

    /// The stuck `subject`, taken apart by `arguments`, and what comes out
    /// taken apart again. Each time there is a constant to read back from,
    /// then what would take the data apart.
    fn takenApart(d: *Decoder, subject: *const Lambda, arguments: []const *const Lambda) Error!Term {
        const c = d.core;
        var t = try d.decode(subject);
        var rest = arguments;
        while (rest.len > 0) {
            const head, const kept = try d.spine(rest[0], false);
            const s = try d.symbolOf(head);
            const size: usize = switch (s) {
                .builtin, .field => 1,
                .match => |m| m.size,
                else => return error.BrokenNet,
            };
            if (rest.len < 1 + size) return error.BrokenNet;
            const takers = rest[1..][0..size];
            rest = rest[1 + size ..];
            switch (s) {
                .builtin => |b| {
                    t = try c.app(try d.apply(try c.builtin(b), kept), t);
                    if (b != .rewrite) continue;
                    var result = takers[0];
                    for (0..3) |_| {
                        if (result.* != .lambda) return error.BrokenNet;
                        result = result.lambda.body;
                    }
                    t = try c.app(t, try d.decode(result));
                },
                .field => |name| t = try c.field(t, name),
                .match => |m| {
                    if (kept.len != 1) return error.BrokenNet;
                    const motive = try d.under(kept[0]);
                    const branches = try c.arena.alloc(core.Branch, m.branches.len);
                    for (m.branches, m.slots, branches) |b, slot, *new| {
                        if (takers[slot].* != .lambda) return error.BrokenNet;
                        const prong = try d.under(takers[slot].lambda.body);
                        new.* = .{ .name = b.name, .binder = prong.name, .body = prong.body };
                    }
                    t = try c.match(m.multiplicity, t, motive.name, motive.body, branches);
                },
                else => unreachable, // has no size
            }
        }
        return t;
    }

    fn symbolOf(d: *Decoder, t: *const Lambda) Error!Symbol {
        if (t.* != .constant or t.constant != .symbol) return error.BrokenNet;
        return d.symbols[t.constant.symbol];
    }

    fn under(d: *Decoder, t: *const Lambda) Error!struct { name: []const u8, body: Term } {
        if (t.* != .lambda or t.lambda.data) return error.BrokenNet;
        try d.levels.put(d.arena, t.lambda.binder, d.depth);
        d.depth += 1;
        defer d.depth -= 1;
        return .{ .name = t.lambda.name, .body = try d.decode(t.lambda.body) };
    }

    fn apply(d: *Decoder, function: Term, arguments: []const *const Lambda) Error!Term {
        var t = function;
        for (arguments) |a| t = try d.core.app(t, try d.decode(a));
        return t;
    }

    fn operation(d: *Decoder, o: net.Operation) Error!Term {
        return d.core.builtin(switch (o) {
            .add => .add,
            .sub => .sub,
            .mul => .mul,
        });
    }
};
