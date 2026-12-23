//! Prints what the checker knew about a claim it could not prove as Zig
//! (diagnostics spec): the facts as comparisons, and a counterexample's
//! values as assignments. Provisional name.
//!
//! A fact is a type the arithmetic procedure reads: `le`, `lt` and
//! `Eq(Int, a, b)` print as comparisons, a record type as one fact per
//! field, a sum type as `or`, and a function into `Empty` as the negated
//! comparison. Any other type says nothing the procedure reads, and prints
//! nothing.
//!
//! An `Int` value prints as the Zig expression it stands for: a variable by
//! its name, `add`, `sub` and `mul` as operators, `len(T, xs)` as `xs.len`,
//! a call's result as the call, without the number that tells calls apart
//! or the proofs, and the value of an `if` or `switch` as its source. An
//! element read prints as `xs[i]` and a pointer read as `p.*`, without the
//! memory version, and a read through the address of local `x` as `x`.
//!
//! Values share their parts, so one written in twenty lines of Zig can be
//! a million parts long as text. A value longer than `longest` prints only
//! its outer parts, with `...` for each inner one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const core = @import("core.zig");
const normalize = @import("normalize.zig");
const Core = core.Core;
const Number = core.Number;
const Term = core.Term;
const Value = normalize.Value;

/// What the values under the binders of a function's term stand for.
/// Provisional name.
pub const Names = struct {
    /// The name of each binder, by level; `_` for one that has none.
    levels: []const []const u8,
    /// The functions that the body calls, by the `k` of `load(F, addr(F, k),
    /// 0)`, which each is in the core.
    functions: *const std.AutoHashMapUnmanaged(Number, Function),
    /// The source of each `if` or `switch` that yields a value, by the
    /// `match` node at its top.
    joins: *const std.AutoHashMapUnmanaged(Term, []const u8),
    /// The name of the local whose address `addr(T, k)` is, by `k`.
    addresses: *const std.AutoHashMapUnmanaged(Number, []const u8),
    /// For each binder, by level, the memory version it comes after, when
    /// it stands for memory at a loop's head. With the versions themselves,
    /// which grow as the translation makes them, it orders reads of memory.
    stamps: []const ?Number = &.{},
    /// The newest version of memory that each place is read in, by the
    /// place's text, as `newest` gives it: a read of an older version
    /// prints with " (earlier)", so that two reads of one place differ.
    newest: ?*const std.StringHashMapUnmanaged(Number) = null,
    /// The versions of memory that code reads now. When they are given, a
    /// read of any other prints with " (earlier)", but for a value that has
    /// a name of its own in `addresses`.
    now: ?[]const Version = null,
};

/// A version of memory: a number, or the binder that stands for it.
/// Provisional name.
pub const Version = union(enum) { int: Number, level: u32 };

/// A function that the body calls: its name as calls spell it, which starts
/// with a `.` for a method, how many arguments come before those of its
/// parameters, and how many parameters it has. Provisional name.
pub const Function = struct { name: []const u8, leading: u32, params: u32 };

/// The newest version of memory that each place is read in, by the
/// place's text, among the facts `props` and the values `atoms`, for
/// `Names.newest`. Allocated from `arena`.
pub fn newest(c: *Core, arena: Allocator, depth: u32, names: Names, props: []const *const Value, atoms: []const *const Value) Allocator.Error!std.StringHashMapUnmanaged(Number) {
    var record: std.StringHashMapUnmanaged(Number) = .empty;
    var p: Printer = .{ .c = c, .depth = depth, .arena = arena, .names = names, .record = &record };
    p.names.newest = null;
    for (props) |v| _ = try p.render(try p.prop(v, true), false);
    for (atoms) |v| _ = try p.short(v, .lowest);
    return record;
}

/// Each fact of `values`, types under `depth` binders, that says something
/// about integers, in Zig syntax, in the order given and once each.
/// Allocated from `arena`.
pub fn facts(c: *Core, arena: Allocator, depth: u32, names: Names, values: []const *const Value) Allocator.Error![]const []const u8 {
    var p: Printer = .{ .c = c, .depth = depth, .arena = arena, .names = names };
    var out: std.ArrayList([]const u8) = .empty;
    for (values) |v| {
        const prop = try p.prop(v, true);
        const parts: []const Prop = switch (prop) {
            .all => |all| all,
            else => &.{prop},
        };
        for (parts) |part| {
            const text = try p.render(part, false);
            for (out.items) |seen| {
                if (std.mem.eql(u8, seen, text)) break;
            } else try out.append(arena, text);
        }
    }
    return out.items;
}

/// The type `ty` under `depth` binders as a Zig condition, or its negation
/// when `positive` is false. Null if it says nothing about integers, and if
/// it is always true or always false. Allocated from `arena`.
pub fn claim(c: *Core, arena: Allocator, depth: u32, names: Names, ty: *const Value, positive: bool) Allocator.Error!?[]const u8 {
    var p: Printer = .{ .c = c, .depth = depth, .arena = arena, .names = names };
    const prop = try p.prop(ty, positive);
    switch (prop) {
        .all, .any => |parts| if (parts.len == 0) return null,
        .comparison => {},
    }
    return try p.render(prop, false);
}

/// The `Int` value `v` as a Zig expression, allocated from `arena`.
pub fn value(c: *Core, arena: Allocator, depth: u32, names: Names, v: *const Value) Allocator.Error![]const u8 {
    var p: Printer = .{ .c = c, .depth = depth, .arena = arena, .names = names };
    return p.short(v, .lowest);
}

/// A proposition in negation normal form: a comparison, or all or any of
/// several. `all` of none is true, and `any` of none is false.
const Prop = union(enum) {
    comparison: []const u8,
    all: []const Prop,
    any: []const Prop,
};

/// How tightly an expression binds, as Zig's operator precedence.
const Precedence = enum(u8) { lowest, comparison, shift, additive, multiplicative, primary };

/// The most parts of a value that print in full, and how deep the parts are
/// that print when it has more.
const longest = 64;
const deepest = 4;

const Printer = struct {
    c: *Core,
    depth: u32,
    arena: Allocator,
    names: Names,
    /// Where `newest` notes the version of each read it prints.
    record: ?*std.StringHashMapUnmanaged(Number) = null,
    /// How many more parts of a value to print, and how deep.
    parts: u32 = longest,
    depth_left: u32 = longest,

    /// The value `v` as `expr` prints it, or only its outer parts when it
    /// is longer than `longest`.
    fn short(p: *Printer, v: *const Value, min: Precedence) Allocator.Error![]const u8 {
        var full = p.*;
        full.parts = longest;
        full.depth_left = longest;
        var out: Writer.Allocating = .init(p.arena);
        full.expr(&out.writer, v, min) catch return error.OutOfMemory;
        if (full.parts > 0) return out.written();
        var outer = p.*;
        outer.parts = std.math.maxInt(u32);
        outer.depth_left = deepest;
        out.clearRetainingCapacity();
        outer.expr(&out.writer, v, min) catch return error.OutOfMemory;
        return out.written();
    }

    /// What the type `ty` says, or its negation when `positive` is false.
    fn prop(p: *Printer, ty: *const Value, positive: bool) Allocator.Error!Prop {
        if (args(ty, .le, 2)) |a| return p.compare(a[0], if (positive) .le else .gt, a[1]);
        if (args(ty, .lt, 2)) |a| return p.compare(a[0], if (positive) .lt else .ge, a[1]);
        if (args(ty, .Eq, 3)) |a| return p.compare(a[1], if (positive) .eq else .ne, a[2]);
        switch (ty.*) {
            .record_type => |entries| return p.junction(entries, positive, positive),
            .sum_type => |entries| return p.junction(entries, positive, !positive),
            .pi => |f| {
                const codomain = try normalize.instantiate(p.c, normalize.codomainOf(p.c, ty), try normalize.variable(p.c, p.depth));
                if (codomain.* == .sum_type and codomain.sum_type.len == 0) return p.prop(f.domain, !positive);
            },
            else => {},
        }
        return .{ .all = &.{} };
    }

    /// All of `entries` when `all`, otherwise any, each as `prop` gives it,
    /// flattened and simplified.
    fn junction(p: *Printer, entries: []const normalize.Entry, positive: bool, all: bool) Allocator.Error!Prop {
        var parts: std.ArrayList(Prop) = .empty;
        for (entries) |e| {
            const part = try p.prop(e.value, positive);
            switch (part) {
                .all => |inner| if (all) try parts.appendSlice(p.arena, inner) else if (inner.len == 0) return part else try parts.append(p.arena, part),
                .any => |inner| if (!all) try parts.appendSlice(p.arena, inner) else if (inner.len == 0) return part else try parts.append(p.arena, part),
                .comparison => try parts.append(p.arena, part),
            }
        }
        if (parts.items.len == 1) return parts.items[0];
        return if (all) .{ .all = parts.items } else .{ .any = parts.items };
    }

    const Operator = enum {
        le,
        lt,
        gt,
        ge,
        eq,
        ne,

        fn text(o: Operator) []const u8 {
            return switch (o) {
                .le => "<=",
                .lt => "<",
                .gt => ">",
                .ge => ">=",
                .eq => "==",
                .ne => "!=",
            };
        }

        fn holds(o: Operator, a: Number, b: Number) bool {
            return switch (o) {
                .le => a <= b,
                .lt => a < b,
                .gt => a > b,
                .ge => a >= b,
                .eq => a == b,
                .ne => a != b,
            };
        }

        /// The operator of `b o a`, which says what `a o b` says.
        fn swapped(o: Operator) Operator {
            return switch (o) {
                .le => .ge,
                .lt => .gt,
                .gt => .lt,
                .ge => .le,
                .eq, .ne => o,
            };
        }
    };

    /// `a o b`, with a literal on the right, or whether it holds if both
    /// are literals.
    fn compare(p: *Printer, a: *const Value, o: Operator, b: *const Value) Allocator.Error!Prop {
        if (a.* == .int and b.* == .int) return if (o.holds(a.int.*, b.int.*)) .{ .all = &.{} } else .{ .any = &.{} };
        const left, const op, const right = if (a.* == .int and b.* != .int) .{ b, o.swapped(), a } else .{ a, o, b };
        var out: Writer.Allocating = .init(p.arena);
        const w = &out.writer;
        const left_text = try p.short(left, .shift);
        const right_text = try p.short(right, .shift);
        // Two older reads of one place print alike, and say nothing.
        if (op == .eq and std.mem.eql(u8, left_text, right_text)) return .{ .all = &.{} };
        w.print("{s} {s} {s}", .{ left_text, op.text(), right_text }) catch return error.OutOfMemory;
        return .{ .comparison = out.written() };
    }

    /// `prop` as Zig, in parentheses if it is a junction `nested` in another.
    fn render(p: *Printer, prop_: Prop, nested: bool) Allocator.Error![]const u8 {
        const parts, const word, const empty = switch (prop_) {
            .comparison => |text| return text,
            .all => |parts| .{ parts, " and ", "true" },
            .any => |parts| .{ parts, " or ", "false" },
        };
        if (parts.len == 0) return empty;
        var out: Writer.Allocating = .init(p.arena);
        const w = &out.writer;
        if (nested) w.writeAll("(") catch return error.OutOfMemory;
        for (parts, 0..) |part, i| {
            if (i > 0) w.writeAll(word) catch return error.OutOfMemory;
            w.writeAll(try p.render(part, true)) catch return error.OutOfMemory;
        }
        if (nested) w.writeAll(")") catch return error.OutOfMemory;
        return out.written();
    }

    /// The value `v` as a Zig expression, in parentheses if it binds less
    /// tightly than `min`.
    fn expr(p: *Printer, w: *Writer, v: *const Value, min: Precedence) (Writer.Error || Allocator.Error)!void {
        if (p.parts == 0 or p.depth_left == 0) return w.writeAll("...");
        p.parts -= 1;
        p.depth_left -= 1;
        defer p.depth_left += 1;
        switch (v.*) {
            .int => |n| return w.print("{d}", .{n.*}),
            .inject => |i| return if (std.mem.eql(u8, i.name, "true") or std.mem.eql(u8, i.name, "false"))
                w.writeAll(i.name)
            else
                w.print(".{s}", .{i.name}),
            .neutral => {},
            else => return w.writeAll("?"),
        }
        const n = v.neutral;
        switch (n.head) {
            .level => |level| return p.applied(w, if (level < p.names.levels.len) p.names.levels[level] else "?", n.spine),
            .builtin => |b| {
                if (binary(b)) |op| if (args(v, b, 2)) |a| {
                    const own: Precedence = switch (b) {
                        .add, .sub => .additive,
                        .mul => .multiplicative,
                        else => .shift,
                    };
                    return p.infix(w, a[0], op, a[1], own, min);
                };
                if (args(v, .len, 2)) |a| {
                    try p.expr(w, a[1], .primary);
                    return w.writeAll(".len");
                }
                if (args(v, .value, 3)) |a| return p.expr(w, a[2], min);
                if (args(v, .fit, 3)) |a| return p.expr(w, a[2], min);
                if (args(v, .div, 4)) |a| return p.infix(w, a[0], "/", a[1], .multiplicative, min);
                if (args(v, .floorDiv, 3)) |a| return p.builtinCall(w, "@divFloor", &.{ a[0], a[1] });
                if (args(v, .divFloor, 2)) |a| return p.builtinCall(w, "@divFloor", &a);
                if (args(v, .divTrunc, 2)) |a| return p.builtinCall(w, "@divTrunc", &a);
                if (args(v, .min, 2)) |a| return p.builtinCall(w, "@min", &a);
                if (args(v, .max, 2)) |a| return p.builtinCall(w, "@max", &a);
                if (b == .load) {
                    if (p.c.named_values.get(v)) |name| return w.writeAll(name);
                    if (try p.called(w, n.spine)) return;
                }
                if (memoryRead(v)) |m| return p.read(w, v, m);
                if (args(v, .addr, 2)) |a| {
                    const name = if (a[1].* == .int) p.names.addresses.get(a[1].int.*) else null;
                    return w.print("&{s}", .{name orelse "?"});
                }
                if (args(v, .atArray, 6)) |a| return p.index(w, a[2], a[3]);
                if (args(v, .slice, 7)) |a| {
                    try p.expr(w, a[1], .primary);
                    try w.writeAll("[");
                    try p.expr(w, a[2], .lowest);
                    try w.writeAll("..");
                    try p.expr(w, a[3], .lowest);
                    return w.writeAll("]");
                }
                return w.print("{t}(?)", .{b});
            },
            .field => |f| {
                if (memoryRead(v)) |m| return p.read(w, v, m);
                try p.expr(w, f.record, .primary);
                return w.print(".{s}", .{f.name});
            },
            .match => |m| {
                const text = p.names.joins.get(m.closure.term) orelse "the value of an 'if' or 'switch'";
                return w.print("({s})", .{text});
            },
            .hole, .rec => return w.writeAll("?"),
        }
    }

    /// The read `v` of the memory `m`, or a field of one: its place, then
    /// " (earlier)" when the facts also read the place in a newer version
    /// of memory.
    fn read(p: *Printer, w: *Writer, v: *const Value, m: *const Value) (Writer.Error || Allocator.Error)!void {
        try p.place(w, v);
        if (p.names.now) |now| if (!p.isNamed(v)) {
            for (now) |version| switch (version) {
                .int => |n| if (m.* == .int and m.int.* == n) return,
                .level => |l| if (m.* == .neutral and m.neutral.spine == null and std.meta.eql(m.neutral.head, normalize.Head{ .level = l })) return,
            };
            return w.writeAll(" (earlier)");
        };
        const version = p.stamp(m) orelse return;
        if (p.record == null and p.names.newest == null) return;
        var plain = p.*;
        plain.record = null;
        plain.names.newest = null;
        plain.parts = longest;
        plain.depth_left = longest;
        var key: Writer.Allocating = .init(p.arena);
        plain.place(&key.writer, v) catch return error.OutOfMemory;
        const text = key.written();
        if (p.record) |record| {
            const entry = try record.getOrPut(p.arena, text);
            if (!entry.found_existing or entry.value_ptr.* < version) entry.value_ptr.* = version;
        }
        if (p.names.newest) |all| if (all.get(text)) |n| if (n > version) try w.writeAll(" (earlier)");
    }

    /// The place that the read `v` of memory reads: `xs[i]`, `p.*`, the
    /// local whose address `p` is, or a field of one of these.
    fn place(p: *Printer, w: *Writer, v: *const Value) (Writer.Error || Allocator.Error)!void {
        if (v.* == .neutral and v.neutral.head == .field) {
            const f = v.neutral.head.field;
            try p.place(w, f.record);
            return w.print(".{s}", .{f.name});
        }
        if (args(v, .at, 6)) |a| return p.index(w, a[1], a[3]);
        const a = args(v, .load, 3).?;
        if (args(a[1], .addr, 2)) |r| if (r[1].* == .int) if (p.names.addresses.get(r[1].int.*)) |name|
            return w.writeAll(name);
        try p.expr(w, a[1], .primary);
        return w.writeAll(".*");
    }

    /// The version that the memory `m` is or comes after, if known.
    /// Whether the read `v` is of an address that `Names.addresses` names, or
    /// of a field there. Provisional name.
    fn isNamed(p: *const Printer, v: *const Value) bool {
        var base = v;
        while (base.* == .neutral and base.neutral.head == .field) base = base.neutral.head.field.record;
        const a = args(base, .load, 3) orelse return false;
        const r = args(a[1], .addr, 2) orelse return false;
        return r[1].* == .int and p.names.addresses.contains(r[1].int.*);
    }

    fn stamp(p: *const Printer, m: *const Value) ?Number {
        switch (m.*) {
            .int => |n| return n.*,
            .neutral => |n| switch (n.head) {
                .level => |level| return if (n.spine == null and level < p.names.stamps.len) p.names.stamps[level] else null,
                else => return null,
            },
            else => return null,
        }
    }

    fn infix(p: *Printer, w: *Writer, a: *const Value, op: []const u8, b: *const Value, own: Precedence, min: Precedence) (Writer.Error || Allocator.Error)!void {
        const wrap = @backingInt(own) < @backingInt(min);
        if (wrap) try w.writeAll("(");
        try p.expr(w, a, own);
        try w.print(" {s} ", .{op});
        // Zig's operators group to the left, so a right operand of the same
        // precedence needs parentheses.
        try p.expr(w, b, @fromBackingInt(@intCast(@backingInt(own) + 1)));
        if (wrap) try w.writeAll(")");
    }

    fn builtinCall(p: *Printer, w: *Writer, name: []const u8, operands: []const *const Value) (Writer.Error || Allocator.Error)!void {
        try w.writeAll(name);
        try p.list(w, operands);
    }

    fn index(p: *Printer, w: *Writer, xs: *const Value, i: *const Value) (Writer.Error || Allocator.Error)!void {
        try p.expr(w, xs, .primary);
        try w.writeAll("[");
        try p.expr(w, i, .lowest);
        try w.writeAll("]");
    }

    /// The variable `name` applied to `spine`.
    fn applied(p: *Printer, w: *Writer, name: []const u8, spine: normalize.Spine) (Writer.Error || Allocator.Error)!void {
        try w.writeAll(name);
        if (spine != null) try p.list(w, try p.arguments(spine));
    }

    /// `values` as the arguments of a call.
    fn list(p: *Printer, w: *Writer, values: []const *const Value) (Writer.Error || Allocator.Error)!void {
        try w.writeAll("(");
        for (values, 0..) |operand, i| {
            if (i > 0) try w.writeAll(", ");
            try p.expr(w, operand, .lowest);
        }
        try w.writeAll(")");
    }

    /// The arguments in `spine`, first argument first.
    fn arguments(p: *Printer, spine: normalize.Spine) Allocator.Error![]const *const Value {
        var out: std.ArrayList(*const Value) = .empty;
        var cell = spine;
        while (cell) |c| : (cell = c.next) try out.append(p.arena, c.value);
        std.mem.reverse(*const Value, out.items);
        return out.items;
    }

    /// Prints a call of a function that the body calls, if `spine`, of
    /// `load`, makes one: `load(F, addr(F, k), 0)` applied to its leading
    /// arguments and its parameters.
    fn called(p: *Printer, w: *Writer, spine: normalize.Spine) (Writer.Error || Allocator.Error)!bool {
        const values = try p.arguments(spine);
        if (values.len <= 3) return false;
        const k = (args(values[1], .addr, 2) orelse return false)[1];
        const f = (if (k.* == .int) p.names.functions.get(k.int.*) else null) orelse return false;
        const first = 3 + f.leading;
        var params = values[@min(first, values.len)..@min(first + f.params, values.len)];
        // A method's call starts with its receiver, which Zig may pass by
        // address.
        if (f.name[0] == '.' and params.len > 0) {
            var receiver: Writer.Allocating = .init(p.arena);
            try p.expr(&receiver.writer, params[0], .primary);
            const text = receiver.written();
            try w.writeAll(if (std.mem.startsWith(u8, text, "&")) text[1..] else text);
            params = params[1..];
        }
        try w.writeAll(f.name);
        try p.list(w, params);
        return true;
    }
};

/// The memory that `v` reads, when `v` is a read of memory or a field of
/// one.
fn memoryRead(v: *const Value) ?*const Value {
    var base = v;
    while (base.* == .neutral and base.neutral.head == .field) base = base.neutral.head.field.record;
    if (args(base, .at, 6)) |a| return a[2];
    if (args(base, .load, 3)) |a| return a[2];
    return null;
}

fn binary(b: core.Builtin) ?[]const u8 {
    return switch (b) {
        .add => "+",
        .sub => "-",
        .mul => "*",
        .shl => "<<",
        .shr => ">>",
        else => null,
    };
}

/// The arguments of `v`, if it is the built-in `b` applied to `n` of them.
fn args(v: *const Value, b: core.Builtin, comptime n: usize) ?[n]*const Value {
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
    if (spine != null) return null;
    return out;
}

/// The facts `terms`, under binders named `levels`, as `facts` prints them.
fn expectFacts(levels: []const []const u8, terms: []const *const fn (*Core) Allocator.Error!Term, expected: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var env: normalize.Env = null;
    for (0..levels.len) |level| env = try normalize.push(&c, env, try normalize.variable(&c, @intCast(level)));
    var values: std.ArrayList(*const Value) = .empty;
    for (terms) |t| try values.append(arena.allocator(), try normalize.eval(&c, env, try t(&c)));
    const joins: std.AutoHashMapUnmanaged(Term, []const u8) = .empty;
    const addresses: std.AutoHashMapUnmanaged(Number, []const u8) = .empty;
    var functions: std.AutoHashMapUnmanaged(Number, Function) = .empty;
    try functions.put(arena.allocator(), 7, .{ .name = "f", .leading = 1, .params = 1 });
    const names: Names = .{ .levels = levels, .functions = &functions, .joins = &joins, .addresses = &addresses };
    const got = try facts(&c, arena.allocator(), @intCast(levels.len), names, values.items);
    try std.testing.expectEqual(expected.len, got.len);
    for (expected, got) |e, g| try std.testing.expectEqualStrings(e, g);
}

fn call2(c: *Core, b: core.Builtin, x: Term, y: Term) Allocator.Error!Term {
    return c.app(try c.app(try c.builtin(b), x), y);
}

test "a fact prints as a Zig comparison, with the literal on the right" {
    // Under binders a (level 0) and b (level 1): index 1 is a, index 0 is b.
    try expectFacts(&.{ "a", "b" }, &.{
        struct {
            fn f(c: *Core) Allocator.Error!Term {
                return call2(c, .le, try c.int(0), try call2(c, .sub, try c.variable(1), try call2(c, .add, try c.variable(0), try c.int(1))));
            }
        }.f,
        struct {
            fn f(c: *Core) Allocator.Error!Term {
                return call2(c, .lt, try call2(c, .mul, try call2(c, .add, try c.variable(1), try c.variable(0)), try c.int(2)), try c.int(256));
            }
        }.f,
    }, &.{ "a - (b + 1) >= 0", "(a + b) * 2 < 256" });
}

test "a record of facts prints as each fact, a sum as 'or', and a function into Empty as the negation" {
    try expectFacts(&.{"x"}, &.{
        struct {
            fn f(c: *Core) Allocator.Error!Term {
                return c.recordType(&.{
                    .{ .name = "low", .term = try call2(c, .le, try c.int(0), try c.variable(0)) },
                    .{ .name = "high", .term = try call2(c, .lt, try c.variable(0), try c.int(10)) },
                });
            }
        }.f,
        struct {
            fn f(c: *Core) Allocator.Error!Term {
                return c.pi(.many, "_", try call2(c, .lt, try c.variable(0), try c.int(5)), try c.builtin(.Empty));
            }
        }.f,
        struct {
            fn f(c: *Core) Allocator.Error!Term {
                return c.sumType(&.{
                    .{ .name = "false", .term = try call2(c, .lt, try c.variable(0), try c.int(7)) },
                    .{ .name = "true", .term = try call2(c, .le, try c.int(9), try c.variable(0)) },
                });
            }
        }.f,
        struct {
            fn f(c: *Core) Allocator.Error!Term {
                return c.builtin(.Int);
            }
        }.f,
    }, &.{ "x >= 0", "x < 10", "x >= 5", "x < 7 or x >= 9" });
}

test "a call prints by its parameters, without its number" {
    // f is function 7, of type (0 call: Int) -> (n: Int) -> Int, and n
    // (level 0) is a parameter.
    try expectFacts(&.{"n"}, &.{
        struct {
            fn f(c: *Core) Allocator.Error!Term {
                const int = try c.builtin(.Int);
                const ty = try c.pi(.zero, "call", int, try c.pi(.many, "n", int, int));
                const p = try c.app(try c.app(try c.builtin(.addr), ty), try c.int(7));
                var result = try c.app(try c.app(try c.app(try c.builtin(.load), ty), p), try c.int(0));
                result = try c.app(try c.app(result, try c.int(3)), try c.variable(0));
                return call2(c, .le, result, try c.variable(0));
            }
        }.f,
    }, &.{"f(n) <= n"});
}
