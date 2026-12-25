//! What a function that has no flow does to what its arguments lead to
//! (ownership spec, "Functions that are not checked"; design D2 of
//! `quiet-ownership`): a walk over its source, and that of what it calls,
//! which translates nothing and proves nothing. Provisional name.
//!
//! The walk ignores the order of the statements and which of them run, so
//! it says the most that a call may do. It follows values through locals,
//! fields and pointers, and names memory by its path from a parameter.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const ownership = @import("ownership.zig");
const translate = @import("translate.zig");
const Harm = ownership.Harm;
const Path = ownership.Path;
const Type = translate.Type;
const Translation = translate.Translation;

const max_params = 32;

/// Memory by its path from a parameter, where `*` follows a pointer or a
/// slice. Provisional name.
pub const Place = struct {
    param: u32,
    path: Path,

    fn same(a: Place, b: Place) bool {
        return a.param == b.param and ownership.samePath(a.path, b.path);
    }
    fn order(a: Place, b: Place) std.math.Order {
        if (a.param != b.param) return std.math.order(a.param, b.param);
        for (a.path[0..@min(a.path.len, b.path.len)], b.path[0..@min(a.path.len, b.path.len)]) |x, y| {
            const o = std.mem.order(u8, x, y);
            if (o != .eq) return o;
        }
        return std.math.order(a.path.len, b.path.len);
    }
};

/// What a function does to `place`, or, if `beyond`, to what the value there
/// leads to. If `payload`, only another value of a union or optional there
/// matters. Provisional name.
pub const Change = struct {
    place: Place,
    beyond: bool,
    payload: bool,
    harm: Harm,

    fn less(_: void, a: Change, b: Change) bool {
        const o = a.place.order(b.place);
        if (o != .eq) return o == .lt;
        if (a.beyond != b.beyond) return b.beyond;
        return b.payload and !a.payload;
    }
};

/// What a function returns, or holds in the part `in` of what it returns, or,
/// if `below`, somewhere in that part: the address of the place, the value
/// there, or something that this leads to. Provisional name.
pub const Given = struct {
    place: Place,
    kind: enum { address, value, beyond },
    /// The fields on the way, joined by dots, where `*` is an element or what
    /// a pointer to new memory points at.
    in: []const u8,
    below: bool,
    /// Whether zct cannot tell if it does.
    maybe: bool,

    fn less(_: void, a: Given, b: Given) bool {
        const o = a.place.order(b.place);
        if (o != .eq) return o == .lt;
        if (a.kind != b.kind) return @backingInt(a.kind) < @backingInt(b.kind);
        if (a.below != b.below) return b.below;
        if (a.maybe != b.maybe) return b.maybe;
        return std.mem.lessThan(u8, a.in, b.in);
    }
};

pub const Kept = enum { no, maybe, sure };

/// Which parameters a function stores something of, one bit each, in what
/// another parameter leads to: `sure` by its source, and `maybe` where a
/// callee that zct cannot read may. Provisional name.
pub const Keeps = struct {
    sure: u32 = 0,
    maybe: u32 = 0,
    /// Those of `sure` that it stores as they are, not only a part of them
    /// or a copy of what they point at.
    whole: u32 = 0,

    pub fn has(k: Keeps, param: usize) Kept {
        if (param >= max_params) return .no;
        const bit = @as(u32, 1) << @intCast(param);
        return if (k.sure & bit != 0) .sure else if (k.maybe & bit != 0) .maybe else .no;
    }
};

/// What a function does. Provisional name.
pub const Does = struct {
    changes: []const Change = &.{},
    gives: []const Given = &.{},
    /// By the parameter that it stores in. Those after the last keep nothing.
    keeps: []const Keeps = &.{},

    pub fn keptBy(d: Does, param: usize) Keeps {
        return if (param < d.keeps.len) d.keeps[param] else .{};
    }
};

/// The effects found so far in a run, by function and types. Provisional
/// name.
pub const Known = std.StringHashMapUnmanaged(?*const Does);

/// How long the types of a call may be in text: a generic function may call
/// itself with ever longer ones.
const max_key = 4096;

/// How long a path may be, how many changes a function may list, and how many
/// things a value may lead to, before the walk only says "something beyond".
const max_path = 6;
const max_changes = 96;
const max_refs = 24;
const max_in = 3;

/// What the assignment of `rhs` to `lhs`, the `len` of a slice, does to the
/// items, or null if the slice only grows.
pub fn shrinks(tree: Ast, lhs: Node.Index, rhs: Node.Index) ?Harm {
    switch (tree.nodeTag(rhs)) {
        .number_literal => return .ended,
        .add, .add_sat, .add_wrap => return null,
        .field_access => return if (std.mem.eql(u8, tree.tokenSlice(tree.nodeData(rhs).node_and_token[1]), "capacity")) null else .unsure,
        // `const new_len = list.items.len + n;` right before it.
        .identifier => {
            const name = tree.tokenSlice(tree.nodeMainToken(rhs));
            var token = tree.firstToken(lhs);
            while (token > 3) : (token -= 1) {
                if (tree.tokenTag(token) == .keyword_fn) break;
                if (tree.tokenTag(token) != .keyword_const or !std.mem.eql(u8, tree.tokenSlice(token + 1), name)) continue;
                var at = token + 2;
                while (tree.tokenTag(at) != .semicolon) : (at += 1) if (tree.tokenTag(at) == .plus) return null;
                break;
            }
            return .unsure;
        },
        else => return .unsure,
    }
}

/// What the function `f` does, for arguments of the types `types`, or null
/// if zct cannot read it.
pub fn of(t: *Translation, f: translate.Target.Function, types: []const ?Type) Allocator.Error!?*const Does {
    if (f.unit == translate.Table.std_unit) return tabled(t, f, types);
    if (types.len > max_params) return null;
    var s: Search = .{ .t = t };
    for (0..max_params) |i| try s.places.append(t.c.arena, .{ .param = @intCast(i), .path = &.{} });
    const first = switch (try s.find(f, types)) {
        .known => |known| return known,
        .open => |open| open,
    };
    // What a function does may rest on what the others do, itself included,
    // so each starts as doing nothing, and goes again when one that it calls
    // turns out to do more.
    while (s.due.pop()) |entry| {
        entry.due = false;
        s.current = entry;
        s.incomplete = false;
        const again = s.due.items.len;
        const found = try walked(&s, entry);
        if (s.incomplete) {
            // After those that it just found.
            if (!entry.due) {
                entry.due = true;
                try s.due.insert(t.c.arena, again, entry);
            }
            continue;
        }
        if (same(entry.does, found)) continue;
        entry.does = found;
        for (entry.callers.items) |caller| {
            if (caller.due) continue;
            caller.due = true;
            try s.due.append(t.c.arena, caller);
        }
    }
    const units = t.file.units;
    units.effects_lock.lockUncancelable(units.io);
    defer units.effects_lock.unlock(units.io);
    for (s.open.keys(), s.open.values()) |key, entry| {
        const place = try units.effects.getOrPut(units.arena, key);
        if (place.found_existing) continue;
        place.key_ptr.* = try units.arena.dupe(u8, key);
        place.value_ptr.* = if (entry.does) |does| kept: {
            const kept = try units.arena.create(Does);
            const changes = try units.arena.dupe(Change, does.changes);
            for (changes) |*c| c.place.path = try copied(units.arena, c.place.path);
            const gives = try units.arena.dupe(Given, does.gives);
            for (gives) |*g| {
                g.place.path = try copied(units.arena, g.place.path);
                g.in = try units.arena.dupe(u8, g.in);
            }
            kept.* = .{ .changes = changes, .gives = gives, .keeps = try units.arena.dupe(Keeps, does.keeps) };
            break :kept kept;
        } else null;
    }
    return first.does;
}

fn same(a: ?*const Does, b: ?*const Does) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    if (x.changes.len != y.changes.len or x.gives.len != y.gives.len or !std.mem.eql(u32, @ptrCast(x.keeps), @ptrCast(y.keeps))) return false;
    for (x.changes, y.changes) |p, q| if (!p.place.same(q.place) or p.beyond != q.beyond or p.payload != q.payload or p.harm != q.harm) return false;
    for (x.gives, y.gives) |p, q| if (!p.place.same(q.place) or p.kind != q.kind or p.below != q.below or !std.mem.eql(u8, p.in, q.in)) return false;
    return true;
}

fn copied(arena: Allocator, path: Path) Allocator.Error!Path {
    const out = try arena.dupe([]const u8, path);
    for (out) |*name| name.* = try arena.dupe(u8, name.*);
    return out;
}

/// A search for what a function does, over those that it leads to and that
/// no search before it settled. Provisional name.
const Search = struct {
    t: *Translation,
    open: std.StringArrayHashMapUnmanaged(*Entry) = .empty,
    /// Those to walk, the next one last.
    due: std.ArrayList(*Entry) = .empty,
    current: *Entry = undefined,
    /// Whether the current walk met a function for the first time.
    incomplete: bool = false,
    /// The memory that values lead to: first the parameters, and then each
    /// after what it is a part of.
    places: std.ArrayList(Place) = .empty,
    parts: std.HashMapUnmanaged(Part, u28, Part.Context, 80) = .empty,
    /// The parts that values hold things in, as in `Given`, from number 1 on.
    ins: std.StringArrayHashMapUnmanaged(void) = .empty,

    const Part = struct {
        of: u28,
        name: []const u8,

        const Context = struct {
            pub fn hash(_: Context, p: Part) u64 {
                return std.hash.Wyhash.hash(p.of, p.name);
            }
            pub fn eql(_: Context, a: Part, b: Part) bool {
                return a.of == b.of and std.mem.eql(u8, a.name, b.name);
            }
        };
    };

    /// The part `name` of the place `of`, or null if its path is too long.
    fn part(s: *Search, of_: u28, name: []const u8) Allocator.Error!?u28 {
        const arena = s.t.c.arena;
        const whole = s.places.items[of_];
        if (whole.path.len == max_path) return null;
        // A list or a tree goes on alike.
        if (name[0] != '*' and name[0] != '[' and ownership.hasName(whole.path, name)) return null;
        const entry = try s.parts.getOrPut(arena, .{ .of = of_, .name = name });
        if (!entry.found_existing) {
            entry.value_ptr.* = @intCast(s.places.items.len);
            try s.places.append(arena, .{ .param = whole.param, .path = try std.mem.concat(arena, []const u8, &.{ whole.path, &.{name} }) });
        }
        return entry.value_ptr.*;
    }

    /// The part number `number`.
    fn in(s: *Search, number: u16) []const u8 {
        return if (number == 0) "" else s.ins.keys()[number - 1];
    }

    /// `ref`, which something has at its part `path`, or below that.
    fn inside(s: *Search, ref: Ref, path: []const u8, below: bool) Allocator.Error!Ref {
        const arena = s.t.c.arena;
        const inner = if (below) "" else s.in(ref.in);
        var whole = if (path.len == 0) inner else if (inner.len == 0) path else try std.fmt.allocPrint(arena, "{s}.{s}", .{ path, inner });
        var out = ref;
        out.below = below or ref.below;
        var dots: usize = 0;
        for (whole, 0..) |byte, i| {
            if (byte != '.') continue;
            dots += 1;
            if (dots < max_in) continue;
            whole = whole[0..i];
            out.below = true;
            break;
        }
        out.in = 0;
        if (whole.len == 0) return out;
        const entry = try s.ins.getOrPut(arena, whole);
        out.in = std.math.cast(u16, entry.index + 1) orelse return ref.anywhere();
        return out;
    }

    /// `ref`, seen from the part `name` of what has it, or null if it is not
    /// there.
    fn from(s: *Search, ref: Ref, name: []const u8) Allocator.Error!?Ref {
        const path = s.in(ref.in);
        if (path.len == 0) return ref;
        const end = std.mem.findScalar(u8, path, '.') orelse path.len;
        if (!std.mem.eql(u8, path[0..end], name)) return null;
        var out = ref;
        out.in = 0;
        return if (end == path.len) out else try s.inside(out, path[end + 1 ..], ref.below);
    }

    const Entry = struct {
        function: translate.Target.Function,
        types: []const ?Type,
        does: ?*const Does,
        callers: std.ArrayList(*Entry) = .empty,
        due: bool = true,
        /// What each walk finds alike: the types of expressions, and what
        /// calls call.
        types_of: std.AutoHashMapUnmanaged(Node.Index, Typed) = .empty,
        /// The types that the code around gives to literals.
        expected: std.AutoHashMapUnmanaged(Node.Index, Type) = .empty,
        calls: std.AutoHashMapUnmanaged(Node.Index, Callee) = .empty,
        events: ?[]const Event = null,
        /// The nodes of its body are from `first` up to `last`.
        first: usize = 0,
        last: usize = 0,
        /// What the walks found so far. It only grows, so the search ends.
        harms: std.AutoArrayHashMapUnmanaged(Harmed, Harm) = .empty,
        result: Refs = &.{},
        keeps: [max_params]Keeps = @splat(.{}),
        /// What each local of the function leads to, in the order they are
        /// declared.
        leads: std.ArrayList(Refs) = .empty,
        /// The type of each local, null if zct does not know it.
        locals: std.ArrayList(?Type) = .empty,
        rounds: usize = 0,
    };

    fn find(s: *Search, f: translate.Target.Function, types: []const ?Type) Allocator.Error!union(enum) { known: ?*const Does, open: *Entry } {
        const t = s.t;
        const arena = t.c.arena;
        var key: std.ArrayList(u8) = .empty;
        try key.print(arena, "{d}:{d}", .{ f.unit, @backingInt(f.decl) });
        for (f.args) |b| try key.print(arena, ",{s}", .{try translate.typeText(arena, b.ty)});
        for (types) |ty| try key.print(arena, ";{s}", .{if (ty) |known| try translate.typeText(arena, known) else "?"});
        if (key.items.len > max_key or types.len > max_params) return .{ .known = null };
        if (s.open.get(key.items)) |entry| return .{ .open = entry };
        const units = t.file.units;
        {
            units.effects_lock.lockUncancelable(units.io);
            defer units.effects_lock.unlock(units.io);
            if (units.effects.get(key.items)) |known| return .{ .known = known };
        }
        const entry = try arena.create(Entry);
        entry.* = .{ .function = f, .types = try arena.dupe(?Type, types), .does = &.{} };
        try s.open.put(arena, key.items, entry);
        try s.due.append(arena, entry);
        s.incomplete = true;
        return .{ .open = entry };
    }

    /// What `f` does, as far as the search knows.
    fn does(s: *Search, f: translate.Target.Function, types: []const ?Type) Allocator.Error!?*const Does {
        if (f.unit == translate.Table.std_unit) return tabled(s.t, f, types);
        const entry = switch (try s.find(f, types)) {
            .known => |known| return known,
            .open => |open| open,
        };
        for (entry.callers.items) |caller| {
            if (caller == s.current) break;
        } else try entry.callers.append(s.t.c.arena, s.current);
        return entry.does;
    }
};

const Typed = struct { ty: ?Type, holds: Holds };

/// What a function of the std table does. Only the methods of its list
/// change anything but what they are given to change.
fn tabled(t: *Translation, f: translate.Target.Function, types: []const ?Type) Allocator.Error!?*const Does {
    const tree = t.file.table.tree;
    var buffer: [1]Node.Index = undefined;
    const proto = tree.fullFnProto(&buffer, f.decl).?;
    var it = proto.iterate(&tree);
    const first = it.next() orelse return &.{};
    if (!std.mem.eql(u8, translate.nodeText(tree, first.type_expr orelse return &.{}), "*ArrayList(T)")) return &.{};
    const pops = std.mem.eql(u8, tree.tokenSlice(proto.name_token.?), "pop");
    const does = try t.c.arena.create(Does);
    // The item, or the items of the slice, that it adds.
    const slice = std.mem.eql(u8, tree.tokenSlice(proto.name_token.?), "appendSlice");
    const adds = types.len > 2 and !(slice and types[2] != null and types[2].? == .slice and try holds(t, types[2].?.slice.elem.*, 0) == .nothing);
    does.* = .{ .keeps = try t.c.arena.dupe(Keeps, &.{.{ .sure = if (adds) 1 << 2 else 0, .whole = if (adds and !slice) 1 << 2 else 0 }}), .changes = try t.c.arena.dupe(Change, &.{.{ .place = .{ .param = 0, .path = &.{"*"} }, .beyond = true, .payload = false, .harm = if (pops) .unsure else .ended }}) };
    return does;
}

/// What a call calls: the receiver of a method, and the function and what
/// its parameters get, if zct can name it. Provisional name.
const Callee = struct {
    allocator: bool = false,
    receiver: ?Node.Index = null,
    function: ?translate.Target.Function = null,
    params: []const ?Type = &.{},
};

/// The library files whose types are a container: what they hold is one
/// memory to zct, and their names say what their methods do.
const container_files = [_][]const u8{ "array_list.zig", "hash_map.zig", "array_hash_map.zig", "multi_array_list.zig", "priority_queue.zig", "priority_dequeue.zig", "deque.zig" };

fn isContainerFile(file: []const u8) bool {
    for (container_files) |known| if (std.mem.eql(u8, known, file)) return true;
    return false;
}

fn walked(search: *Search, entry: *Search.Entry) Allocator.Error!?*const Does {
    const t = search.t;
    const f = entry.function;
    const types = entry.types;
    const saved = .{ t.source, t.bindings, t.base, t.constants, t.locals.items.len };
    defer {
        t.source, t.bindings, t.base, t.constants, const len = saved;
        t.locals.shrinkRetainingCapacity(len);
    }
    t.source = try t.sourceOf(f.unit);
    const tree = t.source.tree;
    if (tree.nodeTag(f.decl) != .fn_decl) return null;
    t.bindings = .empty;
    t.constants = .empty;
    try t.bindings.appendSlice(t.c.arena, f.args);
    t.base = t.locals.items.len;
    var w: Walk = .{ .t = t, .tree = tree, .search = search, .entry = entry, .file = t.file.libraryFile(f.unit) orelse "" };
    w.exact = isContainerFile(w.file) or std.mem.eql(u8, w.file, "Io/Reader.zig") or std.mem.eql(u8, w.file, "Io/Writer.zig");
    var buffer: [1]Node.Index = undefined;
    const proto = tree.fullFnProto(&buffer, f.decl).?;
    w.name = tree.tokenSlice(proto.name_token orelse return null);
    var it = proto.iterate(&tree);
    var i: usize = 0;
    while (it.next()) |param| : (i += 1) {
        if (i == types.len) return null;
        const name = if (param.name_token) |token| tree.tokenSlice(token) else "_";
        if (translate.typeParameter(tree, param)) {
            // Whoever calls it binds the type.
            if (types[i]) |ty| try t.bindings.append(t.c.arena, .{ .name = name, .ty = ty, .kind = .type });
            continue;
        }
        const ty: Type = types[i] orelse if (param.type_expr) |node| try t.typeOf(node) else unknown;
        // What a format string prints, it reads.
        const printed = param.anytype_ellipsis3 != null and std.mem.eql(u8, name, "args");
        try t.bindings.append(t.c.arena, .{ .name = name, .ty = ty, .kind = .value });
        try w.declare(name, ty, if (printed) &.{} else try t.c.arena.dupe(Ref, &.{.{ .place = @intCast(i), .kind = .value }}));
        if (i == 0) w.self = ty;
    }
    if (i != types.len) return null;
    if (proto.ast.return_type.unwrap()) |ret| {
        w.ret = try t.typeOf(ret);
        // Nothing uses a borrow after it.
        if (std.mem.eql(u8, translate.nodeText(tree, ret), "noreturn")) return &.{};
    }
    if (!try w.knownByName()) {
        if (entry.events == null) try w.collect(f.decl);
        const params = t.locals.items.len;
        // What a value leads to may show only further down, as in a loop.
        while (true) {
            entry.rounds += 1;
            w.changed = false;
            w.next = params - t.base;
            for (entry.events.?) |event| try w.step(event.node);
            t.locals.shrinkRetainingCapacity(params);
            if (!w.changed or search.incomplete) break;
        }
    }
    return w.done(types);
}

const unknown: Type = .{ .unknown = .{ .name = "?", .unit = translate.Table.std_unit } };

/// Whether a value of type `ty` is a pointer or a slice.
pub fn pointsOnly(ty: ?Type) bool {
    return switch (payloadOf(ty) orelse return false) {
        .pointer, .slice => true,
        else => false,
    };
}

fn payloadOf(ty: ?Type) ?Type {
    return switch (ty orelse return null) {
        .optional => |o| payloadOf(o.child.*),
        .error_union => |e| payloadOf(e.payload.*),
        else => |known| known,
    };
}

/// Whether the values of a type hold a pointer that a borrow could be of,
/// or only handles, such as an allocator: a copy of one is as good as the
/// one it was read from. Provisional name.
pub const Holds = enum { nothing, handles, pointers };

pub fn holds(t: *Translation, ty: Type, depth: usize) Allocator.Error!Holds {
    return switch (ty) {
        .int, .comptime_int, .bool, .float, .void, .enumeration, .error_set => .nothing,
        .optional => |o| holds(t, o.child.*, depth),
        .error_union => |e| holds(t, e.payload.*, depth),
        .array => |a| holds(t, a.elem.*, depth),
        .structure, .tagged_union => |c| {
            if (translate.isAllocator(ty)) return .handles;
            if (depth == 3 or isContainer(t, ty)) return .pointers;
            if (c.node == .root) if (t.file.libraryFile(c.unit)) |file| {
                if (std.mem.eql(u8, file, "Io.zig")) return .handles;
                if (std.mem.eql(u8, file, "Io/File.zig") or std.mem.eql(u8, file, "Io/Dir.zig")) return .nothing;
            };
            const members = try t.membersOf(ty);
            var most: Holds = .nothing;
            for (members) |m| most = @fromBackingInt(@max(@backingInt(most), @backingInt(try holds(t, m.ty.*, depth + 1))));
            // One with a `deinit`, such as an arena, owns something.
            if (most == .handles and try t.memberOf(c, "deinit") != null) return .pointers;
            return if (members.len > 0) most else .pointers;
        },
        .unknown => |u| if (std.mem.eql(u8, u.name, "std.Io")) .handles else if (isFlat(t, u)) .nothing else .pointers,
        else => .pointers,
    };
}

/// Whether a value of type `to` may point at something that one of type
/// `from` leads to, by their types. One that zct cannot read says nothing.
pub fn mayPoint(t: *Translation, to: Type, from: Type) Allocator.Error!bool {
    var found: std.ArrayList(Type) = .empty;
    try pointedAt(t, to, &found, 0);
    for (found.items) |ty| if (try leadsTo(t, from, ty, false, 0)) return true;
    return false;
}

/// Adds what the pointers and slices of a value of type `ty` point at.
fn pointedAt(t: *Translation, ty: Type, out: *std.ArrayList(Type), depth: usize) Allocator.Error!void {
    switch (ty) {
        .slice => |s| try out.append(t.c.arena, s.elem.*),
        .pointer => |p| try out.append(t.c.arena, if (p.child.* == .array) p.child.array.elem.* else p.child.*),
        .optional => |o| try pointedAt(t, o.child.*, out, depth),
        .error_union => |e| try pointedAt(t, e.payload.*, out, depth),
        .array => |a| try pointedAt(t, a.elem.*, out, depth),
        .structure, .tagged_union => if (depth < 2 and !isContainer(t, ty)) {
            for (try t.membersOf(ty)) |m| try pointedAt(t, m.ty.*, out, depth + 1);
        },
        else => {},
    }
}

/// Whether memory that a value of type `ty` leads to, or is if `there`,
/// holds a `wanted`.
fn leadsTo(t: *Translation, ty: Type, wanted: Type, there: bool, depth: usize) Allocator.Error!bool {
    if (there and ty.same(wanted)) return true;
    if (depth == 4) return false;
    return switch (ty) {
        .slice => |s| leadsTo(t, s.elem.*, wanted, true, depth + 1),
        .pointer => |p| leadsTo(t, p.child.*, wanted, true, depth + 1),
        .optional => |o| leadsTo(t, o.child.*, wanted, there, depth),
        .array => |a| leadsTo(t, a.elem.*, wanted, there, depth),
        .structure, .tagged_union => {
            if (translate.isAllocator(ty)) return false;
            for (try t.membersOf(ty)) |m| if (try leadsTo(t, m.ty.*, wanted, there, depth + 1)) return true;
            return false;
        },
        else => false,
    };
}

/// Whether the type `u`, which zct cannot read, is a packed struct or an
/// enum, so that its values hold no pointer that code can use.
pub fn isFlat(t: *Translation, u: Type.Unknown) bool {
    if (u.unit == translate.Table.std_unit) return false;
    const tree = t.file.unitAt(u.unit).tree;
    const decl = tree.fullVarDecl(u.node orelse return false) orelse return false;
    var buffer: [2]Node.Index = undefined;
    const container = tree.fullContainerDecl(&buffer, decl.ast.init_node.unwrap() orelse return false) orelse return false;
    if (tree.tokenTag(container.ast.main_token) == .keyword_enum) return true;
    return if (container.layout_token) |token| tree.tokenTag(token) == .keyword_packed else false;
}

/// Whether `ty` is a container of the library, a reader or a writer, whose
/// fields zct does not tell apart.
fn isContainer(t: *Translation, ty: Type) bool {
    const c = switch (ty) {
        .structure => |c| c,
        .unknown => |u| return std.mem.startsWith(u8, u.name, "std.ArrayList("),
        else => return false,
    };
    if (c.table()) return std.mem.startsWith(u8, c.name, "std.ArrayList") or std.mem.find(u8, c.name, "HashMap") != null;
    const file = t.file.libraryFile(c.unit) orelse return false;
    if (isContainerFile(file)) return true;
    return c.node == .root and (std.mem.eql(u8, file, "Io/Reader.zig") or std.mem.eql(u8, file, "Io/Writer.zig"));
}

fn isList(ty: Type) bool {
    return switch (ty) {
        .structure => |c| std.mem.startsWith(u8, c.name, "std.ArrayList"),
        .unknown => |u| std.mem.startsWith(u8, u.name, "std.ArrayList("),
        else => false,
    };
}

/// One thing that a value leads to: it is the address of `place`, the value
/// there, or something that this leads to, or the address of the local
/// `place`. The value is that, or has it in its part number `in`, or, if
/// `below`, somewhere in that. If `maybe`, only a callee that zct cannot read
/// says so.
const Ref = packed struct(u64) {
    place: u28,
    kind: enum(u2) { address, value, beyond, local },
    below: bool = false,
    in: u16 = 0,
    maybe: bool = false,
    _: u16 = 0,

    fn less(_: void, a: Ref, b: Ref) bool {
        return @as(u64, @bitCast(a)) < @as(u64, @bitCast(b));
    }

    fn whole(r: Ref) bool {
        return r.in == 0 and !r.below;
    }

    /// The same in a part that zct does not know.
    fn anywhere(r: Ref) Ref {
        return .{ .place = r.place, .kind = r.kind, .below = !r.whole(), .maybe = r.maybe };
    }
};

/// A sorted list without duplicates, never changed in place.
const Refs = []const Ref;

/// What an expression names: memory of the parameters, as addresses and what
/// is beyond, and else the value, or that of what it names in the local.
const Found = struct {
    at: Refs = &.{},
    value: Refs = &.{},
    local: ?usize = null,
    holds: Holds = .pointers,
};

const Event = struct { at: Ast.TokenIndex, node: Node.Index };

/// What a harm is to: a place, or what is beyond it.
const Harmed = struct { place: u28, beyond: bool, payload: bool };

const Walk = struct {
    t: *Translation,
    tree: Ast,
    search: *Search,
    entry: *Search.Entry,
    /// The library file the function is in, and its name.
    file: []const u8,
    name: []const u8 = "",
    /// Whether what is beyond a place is one memory, as in a container.
    exact: bool = false,
    self: ?Type = null,
    ret: ?Type = null,
    /// How many locals a round has declared.
    next: usize = 0,
    changed: bool = false,
    /// What the last `switch` tests. One inside a prong may replace it, which
    /// costs precision only where the outer one goes on.
    switched: Found = .{},

    // Sets.

    fn set(w: *Walk, refs: []Ref) Allocator.Error!Refs {
        const n = w.sorted(refs);
        if (n <= max_refs) return refs[0..n];
        // Something beyond each parameter, then.
        for (refs[0..n]) |*r| r.* = if (r.kind == .local)
            r.anywhere()
        else
            .{ .place = @intCast(w.search.places.items[r.place].param), .kind = .beyond, .below = r.anywhere().below, .maybe = r.maybe };
        return refs[0..w.sorted(refs[0..n])];
    }

    /// Sorts `refs` and drops what others of them say already. Returns how
    /// many are left.
    fn sorted(w: *Walk, refs: []Ref) usize {
        if (refs.len < 2) return refs.len;
        std.mem.sort(Ref, refs, {}, Ref.less);
        var n: usize = 1;
        for (refs[1..]) |r| if (r != refs[n - 1]) {
            refs[n] = r;
            n += 1;
        };
        var left: usize = 0;
        next: for (refs[0..n], 0..) |r, i| {
            // Those before `left` moved down, and the others are in place.
            for (refs[0..left]) |known| if (w.covers(known, r)) continue :next;
            for (refs[i + 1 .. n]) |known| if (w.covers(known, r)) continue :next;
            refs[left] = r;
            left += 1;
        }
        return left;
    }

    /// Whether `a` says all that `b` does.
    fn covers(w: *Walk, a: Ref, b: Ref) bool {
        if (a.maybe and !b.maybe) return false;
        if (a.in != b.in or a.below != b.below) {
            if (!a.below) return false;
            const x = w.search.in(a.in);
            const y = w.search.in(b.in);
            if (!std.mem.startsWith(u8, y, x) or (x.len > 0 and y.len > x.len and y[x.len] != '.')) return false;
        }
        if (a.place == b.place and a.kind == b.kind) return true;
        if (a.kind != .beyond or b.kind == .local) return false;
        const x = w.search.places.items[a.place];
        const y = w.search.places.items[b.place];
        if (isBeyond(x, y)) return true;
        return b.kind != .address and isPrefix(x, y);
    }

    /// Whether a pointer at `a` leads to `b`.
    fn isBeyond(a: Place, b: Place) bool {
        return isPrefix(a, b) and ownership.hasName(b.path[a.path.len..], "*");
    }

    fn isPrefix(a: Place, b: Place) bool {
        return a.param == b.param and a.path.len <= b.path.len and ownership.samePath(a.path, b.path[0..a.path.len]);
    }

    fn unite(w: *Walk, a: Refs, b: Refs) Allocator.Error!Refs {
        if (a.len == 0) return b;
        if (b.len == 0) return a;
        if (std.mem.eql(u64, @ptrCast(a), @ptrCast(b))) return a;
        return w.set(try std.mem.concat(w.t.c.arena, Ref, &.{ a, b }));
    }

    fn either(w: *Walk, a: Found, b: Found) Allocator.Error!Found {
        return .{ .at = try w.unite(a.at, b.at), .value = try w.unite(try w.held(a), try w.held(b)), .local = a.local orelse b.local };
    }

    fn part(w: *Walk, r: Ref, name: []const u8) Allocator.Error!Ref {
        const place = try w.search.part(r.place, name) orelse return .{ .place = r.place, .kind = .beyond, .below = r.below, .in = r.in, .maybe = r.maybe };
        return .{ .place = place, .kind = r.kind, .below = r.below, .in = r.in, .maybe = r.maybe };
    }

    /// The value in the local that `x` names, which is no memory of a
    /// parameter.
    fn held(_: *Walk, x: Found) Allocator.Error!Refs {
        return if (x.holds == .nothing) &.{} else x.value;
    }

    /// The value of what `x` names.
    fn valueOf(w: *Walk, x: Found) Allocator.Error!Refs {
        if (x.holds == .nothing) return &.{};
        if (x.at.len == 0 or x.holds == .handles) return x.value;
        const out = try w.t.c.arena.dupe(Ref, x.at);
        for (out) |*r| if (r.kind == .address) {
            r.kind = .value;
        };
        return w.unite(try w.set(out), x.value);
    }

    fn addressOf(w: *Walk, x: Found) Allocator.Error!Refs {
        const local = x.local orelse return x.at;
        return w.unite(x.at, try w.t.c.arena.dupe(Ref, &.{.{ .place = @intCast(local), .kind = .local }}));
    }

    /// What the pointer or slice `value` points at. `local` holds it.
    fn behind(w: *Walk, value: Refs, local: ?usize) Allocator.Error!Found {
        var at: std.ArrayList(Ref) = .empty;
        var inside: std.ArrayList(Ref) = .empty;
        var out: Found = .{};
        for (value) |r| {
            // In a part, so of memory that no parameter leads to.
            if (!r.whole()) {
                try inside.append(w.t.c.arena, try w.search.from(r, "*") orelse r);
                if (r.in != 0) continue;
            }
            const whole: Ref = .{ .place = r.place, .kind = r.kind, .maybe = r.maybe };
            switch (r.kind) {
                .address, .beyond => try at.append(w.t.c.arena, whole),
                .value => {
                    var to = try w.part(whole, "*");
                    if (to.kind == .value) to.kind = .address;
                    try at.append(w.t.c.arena, to);
                },
                .local => {
                    out.local = r.place;
                    out.value = try w.unite(out.value, w.entry.leads.items[r.place]);
                },
            }
        }
        // What it made itself, such as an object it allocated, is what the
        // name for it holds.
        if (value.len == 0 or inside.items.len > 0) out.local = out.local orelse local;
        out.value = try w.unite(out.value, try w.set(inside.items));
        out.at = try w.set(at.items);
        return out;
    }

    fn field(w: *Walk, x: Found, name: []const u8) Allocator.Error!Found {
        const at = try w.t.c.arena.dupe(Ref, x.at);
        for (at) |*r| if (r.kind == .address) {
            r.* = try w.part(r.*, name);
        };
        var value: std.ArrayList(Ref) = .empty;
        const element_ = std.mem.eql(u8, name, "[]");
        for (try w.held(x)) |r| {
            if (r.whole()) {
                try value.append(w.t.c.arena, if (r.kind == .value) try w.part(r, name) else r);
            } else if (element_) {
                try value.append(w.t.c.arena, try w.search.from(r, "*") orelse r);
            } else if (try w.search.from(r, name)) |inner| try value.append(w.t.c.arena, inner);
        }
        return .{ .at = try w.set(at), .value = try w.set(value.items), .local = x.local };
    }

    /// What the value `value` leads to, itself included if it is a pointer.
    fn beyond(w: *Walk, value: Refs) Allocator.Error!Refs {
        var out: std.ArrayList(Ref) = .empty;
        for (value) |r| switch (r.kind) {
            .value, .beyond => try out.append(w.t.c.arena, .{ .place = r.place, .kind = .beyond, .below = r.anywhere().below, .maybe = r.maybe }),
            .address => try out.appendSlice(w.t.c.arena, &.{ r.anywhere(), .{ .place = r.place, .kind = .beyond, .below = r.anywhere().below, .maybe = r.maybe } }),
            .local => for (w.entry.leads.items[r.place]) |inner| {
                try out.append(w.t.c.arena, .{ .place = inner.place, .kind = if (inner.kind == .value) .beyond else inner.kind, .below = true, .maybe = r.maybe or inner.maybe });
            },
        };
        return w.set(out.items);
    }

    /// `value` in the part `path` of another one, or below that.
    fn asPart(w: *Walk, value: Refs, path: []const u8, below: bool) Allocator.Error!Refs {
        const out = try w.t.c.arena.dupe(Ref, value);
        for (out) |*r| r.* = try w.search.inside(r.*, path, below);
        return w.set(out);
    }

    /// `value`, if a callee that zct cannot read gives it back.
    fn asMaybe(w: *Walk, value: Refs) Allocator.Error!Refs {
        const out = try w.t.c.arena.dupe(Ref, value);
        for (out) |*r| r.maybe = true;
        return w.set(out);
    }

    /// `value` in the memory that another one points at, or as an element.
    fn asContent(w: *Walk, value: Refs) Allocator.Error!Refs {
        const out = try w.t.c.arena.dupe(Ref, value);
        for (out) |*r| if (r.whole()) {
            r.* = try w.search.inside(r.*, "*", false);
        };
        return w.set(out);
    }

    /// What the local that `lhs` is in holds once `lhs` holds `value`.
    fn asStored(w: *Walk, lhs: Node.Index, value: Refs) Allocator.Error!Refs {
        const tree = w.tree;
        return switch (tree.nodeTag(lhs)) {
            .identifier => value,
            .grouped_expression, .unwrap_optional => w.asStored(tree.nodeData(lhs).node_and_token[0], value),
            .deref => w.asStored(tree.nodeData(lhs).node, try w.asContent(value)),
            .array_access => w.asStored(tree.nodeData(lhs).node_and_node[0], try w.asContent(value)),
            .field_access => w.asStored(tree.nodeData(lhs).node_and_token[0], try w.asPart(value, tree.tokenSlice(tree.nodeData(lhs).node_and_token[1]), false)),
            else => w.asPart(value, "", true),
        };
    }

    // What it notes.

    fn declare(w: *Walk, name: []const u8, ty: ?Type, value: Refs) Allocator.Error!void {
        const arena = w.t.c.arena;
        try w.t.locals.append(arena, .{ .name = name, .value = .{ .operand = .{ .int = 0 }, .ty = ty orelse unknown }, .mutable = true });
        if (w.next == w.entry.leads.items.len) {
            try w.entry.leads.append(arena, &.{});
            try w.entry.locals.append(arena, null);
        }
        w.entry.locals.items[w.next] = ty orelse w.entry.locals.items[w.next];
        if (ty == null or try holds(w.t, ty.?, 0) != .nothing) try w.gains(w.next, value);
        w.next += 1;
    }

    fn gains(w: *Walk, local: usize, more: Refs) Allocator.Error!void {
        const old = w.entry.leads.items[local];
        const new = try w.unite(old, more);
        if (std.mem.eql(u64, @ptrCast(old), @ptrCast(new))) return;
        w.entry.leads.items[local] = new;
        w.changed = true;
    }

    const What = struct { harm: Harm, beyond: bool = false, payload: bool = false, exact: bool = false };

    fn note(w: *Walk, place: u28, what: What) Allocator.Error!void {
        // A copy that the caller does not see.
        if (!what.beyond and !ownership.hasName(w.search.places.items[place].path, "*")) return;
        const entry = try w.entry.harms.getOrPutValue(w.t.c.arena, .{ .place = place, .beyond = what.beyond, .payload = what.payload }, what.harm);
        entry.value_ptr.* = Harm.most(entry.value_ptr.*, what.harm).?;
    }

    /// `what` happens to the memory `at`, or to what is beyond the values in
    /// it. Of something beyond a place zct cannot say for sure what it is.
    fn harm(w: *Walk, at: Refs, what: What) Allocator.Error!void {
        for (at) |r| switch (r.kind) {
            .address => {
                var less = what;
                if (r.maybe and @backingInt(less.harm) > @backingInt(Harm.unsure)) less.harm = .unsure;
                try w.note(r.place, less);
            },
            .beyond => {
                var less = what;
                less.beyond = true;
                if ((!w.exact or r.maybe) and @backingInt(less.harm) > @backingInt(Harm.unsure)) less.harm = .unsure;
                try w.note(r.place, less);
            },
            .value, .local => {},
        };
    }

    /// `most` happens to all that the value `value` leads to, or may happen,
    /// where zct does not know the part of the value.
    fn harmBeyond(w: *Walk, value: Refs, most: Harm) Allocator.Error!void {
        for (value) |r| {
            const h = if ((r.below or r.maybe) and @backingInt(most) > @backingInt(Harm.unsure)) .unsure else most;
            switch (r.kind) {
                .value => try w.note(r.place, .{ .harm = h, .beyond = true }),
                else => try w.harm(try w.beyond(&.{r}), .{ .harm = h }),
            }
        }
    }

    /// A callee that zct cannot read gets `value`. It may change what that
    /// leads to, but frees only what is beyond that (`Gap`).
    fn lend(w: *Walk, value: Refs, ty: ?Type) Allocator.Error!void {
        if (pointsOnly(ty)) {
            const x = try w.behind(value, null);
            try w.harm(x.at, .{ .harm = .unsure, .payload = true });
            try w.harm(x.at, .{ .harm = .unsure, .beyond = true });
            return w.harmBeyond(x.value, .unsure);
        }
        try w.harmBeyond(value, .unsure);
    }

    /// `value` goes to the memory `to`, or to what it leads to.
    fn keep(w: *Walk, to: Refs, value: Refs, maybe: bool) Allocator.Error!void {
        for (to) |t| {
            if (t.kind == .local) continue;
            const place = w.search.places.items[t.place];
            // A copy that the caller does not see.
            if (t.kind == .address and !ownership.hasName(place.path, "*")) continue;
            for (value) |r| {
                if (r.kind == .local) {
                    for (w.entry.leads.items[r.place]) |inner| if (inner.kind != .local) try w.keepRef(place.param, inner, maybe or t.maybe or r.maybe);
                } else try w.keepRef(place.param, r, maybe or t.maybe);
            }
        }
    }

    fn keepRef(w: *Walk, to: u32, r: Ref, maybe: bool) Allocator.Error!void {
        const from = w.search.places.items[r.place];
        if (from.param == to) return;
        // A copy of a handle borrows nothing from where it was.
        const ty = try w.typeAt(w.entry.types[from.param], from.path);
        if (ty != null and r.kind == .value and try holds(w.t, ty.?, 0) == .handles) return;
        const bit = @as(u32, 1) << @intCast(from.param);
        const kept = &w.entry.keeps[to];
        if (maybe or r.maybe) kept.maybe |= bit else kept.sure |= bit;
        if (!maybe and !r.maybe and r.kind == .value and from.path.len == 0) kept.whole |= bit;
    }

    /// The type at `place` of a value of the type `of_`, or null if zct does
    /// not know it.
    fn typeAt(w: *Walk, of_: ?Type, path: Path) Allocator.Error!?Type {
        var ty = payloadOf(of_) orelse return null;
        for (path) |name| {
            const next: ?Type = if (std.mem.eql(u8, name, "*") or std.mem.eql(u8, name, "[]")) switch (ty) {
                .pointer => |p| p.child.*,
                .slice => |x| x.elem.*,
                .array => |x| x.elem.*,
                else => null,
            } else switch (ty) {
                .structure, .tagged_union => for (try w.t.membersOf(ty)) |m| {
                    if (std.mem.eql(u8, m.name, name)) break m.ty.*;
                } else null,
                else => null,
            };
            ty = payloadOf(next) orelse return null;
        }
        return ty;
    }

    /// Those of `value` that a container may be, or that are its own memory,
    /// as opposed to what it only holds.
    fn containers(w: *Walk, value: Refs) Allocator.Error!Refs {
        var out: std.ArrayList(Ref) = .empty;
        for (value) |r| {
            const part_ = w.search.in(r.in);
            const own = !r.below and (std.mem.eql(u8, part_, "items") or std.mem.eql(u8, part_, "buffer"));
            if (r.kind == .value and !r.whole() and !own) {
                const place = w.search.places.items[r.place];
                const ty = try w.typeAt(w.entry.types[place.param], place.path);
                if (ty != null and ty.? != .unknown and !isContainer(w.t, ty.?)) continue;
            }
            try out.append(w.t.c.arena, r);
        }
        return out.items;
    }

    fn done(w: *Walk, types: []const ?Type) Allocator.Error!*const Does {
        const arena = w.t.c.arena;
        const places = w.search.places.items;
        var changes: std.ArrayList(Change) = .empty;
        const many = w.entry.harms.count() > max_changes;
        for (w.entry.harms.keys(), w.entry.harms.values()) |k, h| {
            const place = places[k.place];
            // A change to all that is beyond a place says it already.
            const said = for (w.entry.harms.keys(), w.entry.harms.values()) |other, known| {
                if (!other.beyond or other.payload or known != h and h != .written) continue;
                if (isBeyond(places[other.place], place)) break true;
            } else false;
            if (said or try w.isHandled(types[place.param], place, k.beyond)) continue;
            // Nothing writes through a `const` pointer, but the owner of what
            // is there may free it.
            if (h != .ended) if (types[place.param]) |ty| if (try w.readOnly(ty)) continue;
            const change: Change = if (many)
                .{ .place = .{ .param = place.param, .path = &.{} }, .beyond = true, .payload = false, .harm = @fromBackingInt(@min(@backingInt(h), @backingInt(Harm.unsure))) }
            else
                .{ .place = place, .beyond = k.beyond, .payload = k.payload, .harm = h };
            for (changes.items) |*known| {
                if (!known.place.same(change.place) or known.beyond != change.beyond or known.payload != change.payload) continue;
                known.harm = Harm.most(known.harm, change.harm).?;
                break;
            } else try changes.append(arena, change);
        }
        std.mem.sort(Change, changes.items, {}, Change.less);
        var gives: std.ArrayList(Given) = .empty;
        const returns = if (w.ret) |ret| try holds(w.t, ret, 0) != .nothing else true;
        var result: std.ArrayList(Ref) = .empty;
        if (returns) for (w.entry.result) |r| {
            if (r.kind != .local) try result.append(arena, r) else for (w.entry.leads.items[r.place]) |inner| {
                if (inner.kind != .local) try result.append(arena, .{ .place = inner.place, .kind = inner.kind, .below = true, .maybe = r.maybe or inner.maybe });
            }
        };
        for (try w.set(result.items)) |r| {
            try gives.append(arena, .{ .place = places[r.place], .in = w.search.in(r.in), .below = r.below, .maybe = r.maybe, .kind = switch (r.kind) {
                .address => .address,
                .value => .value,
                .beyond, .local => .beyond,
            } });
        }
        std.mem.sort(Given, gives.items, {}, Given.less);
        const does = try arena.create(Does);
        does.* = .{ .changes = changes.items, .gives = gives.items, .keeps = try arena.dupe(Keeps, w.entry.keeps[0..types.len]) };
        return does;
    }

    /// Whether a change to what is at `place`, or beyond it, is one to what a
    /// handle leads to, which no borrow is of.
    fn isHandled(w: *Walk, of_: ?Type, place: Place, is_beyond: bool) Allocator.Error!bool {
        if (try holds(w.t, of_ orelse return false, 0) == .handles) return true;
        return is_beyond and try holds(w.t, try w.typeAt(of_, place.path) orelse return false, 0) == .handles;
    }

    fn readOnly(w: *Walk, ty: Type) Allocator.Error!bool {
        return switch (ty) {
            .slice => |s| !s.mutable and try holds(w.t, s.elem.*, 0) == .nothing,
            .pointer => |p| !p.mutable and try holds(w.t, p.child.*, 0) == .nothing,
            .optional => |o| w.readOnly(o.child.*),
            else => false,
        };
    }

    // Types.

    fn typed(w: *Walk, node: Node.Index) Allocator.Error!Typed {
        if (w.entry.types_of.get(node)) |known| return known;
        const found = try w.t.staticType(node) orelse try w.t.literalType(node) orelse try w.unread(node);
        const ty = if (found != null and found.? == .unknown and std.mem.eql(u8, found.?.unknown.name, "?")) null else found;
        const out: Typed = .{ .ty = ty, .holds = if (ty) |known| try holds(w.t, known, 0) else .pointers };
        if (ty != null or w.entry.rounds > 1) try w.entry.types_of.put(w.t.c.arena, node, out);
        return out;
    }

    /// The type of what zct does not read elsewhere: the result of a call
    /// such as `.init(x)`, and operators, casts and comparisons, which are
    /// plain.
    fn unread(w: *Walk, node: Node.Index) Allocator.Error!?Type {
        const tree = w.tree;
        return switch (tree.nodeTag(node)) {
            .number_literal, .char_literal => .comptime_int,
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or, .bool_not => .bool,
            .call, .call_comma, .call_one, .call_one_comma => if (isDotCall(tree, node)) w.entry.expected.get(node) else null,
            .@"try", .@"comptime", .@"nosuspend" => w.unreadPayload(tree.nodeData(node).node),
            .address_of => address: {
                const child = (try w.typed(tree.nodeData(node).node)).ty orelse break :address null;
                break :address try w.pointerTo(child);
            },
            .@"catch", .@"orelse" => payloadOf((try w.typed(tree.nodeData(node).node_and_node[0])).ty),
            else => null,
        };
    }

    fn unreadPayload(w: *Walk, node: Node.Index) Allocator.Error!?Type {
        return payloadOf((try w.typed(node)).ty);
    }

    fn pointerTo(w: *Walk, child: Type) Allocator.Error!Type {
        const kept = try w.t.c.arena.create(Type);
        kept.* = child;
        return .{ .pointer = .{ .name = "*", .child = kept, .mutable = true } };
    }

    /// The code around gives `node` the type `ty`.
    fn expect(w: *Walk, node: Node.Index, ty: ?Type) Allocator.Error!void {
        const known = payloadOf(ty) orelse return;
        const tree = w.tree;
        switch (tree.nodeTag(node)) {
            .@"try", .@"comptime", .@"nosuspend" => return w.expect(tree.nodeData(node).node, known),
            .grouped_expression => return w.expect(tree.nodeData(node).node_and_token[0], known),
            .@"catch", .@"orelse" => return w.expect(tree.nodeData(node).node_and_node[0], known),
            .call, .call_comma, .call_one, .call_one_comma => {},
            else => {
                var buffer: [2]Node.Index = undefined;
                const full = tree.fullStructInit(&buffer, node) orelse return;
                if (full.ast.type_expr != .none or known != .structure) return;
                const members = try w.t.membersOf(known);
                for (full.ast.fields) |value| {
                    const name = tree.tokenSlice(tree.firstToken(value) - 2);
                    for (members) |m| if (std.mem.eql(u8, m.name, name)) try w.expect(value, m.ty.*);
                }
                return;
            },
        }
        if (isDotCall(tree, node)) try w.entry.expected.put(w.t.c.arena, node, known);
    }

    /// Whether `node` is a call such as `.init(x)`.
    fn isDotCall(tree: Ast, node: Node.Index) bool {
        var buffer: [1]Node.Index = undefined;
        const full = tree.fullCall(&buffer, node) orelse return false;
        return tree.nodeTag(full.ast.fn_expr) == .enum_literal;
    }

    // Names that say more than the source.

    /// Whether the name of the function says what it does better than its
    /// source would: a hash map only marks what it removes.
    fn knownByName(w: *Walk) Allocator.Error!bool {
        const self = w.self orelse return false;
        const by_pointer = self == .pointer;
        const place: u28 = if (by_pointer) (try w.search.part(0, "*")).? else 0;
        const all = try w.t.c.arena.dupe(Ref, &.{.{ .place = place, .kind = .beyond }});
        if (std.mem.eql(u8, w.file, "Io/Writer.zig")) {
            if (!by_pointer or !isContainer(w.t, self.pointer.child.*)) return false;
            // Each of the others may drain the buffer, or move it to grow.
            if (!starts(w.name, &.{ "buffered", "unusedCapacity", "undo", "advance" })) try w.note(place, .{ .harm = .shuffled, .beyond = true });
            w.entry.result = all;
            return true;
        }
        if (!isContainerFile(w.file) or !isContainer(w.t, if (by_pointer) self.pointer.child.* else self)) return false;
        // A copy of an item, which stays good without the list.
        if (starts(w.name, &.{ "get", "peek", "front", "back", "pop", "fetch", "orderedRemove", "swapRemove", "remove" }) and !starts(w.name, &.{ "getPtr", "getEntry", "getOrPut", "getKeyPtr" })) {
            const item = (try w.search.part(place, "[]")).?;
            w.entry.result = try w.t.c.arena.dupe(Ref, &.{ .{ .place = item, .kind = .value }, .{ .place = item, .kind = .value, .below = true } });
        }
        if (starts(w.name, &.{ "get", "contains", "count", "capacity", "iterator", "keyIterator", "valueIterator", "keys", "values", "items", "slice", "lockPointers", "unlockPointers", "eql", "hash", "first", "last", "peek", "front", "back", "at", "unusedCapacity", "allocatedSlice", "clone" }) and !starts(w.name, &.{"getOrPut"})) {
            if (w.entry.result.len == 0 and !starts(w.name, &.{"clone"})) w.entry.result = all;
            return true;
        }
        if (!by_pointer) return false;
        // Each place then has one of the items, as after a write to each.
        if (starts(w.name, &.{"sort"})) {
            try w.note(place, .{ .harm = .written, .beyond = true });
            return true;
        }
        const assumes = std.mem.find(u8, w.name, "AssumeCapacity") != null;
        // A list moves other items to where the removed one was.
        const ends = starts(w.name, &.{ "clear", "remove", "fetchRemove", "ordered", "swap", "fetchOrdered", "fetchSwap", "replace", "shrink", "insert", "deinit" });
        // Its items may stay where they are, or move.
        const pops = starts(w.name, &.{ "pop", "toOwnedSlice" });
        const grows = starts(w.name, &.{ "append", "add", "put", "getOrPut", "fetchPut", "ensure", "resize", "expand", "print", "writer", "push", "update", "grow", "setCapacity", "rehash" });
        if (!ends and !pops and !grows) return false;
        // What it gives may be the item that was there.
        if (grows) w.entry.result = all;
        if (grows or starts(w.name, &.{ "insert", "replace", "ordered" })) try w.adds();
        if (grows and assumes) return true;
        const removes = std.mem.eql(u8, w.file, "hash_map.zig") and starts(w.name, &.{ "remove", "fetchRemove" });
        try w.note(place, .{ .harm = if (pops) .unsure else if (removes) .removed else .ended, .beyond = true });
        return true;
    }

    /// The function, of a container, adds the items, keys and values that it
    /// gets to it.
    fn adds(w: *Walk) Allocator.Error!void {
        var buffer: [1]Node.Index = undefined;
        const proto = w.tree.fullFnProto(&buffer, w.entry.function.decl).?;
        var it = proto.iterate(&w.tree);
        var i: u5 = 0;
        while (it.next()) |param| : (i += 1) {
            if (i == 0) continue;
            const text = translate.nodeText(w.tree, param.type_expr orelse continue);
            if (w.entry.types[i]) |ty| if (ty == .slice and text[0] == '[' and try holds(w.t, ty.slice.elem.*, 0) == .nothing) continue;
            for ([_][]const u8{ "T", "K", "V", "Elem", "[]const T", "[]const K", "[]const V", "[]const Elem" }) |known| {
                if (!std.mem.eql(u8, text, known)) continue;
                w.entry.keeps[0].sure |= @as(u32, 1) << i;
                if (text[0] != '[') w.entry.keeps[0].whole |= @as(u32, 1) << i;
            }
        }
    }

    fn starts(name: []const u8, with: []const []const u8) bool {
        for (with) |start| if (std.mem.startsWith(u8, name, start)) return true;
        return false;
    }

    // The code.

    /// Lists what may matter in the body of the function `decl`, in the
    /// order of the source.
    fn collect(w: *Walk, decl: Node.Index) Allocator.Error!void {
        const tree = w.tree;
        var events: std.ArrayList(Event) = .empty;
        const end = tree.lastToken(decl);
        const start = tree.firstToken(tree.nodeData(decl).node_and_node[1]);
        w.entry.first = @backingInt(decl) + 1;
        w.entry.last = tree.nodes.len;
        for (@backingInt(decl) + 1..tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            const main = tree.nodeMainToken(node);
            if (main > end) {
                w.entry.last = i;
                break;
            }
            if (main < start) continue;
            const at = switch (tree.nodeTag(node)) {
                .simple_var_decl, .local_var_decl, .aligned_var_decl, .global_var_decl => tree.lastToken(node),
                .assign_destructure => tree.lastToken(node),
                .@"if", .if_simple => (tree.fullIf(node).?.payload_token orelse tree.fullIf(node).?.error_token orelse continue),
                .@"while", .while_simple, .while_cont => (tree.fullWhile(node).?.payload_token orelse continue),
                .@"for", .for_simple => tree.fullFor(node).?.payload_token,
                .switch_case, .switch_case_one, .switch_case_inline, .switch_case_inline_one => (tree.fullSwitchCase(node).?.payload_token orelse continue),
                .@"switch", .switch_comma, .@"return" => main,
                .call, .call_comma, .call_one, .call_one_comma => tree.lastToken(node),
                .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => tree.lastToken(node),
                else => |tag| if (translate.isAssignmentNode(tag)) tree.lastToken(node) else continue,
            };
            try events.append(w.t.c.arena, .{ .at = at, .node = node });
        }
        std.mem.sort(Event, events.items, {}, struct {
            fn less(_: void, a: Event, b: Event) bool {
                // What is inside another comes first.
                return a.at < b.at or (a.at == b.at and @backingInt(a.node) > @backingInt(b.node));
            }
        }.less);
        w.entry.events = events.items;
    }

    fn step(w: *Walk, node: Node.Index) Allocator.Error!void {
        const tree = w.tree;
        if (tree.fullVarDecl(node)) |decl| {
            const name = tree.tokenSlice(decl.ast.mut_token + 1);
            const init = decl.ast.init_node.unwrap() orelse return w.declare(name, null, &.{});
            const ty = if (decl.ast.type_node.unwrap()) |n| try w.t.typeOf(n) else (try w.typed(init)).ty;
            if (decl.ast.type_node != .none) try w.expect(init, ty);
            return w.declare(name, ty, try w.valueOf(try w.eval(init)));
        }
        switch (tree.nodeTag(node)) {
            .assign_destructure => {
                const full = tree.assignDestructure(node);
                const value = try w.beyond(try w.valueOf(try w.eval(full.ast.value_expr)));
                for (full.ast.variables) |variable| {
                    // Each new one is a step of its own already, without a
                    // value.
                    if (tree.fullVarDecl(variable)) |decl| {
                        try w.declare(tree.tokenSlice(decl.ast.mut_token + 1), null, value);
                    } else try w.store(variable, value, null);
                }
            },
            .@"if", .if_simple => {
                const full = tree.fullIf(node).?;
                if (full.payload_token) |token| try w.capture(token, full.ast.cond_expr);
                if (full.error_token) |token| try w.declare(tree.tokenSlice(token), null, &.{});
            },
            .@"while", .while_simple, .while_cont => try w.capture(tree.fullWhile(node).?.payload_token.?, tree.fullWhile(node).?.ast.cond_expr),
            .@"for", .for_simple => {
                const full = tree.fullFor(node).?;
                var token = full.payload_token;
                for (full.ast.inputs) |input| {
                    const pointer = tree.tokenTag(token) == .asterisk;
                    const name = tree.tokenSlice(token + @intFromBool(pointer));
                    token += if (pointer) 3 else 2;
                    if (tree.nodeTag(input) == .for_range) {
                        try w.declare(name, null, &.{});
                        continue;
                    }
                    const ty = (try w.typed(input)).ty;
                    const elem = elementOf(ty);
                    const x = try w.element(try w.eval(input), ty);
                    if (!pointer) try w.declare(name, elem, try w.valueOf(x)) else try w.declare(name, if (elem) |e| try w.pointerTo(e) else null, try w.addressOf(x));
                }
            },
            .switch_case, .switch_case_one, .switch_case_inline, .switch_case_inline_one => {
                const full = tree.fullSwitchCase(node).?;
                const token = full.payload_token.?;
                const pointer = tree.tokenTag(token) == .asterisk;
                const one = full.ast.values.len == 1 and tree.nodeTag(full.ast.values[0]) == .enum_literal;
                const x = if (one) try w.field(w.switched, tree.tokenSlice(tree.nodeMainToken(full.ast.values[0]))) else w.switched;
                const value = if (pointer) try w.addressOf(x) else try w.valueOf(x);
                try w.declare(tree.tokenSlice(token + @intFromBool(pointer)), null, if (one) value else try w.unite(value, try w.beyond(value)));
            },
            .@"switch", .switch_comma => w.switched = try w.eval(tree.fullSwitch(node).?.ast.condition),
            .@"return" => {
                const operand = tree.nodeData(node).opt_node.unwrap() orelse return;
                try w.expect(operand, w.ret);
                w.entry.result = try w.unite(w.entry.result, try w.valueOf(try w.eval(operand)));
            },
            .call, .call_comma, .call_one, .call_one_comma => _ = try w.call(node, true),
            .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (!std.mem.eql(u8, name, "@memcpy") and !std.mem.eql(u8, name, "@memmove") and !std.mem.eql(u8, name, "@memset")) return;
                var buffer: [2]Node.Index = undefined;
                const to = tree.builtinCallParams(&buffer, node).?[0];
                const x = try w.behind(try w.valueOf(try w.eval(to)), null);
                try w.harm(x.at, .{ .harm = .shuffled });
                const from = tree.builtinCallParams(&buffer, node).?[1];
                const value = if (std.mem.eql(u8, name, "@memset")) try w.valueOf(try w.eval(from)) else copied_: {
                    const elem = elementOf((try w.typed(from)).ty) orelse break :copied_ &.{};
                    if (try holds(w.t, elem, 0) == .nothing) break :copied_ &.{};
                    break :copied_ try w.valueOf(try w.behind(try w.valueOf(try w.eval(from)), null));
                };
                try w.keep(x.at, value, false);
            },
            .assign => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                try w.expect(rhs, (try w.typed(lhs)).ty);
                try w.store(lhs, try w.valueOf(try w.eval(rhs)), rhs);
            },
            else => {
                const lhs = tree.nodeData(node).node_and_node[0];
                const grows = switch (tree.nodeTag(node)) {
                    .assign_add, .assign_add_wrap, .assign_add_sat => true,
                    else => false,
                };
                if (!grows) if (try w.lengthOf(lhs)) |items| try w.harm(items, .{ .harm = .unsure });
            },
        }
    }

    /// The items of the slice whose `len` is `node`.
    fn lengthOf(w: *Walk, node: Node.Index) Allocator.Error!?Refs {
        if (w.tree.nodeTag(node) != .field_access) return null;
        const lhs, const token = w.tree.nodeData(node).node_and_token;
        if (!std.mem.eql(u8, w.tree.tokenSlice(token), "len")) return null;
        const ty = (try w.typed(lhs)).ty;
        if (ty != null and ty.? != .slice and ty.? != .unknown) return null;
        return (try w.behind(try w.valueOf(try w.eval(lhs)), null)).at;
    }

    /// Code gives the place `lhs` a value, that of `rhs` if it is known.
    fn store(w: *Walk, lhs: Node.Index, value: Refs, rhs: ?Node.Index) Allocator.Error!void {
        const tree = w.tree;
        if (rhs) |r| if (try w.lengthOf(lhs)) |items| {
            if (shrinks(tree, lhs, r)) |h| try w.harm(items, .{ .harm = h });
            return;
        };
        const to = try w.eval(lhs);
        if (to.local) |local| {
            try w.gains(local, try w.asStored(lhs, value));
        }
        if (to.at.len == 0) return;
        try w.keep(to.at, value, false);
        const gone = if (rhs) |r| tree.nodeTag(r) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(r)), "undefined") else false;
        if (gone) return w.harm(to.at, .{ .harm = .ended });
        for (to.at) |ref| if (tree.nodeTag(lhs) == .array_access or try w.isElement(ref)) try w.harm(&.{ref}, .{ .harm = .shuffled });
        // Another value ends nothing but what points into the payload that
        // was there.
        const ty = (try w.typed(lhs)).ty orelse return;
        switch (ty) {
            .optional, .tagged_union => try w.harm(to.at, .{ .harm = .unsure, .payload = true }),
            .structure => try w.harm(to.at, .{ .harm = .written }),
            else => {},
        }
    }

    /// Whether `ref` is the address of a whole element of a slice.
    fn isElement(w: *Walk, ref: Ref) Allocator.Error!bool {
        const place = w.search.places.items[ref.place];
        if (ref.kind != .address or place.path.len == 0 or !std.mem.eql(u8, place.path[place.path.len - 1], "*")) return false;
        const ty = try w.typeAt(w.entry.types[place.param], place.path[0 .. place.path.len - 1]) orelse return false;
        return ty == .slice;
    }

    fn capture(w: *Walk, token: Ast.TokenIndex, of_: Node.Index) Allocator.Error!void {
        const pointer = w.tree.tokenTag(token) == .asterisk;
        const x = try w.eval(of_);
        const ty = payloadOf((try w.typed(of_)).ty);
        const name = w.tree.tokenSlice(token + @intFromBool(pointer));
        if (!pointer) return w.declare(name, ty, try w.valueOf(x));
        return w.declare(name, if (ty) |known| try w.pointerTo(known) else null, try w.addressOf(x));
    }

    fn elementOf(ty: ?Type) ?Type {
        return switch (ty orelse return null) {
            .slice => |s| s.elem.*,
            .array => |a| a.elem.*,
            .pointer => |p| if (p.child.* == .array) p.child.array.elem.* else null,
            else => null,
        };
    }

    /// An element of `x`, which has the type `ty`.
    fn element(w: *Walk, x: Found, ty: ?Type) Allocator.Error!Found {
        const known = ty orelse return w.either(try w.behind(try w.valueOf(x), x.local), x);
        return switch (known) {
            .array => w.field(x, "[]"),
            .pointer => |p| if (p.child.* == .array) w.field(try w.behind(try w.valueOf(x), x.local), "[]") else w.behind(try w.valueOf(x), x.local),
            .slice => w.behind(try w.valueOf(x), x.local),
            else => w.either(try w.behind(try w.valueOf(x), x.local), x),
        };
    }

    fn eval(w: *Walk, node: Node.Index) Allocator.Error!Found {
        var x = try w.evaluated(node);
        if (x.at.len > 0 or x.value.len > 0) x.holds = (try w.typed(node)).holds;
        return x;
    }

    fn evaluated(w: *Walk, node: Node.Index) Allocator.Error!Found {
        const tree = w.tree;
        switch (tree.nodeTag(node)) {
            .identifier => {
                const i = w.t.localIndex(tree.tokenSlice(tree.nodeMainToken(node))) orelse return .{};
                return .{ .value = w.entry.leads.items[i - w.t.base], .local = i - w.t.base };
            },
            .grouped_expression, .unwrap_optional => return w.eval(tree.nodeData(node).node_and_token[0]),
            .@"try", .@"comptime", .@"nosuspend" => return w.eval(tree.nodeData(node).node),
            .@"catch", .@"orelse", .add, .sub, .add_wrap, .sub_wrap => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                return w.either(try w.eval(lhs), .{ .value = try w.valueOf(try w.eval(rhs)) });
            },
            .deref => {
                const x = try w.eval(tree.nodeData(node).node);
                return w.behind(try w.valueOf(x), x.local);
            },
            .address_of => return .{ .value = try w.addressOf(try w.eval(tree.nodeData(node).node)) },
            .field_access => {
                const lhs, const token = tree.nodeData(node).node_and_token;
                const name = tree.tokenSlice(token);
                const x = try w.eval(lhs);
                const ty = (try w.typed(lhs)).ty;
                if (std.mem.eql(u8, name, "ptr")) return x;
                return w.member(x, ty, name);
            },
            .array_access => {
                const lhs = tree.nodeData(node).node_and_node[0];
                return w.element(try w.eval(lhs), (try w.typed(lhs)).ty);
            },
            .slice, .slice_open, .slice_sentinel => {
                const lhs = tree.fullSlice(node).?.ast.sliced;
                const x = try w.eval(lhs);
                const ty = (try w.typed(lhs)).ty orelse return .{ .value = try w.unite(try w.valueOf(x), try w.addressOf(x)) };
                return .{ .value = if (ty == .array) try w.addressOf(x) else try w.valueOf(x) };
            },
            .call, .call_comma, .call_one, .call_one_comma => return .{ .value = try w.call(node, false) },
            .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                var buffer: [2]Node.Index = undefined;
                const params = tree.builtinCallParams(&buffer, node).?;
                if (params.len == 0) return .{};
                if (std.mem.eql(u8, name, "@field") or std.mem.eql(u8, name, "@fieldParentPtr")) {
                    const x = try w.eval(params[if (std.mem.eql(u8, name, "@field")) 0 else params.len - 1]);
                    const inside = try w.beyond(try w.addressOf(x));
                    // Which field of a local it is, zct does not know.
                    return if (x.local == null) .{ .value = inside } else .{ .value = try w.unite(inside, try w.valueOf(x)), .local = x.local };
                }
                for ([_][]const u8{ "@as", "@ptrCast", "@alignCast", "@constCast", "@volatileCast", "@bitCast", "@addrSpaceCast" }) |cast| {
                    if (std.mem.eql(u8, name, cast)) return w.eval(params[params.len - 1]);
                }
                return .{};
            },
            .@"if", .if_simple => {
                const full = tree.fullIf(node).?;
                var x = try w.valueOf(try w.eval(full.ast.then_expr));
                if (full.ast.else_expr.unwrap()) |other| x = try w.unite(x, try w.valueOf(try w.eval(other)));
                return .{ .value = x };
            },
            .@"switch", .switch_comma => {
                var x: Refs = &.{};
                for (tree.fullSwitch(node).?.ast.cases) |case| x = try w.unite(x, try w.valueOf(try w.eval(tree.fullSwitchCase(case).?.ast.target_expr)));
                return .{ .value = x };
            },
            .block, .block_semicolon, .block_two, .block_two_semicolon => {
                const last = tree.lastToken(node);
                var x: Refs = &.{};
                for (w.entry.first..w.entry.last) |i| {
                    const inner: Node.Index = @fromBackingInt(@intCast(i));
                    if (tree.nodeTag(inner) != .@"break") continue;
                    const main = tree.nodeMainToken(inner);
                    if (main < tree.nodeMainToken(node) or main > last) continue;
                    x = try w.unite(x, try w.valueOf(try w.eval(tree.nodeData(inner).opt_token_and_opt_node[1].unwrap() orelse continue)));
                }
                return .{ .value = x };
            },
            else => {},
        }
        var buffer: [2]Node.Index = undefined;
        var x: Refs = &.{};
        if (tree.fullStructInit(&buffer, node)) |full| {
            for (full.ast.fields) |p| x = try w.unite(x, try w.asPart(try w.valueOf(try w.eval(p)), tree.tokenSlice(tree.firstToken(p) - 2), false));
        } else if (tree.fullArrayInit(&buffer, node)) |full| {
            for (full.ast.elements) |p| x = try w.unite(x, try w.asContent(try w.valueOf(try w.eval(p))));
        }
        return .{ .value = x };
    }

    /// The field `name` of `x`, or of what `x` points at, by its type.
    fn member(w: *Walk, x: Found, ty: ?Type, name: []const u8) Allocator.Error!Found {
        const known = ty orelse return w.either(try w.field(x, name), try w.field(try w.behind(try w.valueOf(x), x.local), name));
        const inner = if (known == .pointer) known.pointer.child.* else known;
        const at = if (known == .pointer) try w.behind(try w.valueOf(x), x.local) else x;
        // The items of a list are the one part of it that it frees.
        if (isContainer(w.t, inner) and !(std.mem.eql(u8, name, "items") and isList(inner))) {
            const out = try w.t.c.arena.dupe(Ref, at.at);
            for (out) |*r| r.kind = .beyond;
            const value = try w.t.c.arena.dupe(Ref, try w.held(at));
            for (value) |*r| if (r.kind == .value) {
                r.kind = .beyond;
            };
            return .{ .at = try w.set(out), .value = try w.set(value), .local = at.local };
        }
        return w.field(at, name);
    }

    /// Whether the value `node` may become all of the local number `local`,
    /// by their types.
    fn mayBe(w: *Walk, local: usize, node: Node.Index) Allocator.Error!bool {
        const ty = w.entry.locals.items[local] orelse return true;
        // Its address is that of what it points at, which it made.
        if (ty == .pointer) return false;
        const other = payloadOf((try w.typed(node)).ty) orelse return true;
        return ty != .structure or other == .structure or other == .unknown;
    }

    /// What the call `node` calls.
    fn calleeOf(w: *Walk, node: Node.Index, full: Ast.full.Call) Allocator.Error!Callee {
        if (w.entry.calls.get(node)) |known| return known;
        const t = w.t;
        const receiver = try t.receiverOf(full.ast.fn_expr);
        const callee: Callee = if (receiver != null and translate.isAllocator(if (receiver.?.ty == .pointer) receiver.?.ty.pointer.child.* else receiver.?.ty))
            .{ .allocator = true }
        else callee: {
            const node_of: ?Node.Index = if (receiver) |r| r.node else null;
            const target = if (w.tree.nodeTag(full.ast.fn_expr) == .enum_literal)
                try w.dotTarget(node, w.tree.tokenSlice(w.tree.nodeMainToken(full.ast.fn_expr))) orelse return .{}
            else
                try t.targetOf(full.ast.fn_expr, receiver) orelse break :callee .{ .receiver = node_of };
            if (target != .function) break :callee .{ .receiver = node_of };
            const signature = try t.signatureOf(target.function, receiver, full.ast.params) orelse break :callee .{ .receiver = node_of };
            break :callee .{ .receiver = node_of, .function = target.function, .params = signature.params };
        };
        try w.entry.calls.put(t.c.arena, node, callee);
        return callee;
    }

    /// The function that `.name` is in the call `node`, by the type that the
    /// code around expects.
    fn dotTarget(w: *Walk, node: Node.Index, name: []const u8) Allocator.Error!?translate.Target {
        const t = w.t;
        const c = switch (w.entry.expected.get(node) orelse return null) {
            .structure, .enumeration, .tagged_union => |c| c,
            .pointer => |p| if (p.child.* == .structure) p.child.structure else return null,
            .unknown => |u| try t.unreadContainer(u) orelse return null,
            else => return null,
        };
        const found = try t.followed(try t.memberOf(c, name) orelse return null) orelse return null;
        if (found != .declared) return null;
        const d = found.declared;
        return .{ .function = .{ .unit = d.unit, .decl = d.decl, .args = d.args } };
    }

    /// The part `path` of the argument `value` of a call.
    fn resolved(w: *Walk, value: Refs, path: Path) Allocator.Error!Found {
        var x: Found = .{ .value = value };
        for (path) |name| x = if (std.mem.eql(u8, name, "*")) try w.behind(try w.valueOf(x), x.local) else try w.field(x, name);
        return x;
    }

    /// What the result of the call `node` leads to. Notes what the call does
    /// if `counts`.
    fn call(w: *Walk, node: Node.Index, counts: bool) Allocator.Error!Refs {
        const tree = w.tree;
        const arena = w.t.c.arena;
        var buffer: [1]Node.Index = undefined;
        const full = tree.fullCall(&buffer, node).?;
        const fn_expr = full.ast.fn_expr;
        const method = tree.tokenSlice(tree.lastToken(fn_expr));
        const callee = try w.calleeOf(node, full);
        if (callee.allocator) {
            if (counts) for ([_][]const u8{ "free", "destroy", "realloc", "reallocAdvanced", "remap", "resize", "rawFree", "rawRemap", "rawResize" }) |ends| {
                if (!std.mem.eql(u8, method, ends) or full.ast.params.len == 0) continue;
                try w.harm((try w.behind(try w.valueOf(try w.eval(full.ast.params[0])), null)).at, .{ .harm = .ended });
            };
            return &.{};
        }
        // The code around it says more once the walk was there.
        if (callee.function == null and tree.nodeTag(fn_expr) == .enum_literal and w.entry.rounds == 1) {
            w.changed = true;
            return &.{};
        }
        // The receiver of a call that zct cannot name counts as an argument.
        const lhs: ?Node.Index = if (tree.nodeTag(fn_expr) == .field_access) tree.nodeData(fn_expr).node_and_token[0] else null;
        const first = callee.receiver orelse if (callee.function == null) lhs else null;
        const nodes = if (first) |n| try std.mem.concat(arena, Node.Index, &.{ &.{n}, full.ast.params }) else full.ast.params;
        const args = try arena.alloc(Refs, nodes.len);
        var every: Refs = &.{};
        for (nodes, args, 0..) |n, *arg, i| {
            if (i < callee.params.len) try w.expect(n, callee.params[i]);
            const x = try w.eval(n);
            arg.* = try w.valueOf(x);
            if (i == 0 and first != null) {
                const ty = (try w.typed(n)).ty;
                const by_pointer = callee.function == null or callee.params[0] == null or callee.params[0].? == .pointer or callee.params[0].? == .unknown;
                const is_pointer = if (ty) |known| known == .pointer else x.at.len == 0 and x.local == null;
                if (by_pointer and !is_pointer) arg.* = try w.addressOf(x);
                if (!by_pointer and is_pointer) arg.* = try w.valueOf(try w.behind(arg.*, null));
            }
            every = try w.unite(every, arg.*);
        }
        if (every.len == 0) return &.{};
        const does = if (callee.function) |f| try w.search.does(f, callee.params) else null;
        // What implements a reader, a writer or `Io` may fill or drain the
        // buffers it gets, and frees nothing of its callers'. It keeps
        // something only where the types ask for it, as a list of the names
        // in a directory does. A hash map asks its context, and a sort its order, about values, and
        // a log or a panic prints them.
        const interface = w.file.len > 0 and (std.mem.find(u8, translate.nodeText(tree, fn_expr), "vtable.") != null or std.mem.eql(u8, method, "fillFn"));
        const asks = for ([_][]const u8{ "hash", "eql", "lessThan", "lessThanFn", "compareFn", "order", "logFn", "panic" }) |known| {
            if (std.mem.eql(u8, method, known)) break true;
        } else false;
        // What it gets it may keep in what another argument leads to.
        if (counts and !asks) for (args, 0..) |arg, i| {
            if (i < callee.params.len) if (callee.params[i]) |ty| if (ty == .pointer and !ty.pointer.mutable) continue;
            for (nodes, args, 0..) |n, other, j| {
                if (i == j or other.len == 0) continue;
                const maybe = if (does) |d| switch (d.keptBy(i).has(j)) {
                    .no => continue,
                    .maybe => true,
                    .sure => false,
                } else if (interface) fills: {
                    const to = elementOf((try w.typed(nodes[i])).ty) orelse continue;
                    if (!try mayPoint(w.t, to, (try w.typed(n)).ty orelse continue)) continue;
                    break :fills false;
                } else true;
                const value = if (maybe) try w.asMaybe(other) else other;
                for (arg) |r| if (r.kind == .local) {
                    try w.gains(r.place, try w.asPart(value, "", true));
                    if (try w.mayBe(r.place, n)) try w.gains(r.place, value);
                };
                try w.keep((try w.behind(arg, null)).at, value, maybe);
            }
        };
        if (does) |d| {
            if (counts) for (d.changes) |c| {
                const x = try w.resolved(args[c.place.param], c.place.path);
                if (!c.beyond) {
                    try w.harm(x.at, .{ .harm = c.harm, .payload = c.payload });
                    continue;
                }
                for (x.at) |r| try w.harm(&.{r}, .{ .harm = c.harm, .beyond = true });
                const held_ = try w.held(x);
                const ty = if (held_.len > 0) try w.typeAt(callee.params[c.place.param], c.place.path) else null;
                try w.harmBeyond(if (ty != null and isContainer(w.t, ty.?)) try w.containers(held_) else held_, c.harm);
            };
            var out: Refs = &.{};
            for (d.gives) |g| {
                const x = try w.resolved(args[g.place.param], g.place.path);
                const value = switch (g.kind) {
                    .address => try w.addressOf(x),
                    .value => try w.valueOf(x),
                    .beyond => try w.beyond(try w.valueOf(x)),
                };
                const placed = if (g.in.len == 0 and !g.below) value else try w.asPart(value, g.in, g.below);
                out = try w.unite(out, if (g.maybe) try w.asMaybe(placed) else placed);
            }
            return out;
        }
        const out = try w.asMaybe(try w.unite(every, try w.beyond(every)));
        if (!counts) return out;
        if (asks) return &.{};
        for (nodes, args) |n, arg| {
            const ty = (try w.typed(n)).ty;
            if (ty) |known| if (try w.readOnly(known)) continue;
            if (!interface) {
                try w.lend(arg, ty);
                continue;
            }
            const x = try w.behind(arg, null);
            if (ty != null and ty.? == .slice) try w.harm(x.at, .{ .harm = .shuffled });
            try w.harm(x.at, .{ .harm = .shuffled, .beyond = true });
        }
        return out;
    }
};
