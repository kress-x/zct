//! Records each term that the normalizer gets, for `zig build compare`
//! (design D12). Off unless the build sets the option `record_dir`; then
//! every process that uses the normalizer writes a file of its own there.
//!
//! What counts is each call of `eval`, `apply` and `quote` from outside
//! `normalize.zig`, with its input as one term: the values of a scope take
//! the places of its variables, and a variable of the context stays one, by
//! its level. A value is recorded as the term it stands for, with nothing
//! evaluated for that (`known`). Equal terms are stored once, so a value
//! used twice takes no more room.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const build_options = @import("build_options");
const core = @import("../core.zig");
const normalize = @import("../normalize.zig");
const Core = core.Core;
const Node = core.Node;
const Term = core.Term;
const Value = normalize.Value;

pub const enabled = build_options.record_dir != null;

/// What a `Core` keeps for recording: the recorded term of each of its
/// values met before.
pub const Known = if (enabled) std.AutoHashMapUnmanaged(*const Value, Term) else void;

/// Variables from here on stand for the variables of the context, by level.
pub const context: u32 = 1 << 24;

/// Terms in which equal ones have the same index.
pub const Store = struct {
    core: Core,
    indices: std.StringHashMapUnmanaged(Term) = .empty,

    pub fn init(arena: Allocator) Store {
        return .{ .core = .init(arena) };
    }

    /// The term `node`, whose parts are terms of this store, and whether it
    /// is new.
    pub fn intern(s: *Store, node: Node) Allocator.Error!struct { term: Term, new: ?[]const u8 } {
        var bytes: Io.Writer.Allocating = .init(s.core.arena);
        write(&bytes.writer, node) catch return error.OutOfMemory;
        const entry = try s.indices.getOrPut(s.core.arena, bytes.written());
        if (entry.found_existing) {
            const same = entry.value_ptr.*;
            bytes.deinit();
            return .{ .term = same, .new = null };
        }
        entry.value_ptr.* = try s.core.add(node);
        return .{ .term = entry.value_ptr.*, .new = bytes.written() };
    }
};

/// The first byte of each entry in a recording.
pub const Entry = enum(u8) {
    /// A term, numbered in order from 0: its length in bytes, then what
    /// `write` wrote.
    node,
    /// A call of the normalizer: the call's number, then its term's.
    call,
};

var inside = false;
/// The calls of the normalizer so far, which it counts itself.
var calls: u32 = 0;
var arena_state: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
var store: ?Store = null;
var file: Io.File = undefined;
var buffer: [1 << 16]u8 = undefined;
var writer: Io.File.Writer = undefined;

/// Whether a call of the normalizer, which starts here, comes from outside
/// it. `end` takes the answer when it returns.
pub inline fn begin() bool {
    if (!enabled or inside) return false;
    inside = true;
    calls += 1;
    return true;
}

pub inline fn end(outside: bool) void {
    if (enabled and outside) inside = false;
}

pub fn evaluation(c: *Core, env: normalize.Env, t: Term) void {
    must(evaluated(c, env, t));
}

pub fn application(c: *Core, function: *const Value, argument: *const Value) void {
    must(applied(c, function, argument));
}

pub fn quotation(c: *Core, v: *const Value) void {
    must(quoted(c, v));
}

/// A lost record would spoil the comparison, so it stops the process.
fn must(result: anyerror!void) void {
    result catch |err| std.debug.panic("cannot record a term: {t}", .{err});
}

fn evaluated(c: *Core, env: normalize.Env, t: Term) !void {
    try open();
    try called(try substituted(c, .{ .env = env, .term = t }, 0));
}

fn applied(c: *Core, function: *const Value, argument: *const Value) !void {
    try open();
    try called(try add(.{ .app = .{ .func = try known(c, function), .arg = try known(c, argument) } }));
}

fn quoted(c: *Core, v: *const Value) !void {
    try open();
    try called(try known(c, v));
}

/// `v` as a term of the store. Nothing is evaluated for it: a closure gives
/// the term it holds, with the values of its scope in place. The normal form
/// would be the same one, but the checker never asks for it, and that of a
/// function with many paths can be too large to write down.
fn known(c: *Core, v: *const Value) anyerror!Term {
    if (c.recorded.get(v)) |t| return t;
    const t = switch (v.*) {
        .sort => |s| try add(.{ .sort = s }),
        .int => |n| try add(.{ .int = n.* }),
        .named => |k| try add(.{ .named = k }),
        .pi => |p| t: {
            const node = c.get(p.term).pi;
            break :t try add(.{ .pi = .{ .multiplicity = node.multiplicity, .name = node.name, .domain = try known(c, p.domain), .codomain = try substituted(c, normalize.codomainOf(c, v), 1) } });
        },
        .lambda => |l| try add(.{ .lambda = .{ .name = c.get(l.term).lambda.name, .body = try substituted(c, normalize.bodyOf(c, l), 1) } }),
        .rec => |r| try substituted(c, r, 0),
        .neutral => |n| try stuck(c, n.head, n.spine),
        inline .record_type, .record, .sum_type => |entries, tag| t: {
            const fields = try arena_state.allocator().alloc(core.Field, entries.len);
            for (entries, fields) |e, *f| f.* = .{ .name = e.name, .term = try known(c, e.value) };
            break :t try add(@unionInit(Node, @tagName(tag), fields));
        },
        .inject => |n| try add(.{ .inject = .{ .name = n.name, .payload = try known(c, n.payload) } }),
    };
    try c.recorded.put(c.arena, v, t);
    return t;
}

fn stuck(c: *Core, head: normalize.Head, spine: normalize.Spine) anyerror!Term {
    if (spine) |cell| {
        const function = try stuck(c, head, cell.next);
        return add(.{ .app = .{ .func = function, .arg = try known(c, cell.value) } });
    }
    return switch (head) {
        .level => |l| add(.{ .variable = context + l }),
        .hole => |t| add(c.get(t)),
        .rec => |r| substituted(c, r.*, 0),
        .builtin => |b| add(.{ .builtin = b }),
        .field => |f| add(.{ .field = .{ .record = try known(c, f.record), .name = f.name } }),
        .match => |m| {
            var node = store.?.core.get(try substituted(c, m.closure, 0));
            node.match.scrutinee = try known(c, m.scrutinee);
            return add(node);
        },
    };
}

/// The term of `closure`, under `binders` of its own, with the values of its
/// scope in place.
fn substituted(c: *Core, closure: normalize.Closure, binders: u32) anyerror!Term {
    return (Substitution{ .core = c, .env = closure.env }).copy(closure.term, binders);
}

const Substitution = struct {
    core: *Core,
    env: normalize.Env,

    pub fn copy(s: Substitution, t: Term, depth: u32) anyerror!Term {
        const node = s.core.get(t);
        if (node != .variable) return add(try mapped(arena_state.allocator(), node, s, depth));
        if (node.variable < depth) return add(node);
        var cell = s.env.?;
        for (0..node.variable - depth) |_| cell = cell.next.?;
        return known(s.core, cell.value);
    }
};

/// `node` with each part `t`, under `d` more binders, replaced by
/// `copier.copy(t, depth + d)`. `arena` holds the new lists of parts.
pub fn mapped(arena: Allocator, node: Node, copier: anytype, depth: u32) anyerror!Node {
    return switch (node) {
        .sort, .variable, .hole, .int, .builtin, .named => node,
        .pi => |n| .{ .pi = .{ .multiplicity = n.multiplicity, .name = n.name, .domain = try copier.copy(n.domain, depth), .codomain = try copier.copy(n.codomain, depth + 1) } },
        .lambda => |n| .{ .lambda = .{ .name = n.name, .body = try copier.copy(n.body, depth + 1) } },
        .app => |n| .{ .app = .{ .func = try copier.copy(n.func, depth), .arg = try copier.copy(n.arg, depth) } },
        .let => |n| .{ .let = .{ .multiplicity = n.multiplicity, .name = n.name, .value = try copier.copy(n.value, depth), .body = try copier.copy(n.body, depth + 1) } },
        .ann => |n| .{ .ann = .{ .term = try copier.copy(n.term, depth), .ty = try copier.copy(n.ty, depth) } },
        .rec => |n| .{ .rec = .{
            .name = n.name,
            .ty = try copier.copy(n.ty, depth),
            .measure = if (n.measure) |m| try copier.copy(m, depth) else null,
            .body = try copier.copy(n.body, depth + 1),
        } },
        inline .record_type, .record, .sum_type => |fields, tag| {
            const parts = try arena.alloc(core.Field, fields.len);
            for (fields, parts) |f, *p| p.* = .{ .name = f.name, .term = try copier.copy(f.term, depth) };
            return @unionInit(Node, @tagName(tag), parts);
        },
        .field => |n| .{ .field = .{ .record = try copier.copy(n.record, depth), .name = n.name } },
        .inject => |n| .{ .inject = .{ .name = n.name, .payload = try copier.copy(n.payload, depth) } },
        .match => |n| {
            const branches = try arena.alloc(core.Branch, n.branches.len);
            for (n.branches, branches) |b, *p| p.* = .{ .name = b.name, .binder = b.binder, .body = try copier.copy(b.body, depth + 1) };
            return .{ .match = .{
                .multiplicity = n.multiplicity,
                .scrutinee = try copier.copy(n.scrutinee, depth),
                .motive_name = n.motive_name,
                .motive = try copier.copy(n.motive, depth + 1),
                .branches = branches,
            } };
        },
    };
}

/// `node` in the store, and in the file if it is new.
fn add(node: Node) !Term {
    const added = try store.?.intern(node);
    if (added.new) |bytes| {
        try writer.interface.writeByte(@backingInt(Entry.node));
        try writer.interface.writeInt(u32, @intCast(bytes.len), .little);
        try writer.interface.writeAll(bytes);
        // The names in the node belong to its Core; those in the store must
        // outlive it.
        var reader: Io.Reader = .fixed(bytes);
        store.?.core.nodes.items[@backingInt(added.term)] = try read(&reader, arena_state.allocator());
    }
    return added.term;
}

fn called(t: Term) !void {
    try writer.interface.writeByte(@backingInt(Entry.call));
    try writer.interface.writeInt(u32, calls, .little);
    try writer.interface.writeInt(u32, @backingInt(t), .little);
    // Nothing tells a recording that its process ends.
    try writer.interface.flush();
}

fn open() !void {
    if (store != null) return;
    store = .init(arena_state.allocator());
    const io = std.Options.debug_io;
    var dir = try Io.Dir.cwd().createDirPathOpen(io, build_options.record_dir.?, .{});
    defer dir.close(io);
    var random: [8]u8 = undefined;
    io.random(&random);
    var name: [32]u8 = undefined;
    file = try dir.createFile(io, try std.fmt.bufPrint(&name, "{x}.terms", .{std.mem.readInt(u64, &random, .little)}), .{ .exclusive = true });
    writer = .initStreaming(file, io, &buffer);
}

/// Writes a node; its parts are written as their numbers.
fn write(w: *Io.Writer, node: Node) Io.Writer.Error!void {
    try w.writeByte(@backingInt(std.meta.activeTag(node)));
    switch (node) {
        .sort => |s| try w.writeByte(@backingInt(s)),
        .variable, .hole, .named => |i| try number(w, i),
        .int => |i| try w.writeInt(core.Number, i, .little),
        .builtin => |b| try w.writeByte(@backingInt(b)),
        .pi => |n| {
            try w.writeByte(@backingInt(n.multiplicity));
            try text(w, n.name);
            try part(w, n.domain);
            try part(w, n.codomain);
        },
        .lambda => |n| {
            try text(w, n.name);
            try part(w, n.body);
        },
        .app => |n| {
            try part(w, n.func);
            try part(w, n.arg);
        },
        .let => |n| {
            try w.writeByte(@backingInt(n.multiplicity));
            try text(w, n.name);
            try part(w, n.value);
            try part(w, n.body);
        },
        .ann => |n| {
            try part(w, n.term);
            try part(w, n.ty);
        },
        .rec => |n| {
            try text(w, n.name);
            try part(w, n.ty);
            try w.writeByte(@intFromBool(n.measure != null));
            if (n.measure) |m| try part(w, m);
            try part(w, n.body);
        },
        .record_type, .record, .sum_type => |fields| {
            try number(w, @intCast(fields.len));
            for (fields) |f| {
                try text(w, f.name);
                try part(w, f.term);
            }
        },
        .field => |n| {
            try part(w, n.record);
            try text(w, n.name);
        },
        .inject => |n| {
            try text(w, n.name);
            try part(w, n.payload);
        },
        .match => |n| {
            try w.writeByte(@backingInt(n.multiplicity));
            try part(w, n.scrutinee);
            try text(w, n.motive_name);
            try part(w, n.motive);
            try number(w, @intCast(n.branches.len));
            for (n.branches) |b| {
                try text(w, b.name);
                try text(w, b.binder);
                try part(w, b.body);
            }
        },
    }
}

fn number(w: *Io.Writer, n: u32) Io.Writer.Error!void {
    try w.writeInt(u32, n, .little);
}

fn part(w: *Io.Writer, t: Term) Io.Writer.Error!void {
    try number(w, @backingInt(t));
}

fn text(w: *Io.Writer, s: []const u8) Io.Writer.Error!void {
    try number(w, @intCast(s.len));
    try w.writeAll(s);
}

/// The node that `write` wrote. Names point into the reader's buffer, which
/// holds the whole recording.
pub fn read(r: *Io.Reader, arena: Allocator) !Node {
    const tag: std.meta.Tag(Node) = @fromBackingInt(@intCast(try r.takeByte()));
    return switch (tag) {
        .sort => .{ .sort = @fromBackingInt(@intCast(try r.takeByte())) },
        .variable => .{ .variable = try r.takeInt(u32, .little) },
        .hole => .{ .hole = try r.takeInt(u32, .little) },
        .named => .{ .named = try r.takeInt(u32, .little) },
        .int => .{ .int = try r.takeInt(core.Number, .little) },
        .builtin => .{ .builtin = @fromBackingInt(@intCast(try r.takeByte())) },
        .pi => .{ .pi = .{ .multiplicity = try readMultiplicity(r), .name = try readText(r), .domain = try readPart(r), .codomain = try readPart(r) } },
        .lambda => .{ .lambda = .{ .name = try readText(r), .body = try readPart(r) } },
        .app => .{ .app = .{ .func = try readPart(r), .arg = try readPart(r) } },
        .let => .{ .let = .{ .multiplicity = try readMultiplicity(r), .name = try readText(r), .value = try readPart(r), .body = try readPart(r) } },
        .ann => .{ .ann = .{ .term = try readPart(r), .ty = try readPart(r) } },
        .rec => .{ .rec = .{
            .name = try readText(r),
            .ty = try readPart(r),
            .measure = if (try r.takeByte() == 1) try readPart(r) else null,
            .body = try readPart(r),
        } },
        inline .record_type, .record, .sum_type => |t| {
            const fields = try arena.alloc(core.Field, try r.takeInt(u32, .little));
            for (fields) |*f| f.* = .{ .name = try readText(r), .term = try readPart(r) };
            return @unionInit(Node, @tagName(t), fields);
        },
        .field => .{ .field = .{ .record = try readPart(r), .name = try readText(r) } },
        .inject => .{ .inject = .{ .name = try readText(r), .payload = try readPart(r) } },
        .match => {
            const multiplicity = try readMultiplicity(r);
            const scrutinee = try readPart(r);
            const motive_name = try readText(r);
            const motive = try readPart(r);
            const branches = try arena.alloc(core.Branch, try r.takeInt(u32, .little));
            for (branches) |*b| b.* = .{ .name = try readText(r), .binder = try readText(r), .body = try readPart(r) };
            return .{ .match = .{ .multiplicity = multiplicity, .scrutinee = scrutinee, .motive_name = motive_name, .motive = motive, .branches = branches } };
        },
    };
}

fn readMultiplicity(r: *Io.Reader) !core.Multiplicity {
    return @fromBackingInt(@intCast(try r.takeByte()));
}

fn readPart(r: *Io.Reader) !Term {
    return @fromBackingInt(try r.takeInt(u32, .little));
}

fn readText(r: *Io.Reader) ![]const u8 {
    return r.take(try r.takeInt(u32, .little));
}
