//! The normalizer (design D6), by evaluation: terms evaluate to values,
//! where binders become closures, and values read back to terms in normal
//! form. Values are allocated from the core's arena.
//!
//! A recursive definition with a measure unfolds one level when applied:
//! inside the unfolded body, its own recursive calls stay folded. Checking
//! only ever needs one level at a time, and stopping there is what keeps it
//! finite. One without a measure may never end, so it never unfolds, and
//! an application of it stays neutral (design D6).
//! Annotations have no effect on a value and are dropped.
//!
//! A built-in applied to all its arguments reduces when its rule applies:
//! `add`, `sub` and `mul` on two literals, and each eliminator on its
//! constructor. Otherwise it stays a neutral value, as a variable would.
//! A built-in with a definition, such as `Bool`, evaluates to it at once.
//!
//! A field of a record literal and a `switch` on an injection reduce; on
//! anything else they stay neutral, with the stuck value as their head.

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const record = @import("inet/record.zig");
const syntax = @import("syntax.zig");
const timing = @import("timing.zig");
const Core = core.Core;
const Number = core.Number;
const Term = core.Term;

pub const Value = union(enum) {
    sort: core.Sort,
    int: *const Number,
    /// `term` is the `pi` node, which has the name and the multiplicity.
    pi: struct { domain: *const Value, env: Env, term: Term },
    /// `term` is the `lambda` node.
    lambda: Closure,
    /// A recursive definition not yet applied; `term` is its `rec` node.
    rec: Closure,
    /// A head that cannot reduce, applied to the arguments in `spine`.
    neutral: struct { head: Head, spine: Spine },
    record_type: []const Entry,
    record: []const Entry,
    sum_type: []const Entry,
    inject: struct { name: []const u8, payload: *const Value },
    /// A type with a name of its own, by index in `Core.definitions`; its
    /// definition stays folded until `expose` needs it.
    named: u32,
};

/// A field of a record or record type, or a variant of a sum type.
pub const Entry = struct { name: []const u8, value: *const Value };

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
    rec: *const Closure,
    builtin: core.Builtin,
    /// A field of a neutral record.
    field: *const FieldOf,
    /// A `switch` on a neutral value; `term` is the `match` node.
    match: *const MatchOn,
};
/// The field `name` of `record`. Provisional name.
pub const FieldOf = struct { record: *const Value, name: []const u8 };
/// The `match` node of `closure` on `scrutinee`. Provisional name.
pub const MatchOn = struct { scrutinee: *const Value, closure: Closure };

comptime {
    // A run makes millions, so what is large or rare is behind a pointer
    // (design D5).
    std.debug.assert(@sizeOf(Value) == 32);
}

/// The codomain of the function type `v`, under its binder.
pub fn codomainOf(c: *const Core, v: *const Value) Closure {
    return .{ .env = v.pi.env, .term = c.get(v.pi.term).pi.codomain };
}

/// The body of the lambda `l`, under its binder.
pub fn bodyOf(c: *const Core, l: Closure) Closure {
    return .{ .env = l.env, .term = c.get(l.term).lambda.body };
}

fn box(c: *Core, x: anytype) Allocator.Error!*const @TypeOf(x) {
    const p = try c.arena.create(@TypeOf(x));
    p.* = x;
    return p;
}

/// The integers from `least_small` on that need no memory of their own.
const small: [512]Number = blk: {
    var out: [512]Number = undefined;
    for (&out, 0..) |*x, i| x.* = least_small + @as(Number, i);
    break :blk out;
};
const least_small: Number = -128;

fn boxInt(c: *Core, n: Number) Allocator.Error!*const Number {
    if (n >= least_small and n < least_small + small.len) return &small[@intCast(n - least_small)];
    return box(c, n);
}

/// `t` in normal form. `t` must be closed and well typed.
pub fn normalize(c: *Core, t: Term) Allocator.Error!Term {
    return quote(c, 0, try eval(c, null, t));
}

pub fn eval(c: *Core, env: Env, t: Term) Allocator.Error!*const Value {
    const outer = timing.enter(.normalize);
    defer timing.leave(outer);
    const recorded = record.begin();
    defer record.end(recorded);
    if (recorded) record.evaluation(c, env, t);
    switch (c.get(t)) {
        .app, .match, .field, .record, .record_type, .sum_type, .inject, .pi => {},
        // The others take no work, or leave it to a part.
        else => return evalOnce(c, env, t),
    }
    const i = @backingInt(t);
    if (i < c.evaluated.items.len) {
        const last = c.evaluated.items[i];
        if (last.value) |v| if (last.env == @as(?*const anyopaque, env)) return @ptrCast(@alignCast(v));
    }
    const v = try evalOnce(c, env, t);
    if (i >= c.evaluated.items.len) {
        try c.evaluated.ensureTotalCapacity(c.lists orelse c.arena, c.nodes.items.len);
        c.evaluated.appendNTimesAssumeCapacity(.{}, c.nodes.items.len - c.evaluated.items.len);
    }
    c.evaluated.items[i] = .{ .env = env, .value = v };
    return v;
}

/// `eval` without a look at what `t` evaluated to last.
fn evalOnce(c: *Core, env: Env, t: Term) Allocator.Error!*const Value {
    return switch (c.get(t)) {
        .sort => |s| sortValue(s),
        .variable => |i| lookup(env, i),
        .pi => |n| make(c, .{ .pi = .{ .domain = try eval(c, env, n.domain), .env = env, .term = t } }),
        .lambda => make(c, .{ .lambda = .{ .env = env, .term = t } }),
        .app => evalCall(c, env, t),
        .let => |n| eval(c, try push(c, env, try eval(c, env, n.value)), n.body),
        .ann => |n| eval(c, env, n.term),
        .hole => make(c, .{ .neutral = .{ .head = .{ .hole = t }, .spine = null } }),
        .rec => make(c, .{ .rec = .{ .env = env, .term = t } }),
        .int => |n| make(c, .{ .int = try boxInt(c, n) }),
        .named => |k| make(c, .{ .named = k }),
        .builtin => |b| if (try builtinDefinition(c, b)) |d|
            eval(c, null, d)
        else
            constant(c, b),
        .record_type => |fields| make(c, .{ .record_type = try evalEntries(c, env, fields) }),
        .record => |fields| make(c, .{ .record = try evalEntries(c, env, fields) }),
        .sum_type => |variants| make(c, .{ .sum_type = try evalEntries(c, env, variants) }),
        .inject => |n| make(c, .{ .inject = .{ .name = n.name, .payload = try eval(c, env, n.payload) } }),
        .field => |n| {
            const r = try eval(c, env, n.record);
            if (r.* == .record) return find(r.record, n.name).?; // the checker found the field
            return make(c, .{ .neutral = .{ .head = .{ .field = try box(c, FieldOf{ .record = r, .name = n.name }) }, .spine = null } });
        },
        .match => |n| {
            const s = try eval(c, env, n.scrutinee);
            if (s.* == .inject) {
                for (n.branches) |b| {
                    if (std.mem.eql(u8, b.name, s.inject.name)) {
                        return instantiate(c, .{ .env = env, .term = b.body }, s.inject.payload);
                    }
                }
                unreachable; // the checker found a branch for every variant
            }
            return make(c, .{ .neutral = .{ .head = .{ .match = try box(c, MatchOn{ .scrutinee = s, .closure = .{ .env = env, .term = t } }) }, .spine = null } });
        },
    };
}

/// The value of the call `t`, with up to 16 arguments at once: a head that
/// cannot reduce makes one value, instead of one for each argument (design
/// D4).
fn evalCall(c: *Core, env: Env, t: Term) Allocator.Error!*const Value {
    // The last argument first, as the calls nest.
    var args: [16]Term = undefined;
    var n: usize = 0;
    var head = t;
    while (n < args.len and c.get(head) == .app) : (n += 1) {
        const app = c.get(head).app;
        args[n] = app.arg;
        head = app.func;
    }
    var f = try eval(c, env, head);
    while (n > 0) {
        // How many arguments the head takes before it could reduce.
        const take = if (f.* != .neutral)
            0
        else if (f.neutral.head == .builtin and arity(f.neutral.head.builtin) != null)
            arity(f.neutral.head.builtin).? -| spineLength(f.neutral.spine)
        else
            n;
        if (take == 0 or take > n) {
            n -= 1;
            f = try apply(c, f, try eval(c, env, args[n]));
            continue;
        }
        var spine = f.neutral.spine;
        for (0..take) |_| {
            n -= 1;
            spine = try push(c, spine, try eval(c, env, args[n]));
        }
        const reduced = if (f.neutral.head == .builtin) try reduce(c, f.neutral.head.builtin, spine) else null;
        f = reduced orelse try make(c, .{ .neutral = .{ .head = f.neutral.head, .spine = spine } });
    }
    return f;
}

/// How many arguments the built-in `b` takes before it may reduce, or null
/// if it never does. `reduce` has a rule for the same ones.
fn arity(b: core.Builtin) ?usize {
    return switch (b) {
        .add, .sub, .mul => 2,
        .rewrite => 6,
        .fst, .snd, .value, .proof => 3,
        else => null,
    };
}

fn evalEntries(c: *Core, env: Env, fields: []const core.Field) Allocator.Error![]const Entry {
    const entries = try c.arena.alloc(Entry, fields.len);
    for (fields, entries) |f, *e| e.* = .{ .name = f.name, .value = try eval(c, env, f.term) };
    return entries;
}

/// The value of the first entry named `name`.
pub fn find(entries: []const Entry, name: []const u8) ?*const Value {
    for (entries) |e| {
        if (std.mem.eql(u8, e.name, name)) return e.value;
    }
    return null;
}

/// The term built-in `b` stands for, if it has a definition.
pub fn builtinDefinition(c: *Core, b: core.Builtin) Allocator.Error!?Term {
    const source = definitionSource(b) orelse return null;
    if (c.builtin_definitions.get(b)) |t| return t;
    const t = syntax.parse(c, source) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.SyntaxError, error.UnknownName => unreachable, // tests read every entry
    };
    c.builtin_definitions.set(b, t);
    return t;
}

fn definitionSource(b: core.Builtin) ?[]const u8 {
    return switch (b) {
        .Bool => "union(enum) { false, true }",
        .Option => "|T| union(enum) { none, some: T }",
        .Result => "|E| |T| union(enum) { err: E, ok: T }",
        .Empty => "union(enum) {}",
        .absurd => "|A| |e| switch (0 e, |_| A) {}",
        else => null,
    };
}

pub fn apply(c: *Core, func: *const Value, arg: *const Value) Allocator.Error!*const Value {
    const outer = timing.enter(.normalize);
    defer timing.leave(outer);
    const recorded = record.begin();
    defer record.end(recorded);
    if (recorded) record.application(c, func, arg);
    return switch (func.*) {
        .lambda => |l| instantiate(c, bodyOf(c, l), arg),
        .neutral => |n| {
            const spine = try push(c, n.spine, arg);
            if (n.head == .builtin) {
                if (try reduce(c, n.head.builtin, spine)) |v| return v;
            }
            return make(c, .{ .neutral = .{ .head = n.head, .spine = spine } });
        },
        .rec => |r| if (c.get(r.term).rec.measure == null)
            make(c, .{ .neutral = .{ .head = .{ .rec = try box(c, r) }, .spine = try push(c, null, arg) } })
        else
            apply(c, try unfold(c, r), arg),
        // The checker rejects applying these.
        .sort, .int, .pi, .record_type, .record, .sum_type, .inject, .named => unreachable,
    };
}

/// Built-in `b` applied to `spine`, reduced if `spine` holds all its
/// arguments and its rule applies; null otherwise.
fn reduce(c: *Core, b: core.Builtin, spine: Spine) Allocator.Error!?*const Value {
    switch (b) {
        .add, .sub, .mul => {
            const args = saturated(spine, arity(.add).?) orelse return null;
            if (args[0].* != .int or args[1].* != .int) return null;
            const x = args[0].int.*;
            const y = args[1].int.*;
            // A result past Number stays unreduced: still an Int, just not a known one.
            const result = switch (b) {
                .add => std.math.add(Number, x, y),
                .sub => std.math.sub(Number, x, y),
                .mul => std.math.mul(Number, x, y),
                else => unreachable,
            } catch return null;
            return try make(c, .{ .int = try boxInt(c, result) });
        },
        // rewrite(A, x, y, P, refl(A, x), px) is px.
        .rewrite => {
            const args = saturated(spine, arity(.rewrite).?) orelse return null;
            _ = constructor(args[4], .refl, 2) orelse return null;
            return args[5];
        },
        .fst, .snd => {
            const args = saturated(spine, arity(.fst).?) orelse return null;
            const p = constructor(args[2], .pair, 4) orelse return null;
            return if (b == .fst) p[2] else p[3];
        },
        .value, .proof => {
            const args = saturated(spine, arity(.value).?) orelse return null;
            const r = constructor(args[2], .refine, 4) orelse return null;
            return if (b == .value) r[2] else r[3];
        },
        else => return null,
    }
}

/// How many arguments `spine` holds.
pub fn spineLength(spine: Spine) usize {
    var n: usize = 0;
    var s = spine;
    while (s) |cell| : (s = cell.next) n += 1;
    return n;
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
    const folded = try make(c, .{ .neutral = .{ .head = .{ .rec = try box(c, r) }, .spine = null } });
    return eval(c, try push(c, r.env, folded), c.get(r.term).rec.body);
}

/// Reads `v` back as a term, under `depth` enclosing binders.
pub fn quote(c: *Core, depth: u32, v: *const Value) Allocator.Error!Term {
    const outer = timing.enter(.normalize);
    defer timing.leave(outer);
    const recorded = record.begin();
    defer record.end(recorded);
    if (recorded) record.quotation(c, v);
    return switch (v.*) {
        .sort => |s| c.sort(s),
        .int => |n| c.int(n.*),
        .pi => |p| c.pi(c.get(p.term).pi.multiplicity, c.get(p.term).pi.name, try quote(c, depth, p.domain), try quoteUnder(c, depth, codomainOf(c, v))),
        .lambda => |l| c.lambda(c.get(l.term).lambda.name, try quoteUnder(c, depth, bodyOf(c, l))),
        .rec => |r| quoteRec(c, depth, r),
        .neutral => |n| quoteSpine(c, depth, n.head, n.spine),
        .record_type => |entries| c.recordType(try quoteEntries(c, depth, entries)),
        .record => |entries| c.record(try quoteEntries(c, depth, entries)),
        .sum_type => |entries| c.sumType(try quoteEntries(c, depth, entries)),
        .inject => |n| c.inject(n.name, try quote(c, depth, n.payload)),
        .named => |k| c.add(.{ .named = k }),
    };
}

/// The definition of the type `v`, if it has a name of its own and a
/// definition, and otherwise `v`. Provisional name.
pub fn expose(c: *Core, v: *const Value) Allocator.Error!*const Value {
    if (v.* != .named) return v;
    return eval(c, null, c.definitions.items[v.named] orelse return v);
}

fn quoteEntries(c: *Core, depth: u32, entries: []const Entry) Allocator.Error![]const core.Field {
    const fields = try c.arena.alloc(core.Field, entries.len);
    for (entries, fields) |e, *f| f.* = .{ .name = e.name, .term = try quote(c, depth, e.value) };
    return fields;
}

fn quoteMatch(c: *Core, depth: u32, scrutinee: *const Value, closure: Closure) Allocator.Error!Term {
    const node = c.get(closure.term).match;
    const branches = try c.arena.alloc(core.Branch, node.branches.len);
    for (node.branches, branches) |b, *q| q.* = .{
        .name = b.name,
        .binder = b.binder,
        .body = try quoteUnder(c, depth, .{ .env = closure.env, .term = b.body }),
    };
    return c.match(
        node.multiplicity,
        try quote(c, depth, scrutinee),
        node.motive_name,
        try quoteUnder(c, depth, .{ .env = closure.env, .term = node.motive }),
        branches,
    );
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
        if (node.measure) |m| try quote(c, depth, try eval(c, r.env, m)) else null,
        try quoteUnder(c, depth, .{ .env = r.env, .term = node.body }),
    );
}

fn quoteSpine(c: *Core, depth: u32, head: Head, spine: Spine) Allocator.Error!Term {
    const cell = spine orelse return switch (head) {
        .level => |l| c.variable(depth - 1 - l),
        .hole => |t| t,
        .rec => |r| quoteRec(c, depth, r.*),
        .builtin => |b| c.builtin(b),
        .field => |f| c.field(try quote(c, depth, f.record), f.name),
        .match => |m| quoteMatch(c, depth, m.scrutinee, m.closure),
    };
    return c.app(try quoteSpine(c, depth, head, cell.next), try quote(c, depth, cell.value));
}

/// The body of `closure` with its binder bound to `arg`.
pub fn instantiate(c: *Core, closure: Closure, arg: *const Value) Allocator.Error!*const Value {
    return eval(c, try push(c, closure.env, arg), closure.term);
}

/// The variable bound at de Bruijn `level`, one value for each.
pub fn variable(c: *Core, level: u32) Allocator.Error!*const Value {
    while (c.levels.items.len <= level) {
        try c.levels.append(c.arena, try make(c, .{ .neutral = .{ .head = .{ .level = @intCast(c.levels.items.len) }, .spine = null } }));
    }
    return @ptrCast(@alignCast(c.levels.items[level]));
}

/// The sort `s`.
pub fn sortValue(s: core.Sort) *const Value {
    return switch (s) {
        .type0 => &.{ .sort = .type0 },
        .type1 => &.{ .sort = .type1 },
    };
}

/// The built-in `b`, which has no definition, without arguments: one value
/// for each.
pub fn constant(c: *Core, b: core.Builtin) Allocator.Error!*const Value {
    if (c.constants.get(b)) |v| return @ptrCast(@alignCast(v));
    const v = try make(c, .{ .neutral = .{ .head = .{ .builtin = b }, .spine = null } });
    c.constants.set(b, v);
    return v;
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
