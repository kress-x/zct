//! Makes the `Flow` of a checked function, which the ownership passes
//! analyze (`ownership.zig`; design D8), from its syntax tree and what its
//! translation found: the type of each expression and the callee of each
//! call. Provisional name.
//!
//! A flow keeps only values that may hold a pointer. Code that the
//! translation did not reach has no types and so no events.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const effects = @import("effects.zig");
const ownership = @import("ownership.zig");
const timing = @import("timing.zig");
const totality = @import("totality.zig");
const translate = @import("translate.zig");
const Cell = ownership.Cell;
const Place = ownership.Place;
const Type = translate.Type;
const Translation = translate.Translation;

/// The flow of the function that `t` translated, allocated from `arena`.
pub fn build(arena: Allocator, t: *Translation) Allocator.Error!ownership.Flow {
    const outer = timing.enter(.flow);
    defer timing.leave(outer);
    const tree = t.file.tree;
    var b: Builder = .{ .arena = arena, .t = t, .tree = tree };
    _ = try b.newBlock();
    var params: std.ArrayList(?Cell) = .empty;
    var allocators: u32 = 0;
    var arenas: u32 = 0;
    var general: u32 = 0;
    for (t.params) |param| {
        const cell: ?Cell = if (try b.holds(param.value.ty)) try b.newCell(.{ .name = param.name, .param = @intCast(params.items.len), .slice = param.value.ty == .slice }) else null;
        try params.append(arena, cell);
        const i = params.items.len - 1;
        const allocates = i < 32 and translate.isAllocator(param.value.ty);
        if (allocates) {
            allocators |= @as(u32, 1) << @intCast(i);
            switch (originNamed(param.name)) {
                .arena => arenas |= @as(u32, 1) << @intCast(i),
                .other => general |= @as(u32, 1) << @intCast(i),
                else => {},
            }
        }
        try b.names.append(arena, .{ .name = param.name, .cell = cell, .ty = param.value.ty, .allocator = if (allocates) .{ .param = @intCast(i) } else .none });
    }
    const proto, const body = tree.nodeData(t.node).node_and_node;
    var types: u32 = 0;
    var one: [1]Node.Index = undefined;
    var every = tree.fullFnProto(&one, proto).?.iterate(&t.file.tree);
    var position: u32 = 0;
    while (every.next()) |param| : (position += 1) {
        if (position < 32 and translate.typeParameter(tree, param)) types |= @as(u32, 1) << @intCast(position);
    }
    try b.open(.{});
    try b.block(body);
    try b.close(tree.lastToken(body));
    try b.emit(tree.lastToken(body), .{ .leave = .{ .value = null } });
    var names: std.ArrayList([]const u8) = .empty;
    for (t.params) |param| try names.append(arena, param.name);
    var borrows: std.ArrayList(ownership.Borrows) = .empty;
    for (t.contract.borrows) |line| {
        const at = line.expr.offset(line.expr.tree.firstToken(line.expr.node));
        if (translate.borrowed(line, names.items)) |param|
            try borrows.append(arena, .{ .param = param, .at = at })
        else
            try t.file.fail(at, "'borrows' takes the name after 'ensures' and a parameter, as in '//@ ensures |r| borrows(r, p)'", .{});
    }
    var ret = t.return_type;
    while (ret == .optional or ret == .error_union) ret = payload(ret);
    return .{
        .borrows = borrows.items,
        .points = ret == .pointer or ret == .slice,
        .key = .{ .unit = t.file.index, .node = @backingInt(t.node) },
        .name = tree.tokenSlice(t.fn_token + 1),
        .at = tree.tokenStart(t.fn_token + 1),
        .params = params.items,
        .cells = b.cells,
        .blocks = b.blocks.items,
        .allocators = allocators,
        .arenas = arenas,
        .general = general,
        .types = types,
        .unread = b.unread.items,
        .stored = b.stored.items,
    };
}

/// Where the allocator that the source `text` names comes from, as the
/// name says.
fn originNamed(text: []const u8) ownership.Origin {
    // What an arena gets its memory from is no arena's.
    if (std.mem.endsWith(u8, text, "child_allocator")) return .none;
    if (std.ascii.findIgnoreCase(text, "arena") != null) return .arena;
    if (std.mem.endsWith(u8, text, "testing.allocator")) return .tested;
    for ([_][]const u8{ "gpa", "smp_allocator", "page_allocator", "c_allocator" }) |general| {
        if (std.ascii.findIgnoreCase(text, general) != null) return .other;
    }
    return .none;
}

/// What an optional or an error union of type `ty` wraps.
fn payload(ty: Type) Type {
    return switch (ty) {
        .optional => |o| o.child.*,
        .error_union => |e| e.payload.*,
        else => ty,
    };
}

/// Whether a method called `name` gives an iterator, as its name says.
fn iterator(name: []const u8) bool {
    for ([_][]const u8{ "iterator", "keyIterator", "valueIterator" }) |known| if (std.mem.eql(u8, name, known)) return true;
    return false;
}

/// What a value of type `ty` is, or points at.
fn pointee(ty: Type) Type {
    return if (ty == .pointer) ty.pointer.child.* else ty;
}

/// Whether a method called `name` ends its receiver, as its name says.
fn endsReceiver(name: []const u8) bool {
    for ([_][]const u8{ "deinit", "destroy", "close", "release" }) |ends| {
        if (std.mem.eql(u8, name, ends)) return true;
    }
    return false;
}

/// How long the text of an expression in a message may be.
const max_text = 60;

/// The type of what a `catch` or an `else` captures.
const caught: Type = .{ .error_set = .{ .name = "error" } };

/// The value of an expression: the cell that holds it, if it may hold a
/// pointer.
const Value = struct {
    cell: ?Cell = null,
    ty: Type,
    /// The variable, or the part of one, that it was read from.
    origin: ?Cell = null,
};

/// The place that an expression names, `above` fields below a union or
/// optional whose payload it is in, if it is in one that no pointer leads out
/// of.
///
/// `vague` if it is a field of something of an unknown type, which may be a
/// pointer. Provisional name.
/// What an expression names. `length` says that it is the `len` of the slice
/// that is the place.
const Located = struct { place: ?Place, ty: Type, above: ?usize = null, vague: bool = false, length: bool = false };

const Named = struct {
    name: []const u8,
    cell: ?Cell,
    ty: Type,
    /// Where it comes from, if it is an allocator that nothing changes.
    allocator: ownership.Origin = .none,
    /// Whether it is a local `var`.
    changes: bool = false,
};

const Scope = struct {
    cells: std.ArrayList(Cell) = .empty,
    /// The `defer` and `errdefer` statements so far.
    deferred: std.ArrayList(Node.Index) = .empty,
    label: ?[]const u8 = null,
    loop: bool = false,
    /// Where `break` and `continue` go, and the cell for its value.
    after: ?u32 = null,
    again: ?u32 = null,
    result: ?Cell = null,
    /// The cell that a `continue` of a labeled `switch` gives a value.
    tested: ?Cell = null,
    /// The prongs of that `switch`, and where each starts.
    prongs: []const Node.Index = &.{},
    starts: []const u32 = &.{},
};

const Builder = struct {
    arena: Allocator,
    t: *Translation,
    tree: Ast,
    cells: std.ArrayList(ownership.CellInfo) = .empty,
    blocks: std.ArrayList(ownership.Block) = .empty,
    /// The block that events go to, or null after a jump.
    here: ?u32 = 0,
    scopes: std.ArrayList(Scope) = .empty,
    /// The temporaries whose address code took.
    addressed: std.AutoHashMapUnmanaged(Cell, void) = .empty,
    names: std.ArrayList(Named) = .empty,
    unread: std.ArrayList(ownership.Unread) = .empty,
    stored: std.ArrayList(ownership.Stored) = .empty,
    /// The slice of a variable that the variable now gets.
    advances: ?Node.Index = null,
    /// Whether the code is that of an `errdefer`.
    failing: bool = false,

    fn newBlock(b: *Builder) Allocator.Error!u32 {
        try b.blocks.append(b.arena, .{});
        return @intCast(b.blocks.items.len - 1);
    }

    fn newCell(b: *Builder, info: ownership.CellInfo) Allocator.Error!Cell {
        try b.cells.append(b.arena, info);
        return @intCast(b.cells.items.len - 1);
    }

    /// A cell for a value that no name holds, until its statement ends, or
    /// the block around it if code takes its address.
    fn temporary(b: *Builder, name: []const u8) Allocator.Error!Cell {
        const cell = try b.newCell(.{ .name = name, .temporary = true });
        try b.scopes.items[b.scopes.items.len - 1].cells.append(b.arena, cell);
        return cell;
    }

    fn child(b: *Builder, parent: Cell, part: []const u8, ty: Type, deinit: ?ownership.Key) Allocator.Error!Cell {
        for (b.cells.items, 0..) |info, i| {
            if (info.parent == parent and std.mem.eql(u8, info.part, part)) return @intCast(i);
        }
        const name = b.cells.items[parent].name;
        return b.newCell(.{
            .name = if (std.mem.eql(u8, part, "*")) name else try std.fmt.allocPrint(b.arena, "{s}.{s}", .{ name, part }),
            .parent = parent,
            .part = part,
            .slice = ty == .slice,
            .deinit = deinit,
            .arena = isArena(ty),
            .library = if (try b.deinitOf(ty)) |d| d.library else false,
        });
    }

    fn emit(b: *Builder, token: Ast.TokenIndex, op: ownership.Op) Allocator.Error!void {
        const block_ = b.here orelse return;
        try b.blocks.items[block_].events.append(b.arena, .{ .at = b.tree.tokenStart(token), .op = op, .failing = b.failing });
    }

    /// `emit`, to the block `block_`.
    fn emitIn(b: *Builder, block_: u32, token: Ast.TokenIndex, op: ownership.Op) Allocator.Error!void {
        try b.blocks.items[block_].events.append(b.arena, .{ .at = b.tree.tokenStart(token), .op = op });
    }

    fn jump(b: *Builder, to: u32) Allocator.Error!void {
        if (b.here) |from| try b.blocks.items[from].next.append(b.arena, to);
        b.here = null;
    }

    /// Starts a new block that follows this one, and returns it.
    fn fork(b: *Builder) Allocator.Error!u32 {
        const to = try b.newBlock();
        if (b.here) |from| try b.blocks.items[from].next.append(b.arena, to);
        return to;
    }

    // Scopes.

    fn open(b: *Builder, scope: Scope) Allocator.Error!void {
        try b.scopes.append(b.arena, scope);
    }

    /// Ends the innermost scope, where control reaches `token`.
    fn close(b: *Builder, token: Ast.TokenIndex) Allocator.Error!void {
        try b.unwind(b.scopes.items.len - 1, .scope, token);
        _ = b.scopes.pop();
    }

    /// The values without a name in the innermost scope whose address code
    /// took live as long as the scope around it.
    fn outlive(b: *Builder) Allocator.Error!void {
        const last = b.scopes.items.len - 1;
        const cells = &b.scopes.items[last].cells;
        var n: usize = 0;
        for (cells.items) |c| {
            if (b.addressed.contains(c)) {
                try b.scopes.items[last - 1].cells.append(b.arena, c);
                continue;
            }
            cells.items[n] = c;
            n += 1;
        }
        cells.shrinkRetainingCapacity(n);
    }

    /// Runs what is deferred and ends the variables of the scopes from the
    /// innermost out to `depth`, which stay open for the code after a jump.
    fn unwind(b: *Builder, depth: usize, exit: ownership.Exit, token: Ast.TokenIndex) Allocator.Error!void {
        if (b.here == null) return;
        const saved = try b.arena.dupe(Scope, b.scopes.items);
        const names = b.names.items.len;
        while (b.scopes.items.len > depth) {
            const last = b.scopes.items.len - 1;
            const deferred = b.scopes.items[last].deferred.items;
            for (0..deferred.len) |n| {
                const node = deferred[deferred.len - 1 - n];
                const always = b.tree.nodeTag(node) == .@"defer";
                if (!always and exit != .failure) continue;
                const failing = b.failing;
                defer b.failing = failing;
                b.failing = failing or !always;
                try b.statement(b.tree.nodeData(node).node);
            }
            var i = b.scopes.items[last].cells.items.len;
            while (i > 0) {
                i -= 1;
                try b.emit(token, .{ .end = .{ .cell = b.scopes.items[last].cells.items[i], .exit = exit } });
            }
            _ = b.scopes.pop();
        }
        b.scopes.clearRetainingCapacity();
        try b.scopes.appendSlice(b.arena, saved);
        b.names.shrinkRetainingCapacity(names);
    }

    /// Leaves the function with an error, from `token`.
    fn fail(b: *Builder, token: Ast.TokenIndex) Allocator.Error!void {
        try b.unwind(0, .failure, token);
        try b.emit(token, .{ .leave = .{ .value = null, .failure = true } });
        b.here = null;
    }

    fn named(b: *Builder, name: []const u8) ?Named {
        var i = b.names.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, b.names.items[i].name, name)) return b.names.items[i];
        }
        return null;
    }

    /// Declares the variable `name` in the innermost scope.
    fn declare(b: *Builder, name: []const u8, ty: Type) Allocator.Error!?Cell {
        const cell = try b.newCell(.{ .name = name });
        try b.scopes.items[b.scopes.items.len - 1].cells.append(b.arena, cell);
        try b.names.append(b.arena, .{ .name = name, .cell = cell, .ty = ty });
        return cell;
    }

    // Types.

    /// Whether a value of type `ty` may hold a pointer or need a `deinit`.
    fn holds(b: *Builder, ty: Type) Allocator.Error!bool {
        return switch (ty) {
            .int, .comptime_int, .bool, .float, .void, .enumeration, .error_set => false,
            .slice, .pointer => true,
            .array => |a| b.holds(a.elem.*),
            .optional => |o| b.holds(o.child.*),
            .error_union => |e| b.holds(e.payload.*),
            .unknown => |u| !translate.never(ty) and !effects.isFlat(b.t, u),
            .structure, .tagged_union => |c| {
                if (c.table()) return true;
                if (try b.deinitOf(ty) != null) return true;
                if (try effects.holds(b.t, ty, 0) == .nothing) return false;
                for (try b.t.membersOf(ty)) |m| if (try b.holds(m.ty.*)) return true;
                return false;
            },
        };
    }

    /// Whether a `ty` points at memory that holds no pointer, such as text,
    /// so that nothing leads on from there. Provisional name.
    fn isLeaf(b: *Builder, ty: Type) Allocator.Error!bool {
        return switch (ty) {
            .slice => |s| !try b.holds(s.elem.*),
            .pointer => |p| !try b.holds(p.child.*),
            .optional => |o| b.isLeaf(o.child.*),
            .error_union => |e| b.isLeaf(e.payload.*),
            else => false,
        };
    }

    /// What declares the `deinit` of the type `ty`, or of what it wraps.
    const Deinit = struct { key: ?ownership.Key, library: bool };

    fn deinitOf(b: *Builder, ty: Type) Allocator.Error!?Deinit {
        const c = switch (ty) {
            .structure, .tagged_union => |c| c,
            .optional => |o| return b.deinitOf(o.child.*),
            .error_union => |e| return b.deinitOf(e.payload.*),
            .unknown => |u| try b.t.unreadContainer(u) orelse return null,
            else => return null,
        };
        const at = try b.t.followed(try b.t.memberOf(c, "deinit") orelse return null) orelse return null;
        const f = switch (at) {
            .std => return .{ .key = null, .library = true },
            .declared => |d| d,
        };
        const library = f.unit == translate.Table.std_unit or b.t.file.libraryFile(f.unit) != null;
        return .{ .key = if (library) null else .{ .unit = f.unit, .node = @backingInt(f.decl) }, .library = library };
    }

    /// Whether all that the `deinit` that `of` says does is to call the
    /// method `method`, which then ends the value too.
    fn isDeinit(b: *Builder, of: Deinit, method: []const u8) Allocator.Error!bool {
        const key = of.key orelse return false;
        // The `deinit` itself does with the fields what the method does.
        if (key.unit == b.t.file.index and key.node == @backingInt(b.t.node)) return false;
        const tree = b.t.file.unitAt(key.unit).tree;
        const node: Node.Index = @fromBackingInt(key.node);
        if (tree.nodeTag(node) != .fn_decl) return false;
        var buffer: [2]Node.Index = undefined;
        const statements = tree.blockStatements(&buffer, tree.nodeData(node).node_and_node[1]) orelse return false;
        if (statements.len != 1) return false;
        var one: [1]Node.Index = undefined;
        const full = tree.fullCall(&one, statements[0]) orelse return false;
        if (tree.nodeTag(full.ast.fn_expr) != .field_access) return false;
        const receiver, const name = tree.nodeData(full.ast.fn_expr).node_and_token;
        if (tree.nodeTag(receiver) != .identifier or !std.mem.eql(u8, tree.tokenSlice(name), method)) return false;
        var proto: [1]Node.Index = undefined;
        var params = tree.fullFnProto(&proto, node).?.iterate(&tree);
        const self = params.next() orelse return false;
        return std.mem.eql(u8, tree.tokenSlice(self.name_token orelse return false), tree.tokenSlice(tree.nodeMainToken(receiver)));
    }

    /// Whether a value of type `ty` holds the allocator that it uses.
    fn keepsAllocator(b: *Builder, ty: Type, depth: usize) Allocator.Error!bool {
        if (translate.isAllocator(ty)) return true;
        if (ty == .unknown) return std.mem.find(u8, ty.name(), "Managed(") != null;
        if (ty != .structure or depth > 4) return false;
        for (try b.t.membersOf(ty)) |m| if (try b.keepsAllocator(m.ty.*, depth + 1)) return true;
        return false;
    }

    fn typeOf(b: *Builder, node: Node.Index) Type {
        return b.t.types.get(node) orelse .void;
    }

    fn text(b: *Builder, node: Node.Index) Allocator.Error![]const u8 {
        const all = try translate.collapsed(b.arena, translate.nodeText(b.tree, node));
        if (all.len <= max_text) return all;
        var end: usize = max_text - 3;
        while (all[end] & 0xc0 == 0x80) end -= 1;
        return std.fmt.allocPrint(b.arena, "{s}...", .{all[0..end]});
    }

    // Places.

    /// The place that `node` names, evaluating what leads to it. It has no
    /// place if it is no part of what a cell holds.
    fn located(b: *Builder, node: Node.Index) Allocator.Error!Located {
        const tree = b.tree;
        switch (tree.nodeTag(node)) {
            .identifier => if (b.named(tree.tokenSlice(tree.nodeMainToken(node)))) |x| {
                return .{ .place = if (x.cell) |c| .{ .cell = c } else null, .ty = x.ty };
            } else return .{ .place = null, .ty = b.typeOf(node) },
            .grouped_expression => return b.located(tree.nodeData(node).node_and_token[0]),
            .unwrap_optional => {
                const x = try b.located(tree.nodeData(node).node_and_token[0]);
                if (x.place) |p| if (!p.deref and p.path.len == 0) try b.emit(tree.nodeMainToken(node), .{ .present = p.cell });
                return .{ .place = x.place, .ty = payload(x.ty), .above = 0 };
            },
            .deref => {
                const x = try b.located(tree.nodeData(node).node);
                const ty = if (x.ty == .pointer) x.ty.pointer.child.* else b.typeOf(node);
                return .{ .place = try b.behind(x.place orelse return .{ .place = null, .ty = ty }, ty), .ty = ty };
            },
            .field_access => {
                const lhs, const token = tree.nodeData(node).node_and_token;
                var x = try b.located(lhs);
                const name = tree.tokenSlice(token);
                var ty = b.typeOf(node);
                if (x.place == null) return .{ .place = null, .ty = ty };
                if (x.ty == .pointer) {
                    const inner = x.ty.pointer.child.*;
                    // `p.len` of a pointer to an array is no read.
                    x = .{ .place = try b.behind(x.place.?, inner), .ty = inner };
                }
                const p = x.place.?;
                const vague = !p.deref and (x.vague or x.ty == .unknown);
                const above: ?usize = if (x.ty == .tagged_union) 1 else if (x.above) |n| n + 1 else null;
                if (x.ty == .slice) return .{ .place = p, .ty = ty, .length = ty == .int };
                // The translation records no type for the left side of `=`.
                if (b.t.types.get(node) == null and x.ty == .structure and !x.ty.structure.table()) {
                    for (try b.t.membersOf(x.ty)) |m| if (std.mem.eql(u8, m.name, name)) {
                        ty = m.ty.*;
                    };
                }
                if (!p.deref and p.path.len == 0 and try b.holds(ty)) {
                    const owner = try b.deinitOf(x.ty);
                    return .{ .place = .{ .cell = try b.child(p.cell, name, ty, if (owner) |o| o.key else null) }, .ty = ty, .above = above, .vague = vague };
                }
                return .{ .place = .{ .cell = p.cell, .deref = p.deref, .far = p.far, .path = try std.mem.concat(b.arena, []const u8, &.{ p.path, &.{name} }) }, .ty = ty, .above = above, .vague = vague };
            },
            .array_access => {
                const lhs, const index = tree.nodeData(node).node_and_node;
                const x = try b.located(lhs);
                _ = try b.value(index);
                const ty = b.t.types.get(node) orelse switch (x.ty) {
                    .slice => |s| s.elem.*,
                    .array => |a| a.elem.*,
                    else => .void,
                };
                const p = x.place orelse return .{ .place = null, .ty = ty };
                if (x.ty == .array) return .{ .place = .{ .cell = p.cell, .deref = p.deref, .far = p.far, .path = try std.mem.concat(b.arena, []const u8, &.{ p.path, &.{"[]"} }) }, .ty = ty, .above = if (x.above) |n| n + 1 else null };
                return .{ .place = if (p.deref or p.path.len > 0) deeper(p) else .{ .cell = p.cell, .deref = true }, .ty = ty };
            },
            .@"orelse", .@"catch" => if (leaves(tree, tree.nodeData(node).node_and_node[1])) {
                // The payload stays where it is.
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const x = try b.located(lhs);
                const cell = b.exact(x.place);
                const ok = try b.newBlock();
                const bad = try b.newBlock();
                try b.found(tree.firstToken(node), cell, ok, bad);
                b.here = bad;
                const names = b.names.items.len;
                const main = tree.nodeMainToken(node);
                if (tree.nodeTag(node) == .@"catch" and tree.tokenTag(main + 1) == .pipe) {
                    try b.names.append(b.arena, .{ .name = tree.tokenSlice(main + 2), .cell = null, .ty = caught });
                }
                _ = try b.value(rhs);
                b.names.shrinkRetainingCapacity(names);
                b.here = ok;
                return .{ .place = x.place, .ty = payload(x.ty), .above = 0 };
            },
            else => {},
        }
        const v = try b.value(node);
        return .{ .place = if (v.cell) |c| .{ .cell = c } else null, .ty = v.ty };
    }

    /// Whether control leaves the expression that `node` is a part of there.
    fn leaves(tree: Ast, node: Node.Index) bool {
        return switch (tree.nodeTag(node)) {
            .@"return", .@"break", .@"continue", .unreachable_literal => true,
            .builtin_call_two, .builtin_call_two_comma => std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@panic"),
            else => false,
        };
    }

    /// The cell that `place` is, and not only something in it.
    fn exact(b: *Builder, place: ?Place) ?Cell {
        _ = b;
        const p = place orelse return null;
        return if (p.deref or p.path.len > 0) null else p.cell;
    }

    /// What the pointer at `p` points at, of type `ty`.
    fn behind(b: *Builder, p: Place, ty: Type) Allocator.Error!Place {
        if (p.deref or p.path.len > 0) return deeper(p);
        if (try b.holds(ty)) return .{ .cell = try b.child(p.cell, "*", ty, null) };
        return .{ .cell = p.cell, .deref = true };
    }

    /// What a pointer inside what `p` is points at.
    fn deeper(p: Place) Place {
        return .{ .cell = p.cell, .deref = true, .far = true };
    }

    /// The value at the place that `node` names.
    fn loaded(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const x = try b.located(node);
        const p = x.place orelse return .{ .ty = x.ty };
        // The length of a slice is no part of the memory it points at.
        if (x.length and !p.deref and p.path.len == 0 and b.cells.items[p.cell].parent == null) return .{ .ty = x.ty };
        return b.load(b.tree.firstToken(node), p, x.ty, try b.text(node));
    }

    fn load(b: *Builder, token: Ast.TokenIndex, p: Place, ty: Type, name: []const u8) Allocator.Error!Value {
        if (!try b.holds(ty)) {
            try b.emit(token, .{ .read = p });
            return .{ .ty = ty };
        }
        // A value that no name holds yet needs no second cell.
        if (b.exact(p) != null and b.cells.items[p.cell].temporary) return .{ .cell = p.cell, .ty = ty };
        const to = try b.temporary(name);
        try b.emit(token, .{ .load = .{ .to = to, .from = p, .handle = try effects.holds(b.t, ty, 0) == .handles } });
        return .{ .cell = to, .ty = ty, .origin = b.exact(p) };
    }

    // Expressions.

    fn plain(ty: Type) Value {
        return .{ .ty = ty };
    }

    /// Where `x` is used after a branch: `to` gets it.
    fn give(b: *Builder, token: Ast.TokenIndex, to: ?Cell, x: Value) Allocator.Error!void {
        const cell = to orelse return;
        // A number that comes with an error holds nothing once it is read.
        const empty = x.ty != .void and x.ty != .error_union and !try b.holds(x.ty);
        const from = if (empty) null else x.cell;
        if (from == null) return b.emit(token, .{ .plain = cell });
        const moves = x.origin != null and try b.deinitOf(x.ty) != null;
        try b.emit(token, .{ .assign = .{ .to = cell, .from = from.?, .origin = if (moves) x.origin else null, .leaf = try b.isLeaf(x.ty) } });
    }

    fn value(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const token = tree.firstToken(node);
        const main = tree.nodeMainToken(node);
        switch (tree.nodeTag(node)) {
            .identifier => {
                const name = tree.tokenSlice(main);
                if (b.named(name) != null) return b.loaded(node);
                return b.constant(node);
            },
            .field_access => {
                var root = node;
                while (tree.nodeTag(root) == .field_access) root = tree.nodeData(root).node_and_token[0];
                if (tree.nodeTag(root) == .identifier and b.named(tree.tokenSlice(tree.nodeMainToken(root))) == null) return b.constant(node);
                if (b.arenaOf(node)) |arena| {
                    var x = try b.located(arena);
                    if (x.ty == .pointer) {
                        const ty = x.ty.pointer.child.*;
                        x = .{ .place = if (x.place) |p| try b.behind(p, ty) else null, .ty = ty };
                    }
                    const p = x.place orelse return plain(x.ty);
                    // The arena stays the owner until memory that lives on
                    // gets the state, so an `errdefer` may still end it.
                    const state = try b.load(token, p, x.ty, try b.text(arena));
                    return .{ .cell = state.cell, .ty = state.ty };
                }
                return b.loaded(node);
            },
            .enum_literal => return b.constant(node),
            .array_access, .deref, .unwrap_optional => return b.loaded(node),
            .grouped_expression => return b.value(tree.nodeData(node).node_and_token[0]),
            .address_of => return b.address(node),
            .slice_open, .slice, .slice_sentinel => return b.slice(node),
            .@"try" => {
                const x = try b.value(tree.nodeData(node).node);
                if (x.ty != .error_union) return x;
                const ok = try b.fork();
                const bad = try b.fork();
                b.here = bad;
                if (x.cell) |c| try b.emit(token, .{ .absent = c });
                try b.fail(token);
                b.here = ok;
                if (x.cell) |c| try b.emit(token, .{ .present = c });
                const ty = payload(x.ty);
                return .{ .cell = if (try b.holds(ty)) x.cell else null, .ty = ty, .origin = x.origin };
            },
            .@"catch", .@"orelse" => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const x = try b.value(lhs);
                const ty = payload(x.ty);
                const to: ?Cell = if (x.cell != null) try b.temporary(try b.text(node)) else null;
                const ok = try b.fork();
                const bad = try b.fork();
                const after = try b.newBlock();
                b.here = bad;
                if (x.cell) |c| try b.emit(token, .{ .absent = c });
                const names = b.names.items.len;
                if (tree.nodeTag(node) == .@"catch" and tree.tokenTag(main + 1) == .pipe) {
                    try b.names.append(b.arena, .{ .name = tree.tokenSlice(main + 2), .cell = null, .ty = caught });
                }
                const y = try b.value(rhs);
                b.names.shrinkRetainingCapacity(names);
                if (b.here != null) try b.give(main, to, y);
                try b.jump(after);
                b.here = ok;
                if (x.cell) |c| try b.emit(token, .{ .present = c });
                try b.give(main, to, .{ .cell = x.cell, .ty = ty, .origin = x.origin });
                try b.jump(after);
                b.here = after;
                return .{ .cell = to, .ty = ty };
            },
            .call_one, .call_one_comma, .call, .call_comma => return b.call(node),
            .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => return b.builtin(node),
            .struct_init_dot, .struct_init_dot_comma, .struct_init_dot_two, .struct_init_dot_two_comma, .struct_init, .struct_init_comma, .struct_init_one, .struct_init_one_comma => return b.structure(node),
            .array_init_dot, .array_init_dot_comma, .array_init_dot_two, .array_init_dot_two_comma, .array_init, .array_init_comma, .array_init_one, .array_init_one_comma => {
                const ty = b.typeOf(node);
                var buffer: [2]Node.Index = undefined;
                const elements = tree.fullArrayInit(&buffer, node).?.ast.elements;
                // `.{}` for a struct is an array literal to the parser.
                if (elements.len == 0) return b.constant(node);
                var to: ?Cell = null;
                const values = try b.arena.alloc(Value, elements.len);
                for (elements, values) |element, *x| x.* = try b.value(element);
                for (values) |x| {
                    const from = x.cell orelse continue;
                    if (to == null) {
                        to = try b.temporary(try b.text(node));
                        try b.emit(token, .{ .plain = to.? });
                    }
                    try b.emit(token, .{ .join = .{ .to = to.?, .from = from } });
                }
                return .{ .cell = to, .ty = ty };
            },
            .if_simple, .@"if" => return b.conditional(node),
            .@"switch", .switch_comma => return b.switched(node),
            .while_simple, .while_cont, .@"while" => return b.whileLoop(node),
            .for_simple, .@"for" => return b.forLoop(node),
            .block, .block_semicolon, .block_two, .block_two_semicolon => {
                const label = translate.blockLabel(tree, node);
                const ty = b.typeOf(node);
                // zct may not know the type, as of an arm of an `if`.
                const to: ?Cell = if (label != null and (!b.t.types.contains(node) or try b.holds(ty))) try b.temporary(try b.text(node)) else null;
                const after = try b.newBlock();
                const names = b.names.items.len;
                try b.open(.{ .label = label, .after = after, .result = to });
                try b.open(.{});
                try b.block(node);
                try b.close(tree.lastToken(node));
                b.names.shrinkRetainingCapacity(names);
                _ = b.scopes.pop();
                try b.jump(after);
                b.here = after;
                return .{ .cell = to, .ty = ty };
            },
            .@"return" => {
                try b.returned(node);
                return plain(.void);
            },
            .@"break", .@"continue" => {
                try b.jumped(node);
                return plain(.void);
            },
            .unreachable_literal => {
                b.here = null;
                return plain(.void);
            },
            .bool_and, .bool_or, .bool_not => {
                const yes = try b.newBlock();
                const no = try b.newBlock();
                const after = try b.newBlock();
                try b.condition(node, yes, no);
                b.here = yes;
                try b.jump(after);
                b.here = no;
                try b.jump(after);
                b.here = after;
                return plain(.bool);
            },
            .negation, .negation_wrap, .bit_not => {
                _ = try b.value(tree.nodeData(node).node);
                return plain(b.typeOf(node));
            },
            .@"comptime", .@"nosuspend" => return b.value(tree.nodeData(node).node),
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .add, .add_wrap, .add_sat, .sub, .sub_wrap, .sub_sat, .mul, .mul_wrap, .mul_sat, .div, .mod, .shl, .shl_sat, .shr, .bit_and, .bit_or, .bit_xor, .array_cat, .merge_error_sets => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                _ = try b.value(lhs);
                _ = try b.value(rhs);
                return plain(b.typeOf(node));
            },
            else => return plain(b.typeOf(node)),
        }
    }

    /// The arena whose `state` the expression `node` reads. Who has the
    /// state can `promote` it back, so it counts as the arena itself.
    fn arenaOf(b: *Builder, node: Node.Index) ?Node.Index {
        const tree = b.tree;
        if (tree.nodeTag(node) != .field_access) return null;
        const arena, const field = tree.nodeData(node).node_and_token;
        if (!std.mem.eql(u8, tree.tokenSlice(field), "state")) return null;
        var ty = b.typeOf(arena);
        if (tree.nodeTag(arena) == .identifier) if (b.named(tree.tokenSlice(tree.nodeMainToken(arena)))) |x| {
            ty = x.ty;
        };
        if (ty == .pointer) ty = ty.pointer.child.*;
        return if (ty == .structure and std.mem.eql(u8, ty.structure.name, "std.heap.ArenaAllocator")) arena else null;
    }

    /// The value of `node`, which names no variable: only one with a
    /// `deinit`, such as `.empty`, matters.
    fn constant(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const ty = b.typeOf(node);
        if (ty == .optional or ty == .error_union or try b.deinitOf(ty) == null) return plain(ty);
        const token = b.tree.firstToken(node);
        const name = try b.text(node);
        const to = try b.temporary(name);
        try b.emit(token, .{ .build = .{ .to = to, .text = name } });
        return .{ .cell = to, .ty = ty };
    }

    /// The variable or temporary that the cell `c` is a part of.
    fn rootOf(b: *Builder, c: Cell) Cell {
        var at = c;
        while (b.cells.items[at].parent) |parent| at = parent;
        return at;
    }

    /// Whether `node` names something that a container declares, such as
    /// `.empty`, which lives as long as the program.
    fn isStatic(b: *Builder, node: Node.Index) bool {
        const tree = b.tree;
        var root = node;
        while (tree.nodeTag(root) == .field_access) root = tree.nodeData(root).node_and_token[0];
        return switch (tree.nodeTag(root)) {
            .enum_literal => root == node,
            .identifier => b.named(tree.tokenSlice(tree.nodeMainToken(root))) == null,
            else => false,
        };
    }

    fn address(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const operand = tree.nodeData(node).node;
        const ty = b.typeOf(node);
        var buffer: [2]Node.Index = undefined;
        if (translate.dotLiteral(tree, operand) or tree.fullArrayInit(&buffer, operand) != null) {
            const x = try b.value(operand);
            return .{ .cell = x.cell, .ty = ty };
        }
        if (b.isStatic(operand)) return plain(ty);
        const x = try b.located(operand);
        const p = x.place orelse return plain(ty);
        // What a call returned is most likely a pointer if code takes the
        // address of a field of it.
        if (x.vague and b.cells.items[b.rootOf(p.cell)].temporary) return plain(ty);
        const to = try b.temporary(try b.text(node));
        try b.emit(tree.firstToken(node), .{ .borrow = .{ .to = to, .of = p, .above = x.above, .maybe = x.vague } });
        return .{ .cell = to, .ty = ty };
    }

    fn slice(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const full = tree.fullSlice(node).?;
        const x = try b.located(full.ast.sliced);
        _ = try b.value(full.ast.start);
        if (full.ast.end.unwrap()) |end| _ = try b.value(end);
        const ty = b.typeOf(node);
        const p = x.place orelse return plain(ty);
        const to = try b.temporary(try b.text(node));
        const of: Place = if (x.ty == .array)
            p
        else if (p.deref or p.path.len > 0) deeper(p) else .{ .cell = p.cell, .deref = true };
        try b.emit(tree.firstToken(node), .{ .borrow = .{ .to = to, .of = of, .above = if (x.ty == .array) x.above else null, .advances = b.advances == node } });
        return .{ .cell = to, .ty = ty };
    }

    fn structure(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const token = tree.firstToken(node);
        const ty = b.typeOf(node);
        var buffer: [2]Node.Index = undefined;
        const full = tree.fullStructInit(&buffer, node).?;
        // Of a literal without a known type, the fields count.
        const known = b.t.types.contains(node);
        try b.storesIn(node, full, if (known) payload(payload(ty)) else null);
        if (known and !try b.holds(ty)) {
            for (full.ast.fields) |field| _ = try b.value(field);
            return plain(ty);
        }
        const deinit = try b.deinitOf(ty);
        const name = try b.text(node);
        const to = try b.temporary(name);
        try b.emit(token, .{ .plain = to });
        // A field that fails leaves those before it with who had them.
        const values = try b.arena.alloc(Value, full.ast.fields.len);
        for (full.ast.fields, values) |field, *x| x.* = try b.value(field);
        for (full.ast.fields, values) |field, x| {
            if (x.cell == null) continue;
            // `.name = value`.
            const part = tree.tokenSlice(tree.firstToken(field) - 2);
            try b.give(tree.firstToken(field), try b.child(to, part, x.ty, if (deinit) |d| d.key else null), x);
        }
        if (deinit != null) try b.emit(token, .{ .build = .{ .to = to, .text = name } });
        return .{ .cell = to, .ty = if (known) ty else .{ .unknown = .{ .name = name, .unit = translate.Table.std_unit } } };
    }

    fn builtin(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const token = tree.firstToken(node);
        const name = tree.tokenSlice(token);
        var buffer: [2]Node.Index = undefined;
        const params = tree.builtinCallParams(&buffer, node).?;
        if (std.mem.eql(u8, name, "@memcpy") or std.mem.eql(u8, name, "@memset") or std.mem.eql(u8, name, "@memmove")) {
            const to = try b.value(params[0]);
            _ = try b.value(params[1]);
            if (to.cell) |c| try b.emit(token, .{ .write = .{ .place = .{ .cell = to.origin orelse c, .deref = true }, .harm = .shuffled } });
            return plain(.void);
        }
        var last: Value = plain(b.typeOf(node));
        for (params) |param| last = try b.value(param);
        if (std.mem.eql(u8, name, "@panic")) b.here = null;
        for ([_][]const u8{ "@as", "@constCast", "@alignCast", "@ptrCast", "@volatileCast" }) |through| {
            if (std.mem.eql(u8, name, through)) return .{ .cell = last.cell, .ty = b.typeOf(node), .origin = last.origin };
        }
        return plain(b.typeOf(node));
    }

    // Calls.

    fn call(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const token = tree.firstToken(node);
        var buffer: [1]Node.Index = undefined;
        const full = tree.fullCall(&buffer, node).?;
        const called = b.t.made.get(node) orelse {
            for (full.ast.params) |param| {
                _ = try b.value(param);
                try b.loseIn(param);
            }
            // So may a method that ends its receiver.
            const last = tree.lastToken(full.ast.fn_expr);
            if (tree.nodeTag(full.ast.fn_expr) == .field_access and endsReceiver(tree.tokenSlice(last))) {
                try b.loseIn(tree.nodeData(full.ast.fn_expr).node_and_token[0]);
            }
            try b.skipped(node, full);
            return plain(b.typeOf(node));
        };
        const fn_expr = full.ast.fn_expr;
        const method = tree.tokenSlice(tree.lastToken(fn_expr));
        const receiver: ?Node.Index = if (called.receiver != null) tree.nodeData(fn_expr).node_and_token[0] else null;
        const nodes = if (receiver) |r| try std.mem.concat(b.arena, Node.Index, &.{ &.{r}, full.ast.params }) else full.ast.params;
        const ret = called.ret orelse b.typeOf(node);
        const name = try b.text(node);

        const allocates = if (called.receiver) |ty| translate.isAllocator(if (ty == .pointer) ty.pointer.child.* else ty) else false;
        if (allocates) if (try b.allocation(node, method, nodes, ret, name)) |result| return result;

        // Who has the state of an arena can make it one again.
        const promotes = if (called.receiver) |ty| std.mem.eql(u8, method, "promote") and b.isArenaState(pointee(ty)) else false;
        // What the function does to that arena, it does to its parameter.
        if (promotes and tree.nodeTag(nodes[0]) == .identifier) if (b.named(tree.tokenSlice(tree.nodeMainToken(nodes[0])))) |of| if (of.cell) |c| if (b.cells.items[c].param != null) {
            for (nodes[1..]) |arg| _ = try b.value(arg);
            return .{ .cell = c, .ty = ret };
        };

        // Zig takes the addresses once it has evaluated the arguments.
        var borrows: std.ArrayList(Borrow) = .empty;
        var args: std.ArrayList(ownership.Arg) = .empty;
        var kinds: std.ArrayList(Type) = .empty;
        var source: std.ArrayList(Cell) = .empty;
        var arena = false;
        var from: u32 = 0;
        var fields: std.ArrayList(ownership.Field) = .empty;
        for (nodes, 0..) |arg, i| {
            // A type, also when a local names it.
            if (!called.values[i]) continue;
            const param = if (i < called.params.len) called.params[i] else null;
            if (try b.passed(arg, param, receiver != null and i == 0, &borrows)) |a| {
                var known = a.arg;
                // The parameter says what the source of the argument does not.
                const ty = if (a.ty == .unknown and param != null and translate.isAllocator(param.?)) param.? else a.ty;
                var at = arg;
                while (b.tree.nodeTag(at) == .field_access) : (known.within += 1) {
                    at = b.tree.nodeData(at).node_and_token[0];
                    if (!(try b.deinitOf(b.typeOf(at)) orelse break).library) break;
                }
                const of = payload(if (ty == .pointer) ty.pointer.child.* else ty);
                known.container = if (try b.deinitOf(of)) |d| d.library else false;
                known.managed = known.container and try b.keepsAllocator(of, 0);
                if (translate.isAllocator(ty)) {
                    known.allocator = b.allocatorOf(arg);
                    switch (known.allocator) {
                        .arena => arena = true,
                        .param => |p| from |= @as(u32, 1) << @intCast(p),
                        .field => |f| try fields.append(b.arena, f),
                        else => {},
                    }
                    if (known.value) |c| try source.append(b.arena, c);
                }
                try args.append(b.arena, known);
                try kinds.append(b.arena, ty);
            } else {
                try args.append(b.arena, .{ .cell = null, .value = null });
                try kinds.append(b.arena, .void);
            }
        }
        const deinit = if (receiver) |_| try b.deinitOf(if (called.receiver.? == .pointer) called.receiver.?.pointer.child.* else called.receiver.?) else null;
        const ends = deinit != null and (std.mem.eql(u8, method, "deinit") or try b.isDeinit(deinit.?, method));
        const of_unknown = if (receiver) |_| (if (called.receiver.? == .pointer) called.receiver.?.pointer.child.* else called.receiver.?) == .unknown else false;
        // Such a call may be of any function that has its name.
        if (of_unknown and called.function == null) try b.skipped(node, full);
        const list = args.items;
        if (!called.checked) try b.effected(called, nodes, list, kinds.items, ret);
        // The function that it starts gets the arguments, and may own them.
        if (!called.checked and startsAnother(method)) for (list) |*arg| {
            if (!arg.address and !arg.handle) arg.lost = true;
        };
        for (borrows.items) |x| {
            // `x.deinit()` uses `x` up, which is no other use of it.
            if (ends and list[0].cell != null and list[0].value == x.to) continue;
            try b.emit(token, .{ .borrow = .{ .to = x.to, .of = x.of, .above = x.above, .passed = true } });
        }
        // Without an allocator or something to change, a callee has nothing
        // to allocate from.
        const changes = for (list) |a| {
            if (a.mutable) break true;
        } else false;
        const owned = deinit != null and deinit.?.library and handsOver(method);
        if (owned) list[0].empties = true;
        if (std.mem.startsWith(u8, method, "fromOwnedSlice") and list.len > 0) if (try b.deinitOf(ret)) |of| if (of.library) {
            list[list.len - 1].becomes = true;
        };
        if (promotes and list.len > 0) list[0].becomes = true;
        const inside = deinit != null and deinit.?.library and !owned and !ends and called.borrows.len == 0 and list.len > 0 and b.pointsInside(called.function);
        const to: ?Cell = if (ret == .error_union or try b.holds(ret)) try b.temporary(name) else null;
        if (called.receiver != null and translate.isAllocator(ret) and list.len > 0 and isRegion(called.receiver.?)) {
            if (list[0].cell) |of| {
                try b.emit(token, .{ .borrow = .{ .to = to.?, .of = .{ .cell = of }, .region = true } });
                return .{ .cell = to, .ty = ret };
            }
        }
        const library = (try b.deinitOf(ret) orelse Deinit{ .key = null, .library = false }).library;
        const c = try b.arena.create(ownership.Call);
        const key: ?ownership.Key = if (called.function) |f| .{ .unit = f.unit, .node = @backingInt(f.decl) } else null;
        c.* = .{
            .gap = if (!ends and !promotes and try b.gap(called, list, kinds.items, ret)) .{ .name = try b.text(fn_expr), .key = key } else null,
            .callee = if (called.checked) .{ .unit = called.function.?.unit, .node = @backingInt(called.function.?.decl) } else null,
            .args = list,
            .borrows = try b.arena.dupe(u32, called.borrows),
            .inside = inside,
            .ends = if (ends) 0 else null,
            .ends_some = of_unknown and called.function == null and list.len > 0 and std.mem.eql(u8, method, "deinit"),
            .through = (ends or of_unknown) and kinds.items.len > 0 and kinds.items[0] == .pointer,
            .to = to,
            .flat = !try b.holds(ret),
            .tells = switch (payload(ret)) {
                .bool, .int, .enumeration => true,
                else => false,
            },
            .vague = payload(ret) == .unknown,
            .removes = list.len > 1 and list[0].container and std.mem.find(u8, method, "emove") != null,
            .value = !called.stored and try b.deinitOf(ret) != null,
            .owned = owned,
            .iterates = if (list.len > 0 and iterator(method))
                if (list[0].container) .memory else if (called.receiver) |r| (if (std.mem.startsWith(u8, pointee(r).name(), "std.")) .fixed else .no) else .no
            else
                .no,
            .idle = source.items.len == 0 and !arena and (library or !changes),
            .empty = promotes or library and called.receiver == null and ret != .error_union and nodes.len == 1 and list.len == 1 and list[0].allocator != .none,
            .source = .{ .cells = source.items, .arena = arena, .params = from, .fields = fields.items },
            .grows = deinit != null and !deinit.?.library,
            .text = name,
            .at = tree.tokenStart(token),
        };
        try b.emit(token, .{ .call = c });
        if (translate.never(ret)) b.here = null;
        return .{ .cell = to, .ty = ret };
    }

    /// Says for each of `list`, the arguments `nodes` of a call of `called`,
    /// which has no flow, what the call does to it and may give back of it.
    fn effected(b: *Builder, called: translate.Made, nodes: []const Node.Index, list: []ownership.Arg, kinds: []const Type, ret: Type) Allocator.Error!void {
        const does = if (called.function) |f| try effects.of(b.t, f, called.params) else null;
        var n: usize = 0;
        for (nodes, called.values, 0..) |node, value_, i| {
            if (!value_) continue;
            defer n += 1;
            const arg = &list[n];
            const param: u32 = @intCast(n);
            arg.partial = b.tree.fullSlice(node) != null;
            arg.handle = try effects.holds(b.t, kinds[n], 0) == .handles;
            var changes: std.ArrayList(ownership.Memory) = .empty;
            var gives: std.ArrayList(ownership.Memory) = .empty;
            if (does) |d| {
                for (d.changes) |c| {
                    if (c.place.param != i) continue;
                    const path = try b.arena.dupe([]const u8, c.place.path);
                    var m = pointedAt(param, path) orelse ownership.Memory{ .param = param, .path = path, .deep = true };
                    m.inside = c.beyond and !m.deep;
                    m.harm = c.harm;
                    m.payload = c.payload;
                    try changes.append(b.arena, m);
                }
                for (d.gives) |g| {
                    if (g.place.param != i) continue;
                    const path = try b.arena.dupe([]const u8, g.place.path);
                    // An item of a list that has no cell.
                    const item = for (path, 0..) |name, at| {
                        if (std.mem.eql(u8, name, "[]")) break at;
                    } else null;
                    if (item != null and g.kind != .address) {
                        try gives.append(b.arena, .{ .param = param, .path = path[0..item.?], .far = true, .maybe = g.maybe });
                        continue;
                    }
                    var m = if (g.kind == .address) pointedAt(param, path) orelse continue else ownership.Memory{ .param = param, .path = path };
                    m.maybe = g.maybe;
                    try gives.append(b.arena, m);
                }
            } else if (!arg.handle) {
                // It frees only what is beyond what it gets (`Gap`).
                if (arg.mutable) {
                    try changes.append(b.arena, .{ .param = param, .payload = true, .harm = .unsure });
                    try changes.append(b.arena, .{ .param = param, .inside = true, .harm = .unsure });
                }
                if (try effects.mayPoint(b.t, ret, kinds[n])) try gives.append(b.arena, .{ .param = param, .maybe = true });
            }
            arg.changes = changes.items;
            arg.gives = gives.items;
            arg.known = does != null;
            if (arg.handle) continue;
            // Only a method that may change its receiver can keep an argument.
            // Without a type, `testing.allocator.free` is a function too.
            const method = b.tree.tokenSlice(b.tree.firstToken(node) -| 2);
            arg.lost = called.function == null and (list[0].mutable and (called.receiver != null or n > 0) or std.mem.eql(u8, method, "free") or std.mem.eql(u8, method, "destroy"));
            // The result may be made of what a literal has, as that of
            // `std.EnumMap.init`.
            if (does == null and translate.dotLiteral(b.tree, node) and try b.holds(ret)) arg.lost = true;
            // Who has the state of an arena may end the arena.
            if (b.arenaOf(node) != null) arg.lost = true;
            var to: usize = 0;
            for (called.values, 0..) |other, j| {
                if (!other) continue;
                defer to += 1;
                if (to >= list.len) break;
                if (i == j or !list[to].mutable or to >= 32) continue;
                const keeps: effects.Kept = if (does) |d| d.keptBy(j).has(i) else if (called.function == null) .no else .maybe;
                if (keeps == .no) continue;
                // Only a method that may change its receiver, with a
                // parameter of a generic type, seems to keep an argument.
                // Of the others zct says no leak, and no borrow either.
                if (called.generic[i] and list[0].mutable) arg.kept |= @as(u32, 1) << @intCast(to) else if (does != null and does.?.keptBy(j).whole >> @intCast(i) & 1 != 0) arg.lost = true;
            }
        }
    }

    /// The memory `path` of the argument `param`, or null if no pointer leads
    /// there.
    fn pointedAt(param: u32, path: ownership.Path) ?ownership.Memory {
        var i = path.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, path[i], "*")) return .{ .param = param, .path = path[0..i], .inner = path[i + 1 ..] };
        }
        return null;
    }

    /// Whether `ty` is `std.heap.ArenaAllocator.State`.
    fn isArenaState(b: *Builder, ty: Type) bool {
        if (std.mem.endsWith(u8, ty.name(), "ArenaAllocator.State")) return true;
        if (ty != .structure or !std.mem.eql(u8, ty.name(), "State")) return false;
        return std.mem.endsWith(u8, b.t.file.libraryFile(ty.structure.unit) orelse return false, "ArenaAllocator.zig");
    }

    /// Notes that code which zct could not read gets the value of `node`, and
    /// may keep or free it: a variable, or one that a literal has.
    fn loseIn(b: *Builder, node: Node.Index) Allocator.Error!void {
        const tree = b.tree;
        var buffer: [2]Node.Index = undefined;
        if (tree.nodeTag(node) == .identifier) {
            const token = tree.nodeMainToken(node);
            const x = b.named(tree.tokenSlice(token)) orelse return;
            if (x.cell) |c| try b.emit(token, .{ .lose = c });
        } else if (tree.fullStructInit(&buffer, node)) |full| {
            for (full.ast.fields) |field| try b.loseIn(field);
        } else if (tree.fullArrayInit(&buffer, node)) |full| {
            for (full.ast.elements) |element| try b.loseIn(element);
        }
    }

    /// Notes the call `node`, which zct could not read.
    fn skipped(b: *Builder, node: Node.Index, full: Ast.full.Call) Allocator.Error!void {
        const file = b.t.file;
        const callee = file.calleeOf(file.unitAt(file.index).containers, node);
        const args = try b.arena.alloc(ownership.Origin, full.ast.params.len);
        for (full.ast.params, args) |param, *arg| arg.* = b.allocatorOf(param);
        try b.unread.append(b.arena, .{
            .callee = if (callee) |c| .{ .unit = c.unit, .node = @backingInt(c.decl) } else null,
            .name = b.tree.tokenSlice(b.tree.lastToken(full.ast.fn_expr)),
            .args = args,
            .at = b.tree.tokenStart(b.tree.firstToken(node)),
        });
    }

    /// Where the allocator `node` comes from.
    fn allocatorOf(b: *Builder, node: Node.Index) ownership.Origin {
        const tree = b.tree;
        const by_name = originNamed(translate.nodeText(tree, node));
        switch (tree.nodeTag(node)) {
            .grouped_expression => return b.allocatorOf(tree.nodeData(node).node_and_token[0]),
            .identifier => {
                const x = b.named(tree.tokenSlice(tree.nodeMainToken(node))) orelse return by_name;
                return if (x.allocator == .none) by_name else x.allocator;
            },
            // A build frees all that it made at once.
            .field_access => {
                const of, const field = tree.nodeData(node).node_and_token;
                if (!std.mem.eql(u8, tree.tokenSlice(field), "allocator")) return if (by_name == .none) b.fieldOf(node) orelse .none else by_name;
                const ty = b.typeOf(of);
                const inner = if (ty == .pointer) ty.pointer.child.* else ty;
                const of_build = switch (inner) {
                    .structure => |c| c.node == .root and std.mem.eql(u8, b.t.file.libraryFile(c.unit) orelse "", "Build.zig"),
                    .unknown => |u| std.mem.eql(u8, u.name, "std.Build") or std.mem.eql(u8, u.name, "Build"),
                    else => false,
                };
                if (of_build) return .arena;
                return if (by_name == .none) b.fieldOf(node) orelse .none else by_name;
            },
            .call_one, .call_one_comma => {
                const called = b.t.made.get(node) orelse return by_name;
                const receiver = called.receiver orelse return by_name;
                if (isRegion(receiver)) return .arena;
                if (!hasFallback(receiver)) return by_name;
                // Past the end of its buffer it is the other allocator.
                var buffer: [1]Node.Index = undefined;
                const of = tree.nodeData(tree.fullCall(&buffer, node).?.ast.fn_expr).node_and_token[0];
                if (tree.nodeTag(of) != .identifier) return by_name;
                const x = b.named(tree.tokenSlice(tree.nodeMainToken(of))) orelse return by_name;
                return if (x.allocator == .none) by_name else x.allocator;
            },
            else => return by_name,
        }
    }

    /// The allocator that `node`, `x.gpa`, reads from a field of a type that
    /// the checked code declares. Provisional name.
    fn fieldOf(b: *Builder, node: Node.Index) ?ownership.Origin {
        const of, const field = b.tree.nodeData(node).node_and_token;
        if (std.mem.endsWith(u8, b.tree.tokenSlice(field), "child_allocator")) return null;
        const index = (b.allocatorField(payload(pointee(b.typeOf(of))), b.tree.tokenSlice(field)) catch return null) orelse return null;
        return .{ .field = index };
    }

    /// The field `name` of the type `ty`, if it is an allocator.
    fn allocatorField(b: *Builder, ty: Type, name: []const u8) Allocator.Error!?ownership.Field {
        if (ty != .structure or ty.structure.table() or b.t.file.libraryFile(ty.structure.unit) != null) return null;
        for (try b.t.membersOf(ty), 0..) |m, i| {
            if (i > std.math.maxInt(u5)) return null;
            if (std.mem.eql(u8, m.name, name)) return if (translate.isAllocator(m.ty.*)) .{ .key = .{ .unit = ty.structure.unit, .node = @backingInt(ty.structure.node) }, .index = @intCast(i), .name = name } else null;
        }
        return null;
    }

    /// Notes what `literal`, which is `full`, of the type `ty`, null if zct does not
    /// know it, sets the allocators among its fields to.
    fn storesIn(b: *Builder, literal: Node.Index, full: Ast.full.StructInit, ty: ?Type) Allocator.Error!void {
        const tree = b.tree;
        for (full.ast.fields) |node| {
            const name = tree.tokenSlice(tree.firstToken(node) - 2);
            const at = tree.tokenStart(tree.firstToken(node));
            if (ty) |known| {
                const field = try b.allocatorField(known, name) orelse continue;
                try b.stored.append(b.arena, .{ .key = field.key, .index = field.index, .name = name, .origin = b.allocatorOf(node), .at = at });
            } else if (std.ascii.findIgnoreCase(name, "alloc") != null or originNamed(name) == .other) {
                try b.stored.append(b.arena, .{ .key = null, .name = name, .origin = b.allocatorOf(node), .at = at });
            }
        }
        // One that the literal leaves out has the value of its declaration.
        const known = ty orelse return;
        if (known != .structure or known.structure.table()) return;
        for (try b.t.membersOf(known)) |m| {
            for (full.ast.fields) |node| {
                if (std.mem.eql(u8, tree.tokenSlice(tree.firstToken(node) - 2), m.name)) break;
            } else if (try b.allocatorField(known, m.name)) |field|
                try b.stored.append(b.arena, .{ .key = field.key, .index = field.index, .name = m.name, .origin = .none, .at = tree.tokenStart(tree.firstToken(literal)) });
        }
    }

    fn isArena(ty: Type) bool {
        return std.mem.endsWith(u8, ty.name(), "ArenaAllocator");
    }

    fn hasFallback(ty: Type) bool {
        const name = (if (ty == .pointer) ty.pointer.child.* else ty).name();
        return std.mem.endsWith(u8, name, "BufferFirstAllocator");
    }

    /// Whether what the allocator of a `ty` makes needs no `free`: it ends
    /// with the `ty`.
    fn isRegion(ty: Type) bool {
        const name = (if (ty == .pointer) ty.pointer.child.* else ty).name();
        return std.mem.endsWith(u8, name, "ArenaAllocator") or std.mem.endsWith(u8, name, "FixedBufferAllocator");
    }

    /// Whether the function `name` starts another one, with the arguments
    /// for that among its own.
    fn startsAnother(name: []const u8) bool {
        for ([_][]const u8{ "async", "concurrent", "spawn" }) |known| {
            if (std.mem.eql(u8, name, known)) return true;
        }
        return false;
    }

    /// Whether the method `name` of a library type returns what its receiver
    /// owned.
    fn handsOver(name: []const u8) bool {
        for ([_][]const u8{ "toArrayList", "toManaged", "moveToUnmanaged", "move" }) |known| {
            if (std.mem.eql(u8, name, known)) return true;
        }
        return std.mem.startsWith(u8, name, "toOwned");
    }

    /// Whether the method `f` of a library container returns pointers into
    /// what the container holds, such as `addOne` or `getOrPut`, and no copy
    /// of an element, such as `pop` or `fetchRemove`: its result type says.
    fn pointsInside(b: *Builder, f: ?translate.Target.Function) bool {
        const function = f orelse return false;
        const tree = if (function.unit == translate.Table.std_unit) b.t.file.table.tree else b.t.file.unitAt(function.unit).tree;
        var buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, function.decl) orelse return false;
        var at = proto.ast.return_type.unwrap() orelse return false;
        while (true) switch (tree.nodeTag(at)) {
            .optional_type => at = tree.nodeData(at).node,
            .error_union => at = tree.nodeData(at).node_and_node[1],
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(at));
                return std.mem.eql(u8, name, "Entry") or std.mem.eql(u8, name, "GetOrPutResult") or std.mem.endsWith(u8, name, "Iterator");
            },
            else => return tree.fullPtrType(at) != null,
        };
    }

    /// Whether a call of `called` with `args` of the types `kinds` may use up
    /// or keep what it gets, or return something that the caller owns,
    /// without zct knowing.
    fn gap(b: *Builder, called: translate.Made, args: []const ownership.Arg, kinds: []const Type, ret: Type) Allocator.Error!bool {
        if (called.checked) return false;
        const result = try b.holds(ret);
        var some = false;
        var allocator = false;
        var kept = false;
        for (args, kinds) |arg, ty| {
            if (arg.value == null) continue;
            if (translate.isAllocator(ty)) allocator = true else some = true;
            if (arg.kept != 0) kept = true;
        }
        const f = called.function orelse return some or (allocator and result);
        if (f.unit == translate.Table.std_unit) return false;
        // The standard library frees nothing without an allocator, and keeps
        // only what a container holds.
        if (b.t.file.libraryFile(f.unit) != null and !allocator and !kept and !result) return false;
        return some or (allocator and result);
    }

    const Borrow = struct { to: Cell, of: Place, above: ?usize };

    /// Evaluates the argument `node` for a parameter of type `param`, if
    /// that is known. Null if it holds no pointer. An address goes to
    /// `borrows`.
    fn passed(b: *Builder, node: Node.Index, param: ?Type, receiver: bool, borrows: *std.ArrayList(Borrow)) Allocator.Error!?struct { arg: ownership.Arg, ty: Type } {
        const tree = b.tree;
        const by_address = tree.nodeTag(node) == .address_of and !translate.dotLiteral(tree, tree.nodeData(node).node);
        if (by_address or receiver) {
            var x = try b.located(if (by_address) tree.nodeData(node).node else node);
            // Zig reads the receiver of a method that takes a value.
            if (!by_address and x.place != null and x.ty == .pointer and param != null and param.? == .structure) {
                const ty = x.ty.pointer.child.*;
                x = .{ .place = try b.behind(x.place.?, ty), .ty = ty };
            }
            const p = x.place orelse return null;
            if (by_address or (x.ty != .pointer and (param == null or param.? == .pointer))) {
                const mutable = if (param) |ty| ty != .pointer or ty.pointer.mutable else true;
                if (!p.deref and b.cells.items[p.cell].temporary) try b.addressed.put(b.arena, p.cell, {});
                const to = try b.temporary(try b.text(node));
                try borrows.append(b.arena, .{ .to = to, .of = p, .above = x.above });
                return .{ .arg = .{ .cell = b.exact(p), .value = to, .address = true, .mutable = mutable }, .ty = x.ty };
            }
            const v = try b.load(tree.firstToken(node), p, x.ty, try b.text(node));
            const c = v.cell orelse return null;
            return .{ .arg = .{ .cell = v.origin orelse c, .value = c, .mutable = mayWrite(param orelse x.ty) }, .ty = x.ty };
        }
        const v = try b.value(node);
        const c = v.cell orelse return null;
        return .{ .arg = .{ .cell = v.origin orelse c, .value = c, .mutable = mayWrite(param orelse v.ty) }, .ty = v.ty };
    }

    fn mayWrite(ty: Type) bool {
        return switch (ty) {
            .pointer => |p| p.mutable,
            .slice => |s| s.mutable,
            .optional => |o| mayWrite(o.child.*),
            else => false,
        };
    }

    /// The call `node` of the method `method` of a `std.mem.Allocator`, if
    /// it makes a resource or uses one up.
    fn allocation(b: *Builder, node: Node.Index, method: []const u8, nodes: []const Node.Index, ret: Type, name: []const u8) Allocator.Error!?Value {
        const token = b.tree.firstToken(node);
        const Does = enum { memory, item, free, destroy, renew };
        const does = std.StaticStringMap(Does).initComptime(.{
            .{ "alloc", .memory },          .{ "allocWithOptions", .memory }, .{ "allocSentinel", .memory },
            .{ "alignedAlloc", .memory },   .{ "dupe", .memory },             .{ "dupeSentinel", .memory },
            .{ "dupeZ", .memory },          .{ "print", .memory },            .{ "printSentinel", .memory },
            .{ "create", .item },           .{ "alignedCreate", .item },      .{ "free", .free },
            .{ "destroy", .destroy },       .{ "realloc", .renew },           .{ "remap", .renew },
            .{ "reallocAdvanced", .renew },
        }).get(method) orelse return null;
        const allocator = try b.value(nodes[0]);
        const source: ownership.Source = .{
            .cells = if (allocator.cell) |c| try b.arena.dupe(Cell, &.{c}) else &.{},
            .arena = b.allocatorOf(nodes[0]) == .arena,
            .params = switch (b.allocatorOf(nodes[0])) {
                .param => |p| @as(u32, 1) << @intCast(p),
                else => 0,
            },
            .fields = switch (b.allocatorOf(nodes[0])) {
                .field => |f| try b.arena.dupe(ownership.Field, &.{f}),
                else => &.{},
            },
        };
        switch (does) {
            .memory, .item => {
                for (nodes[1..]) |arg| _ = try b.value(arg);
                const to = try b.temporary(name);
                try b.emit(token, .{ .fresh = .{ .to = to, .kind = if (does == .item) .item else .memory, .source = source, .text = name } });
                return .{ .cell = to, .ty = ret };
            },
            .free, .destroy => {
                const x = try b.located(b.whole(nodes[1]));
                if (x.place) |p| if (p.deref or p.path.len > 0) try b.emit(token, .{ .read = p });
                if (b.exact(x.place)) |c| try b.emit(token, .{ .take = .{ .of = c, .how = if (does == .free) .freed else .destroyed } });
                return plain(.void);
            },
            .renew => {
                const x = try b.located(b.whole(nodes[1]));
                for (nodes[2..]) |arg| _ = try b.value(arg);
                const to = try b.temporary(name);
                const c = try b.arena.create(ownership.Call);
                c.* = .{
                    .callee = null,
                    .args = try b.arena.dupe(ownership.Arg, &.{.{ .cell = b.exact(x.place), .value = null, .takes = true }}),
                    .to = to,
                    .owned = true,
                    .source = source,
                    .text = name,
                    .at = b.tree.tokenStart(token),
                };
                try b.emit(token, .{ .call = c });
                return .{ .cell = to, .ty = ret };
            },
        }
    }

    /// The allocation that `node` frees: `x` for `x[0..n]`, which is all of
    /// it.
    fn whole(b: *Builder, node: Node.Index) Node.Index {
        const full = b.tree.fullSlice(node) orelse return node;
        if (b.tree.nodeTag(full.ast.start) != .number_literal or !std.mem.eql(u8, translate.nodeText(b.tree, full.ast.start), "0")) return node;
        return full.ast.sliced;
    }

    // Branches and loops.

    /// Goes to `yes` if the condition `node` holds and to `no` otherwise.
    fn condition(b: *Builder, node: Node.Index, yes: u32, no: u32) Allocator.Error!void {
        const tree = b.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return b.condition(tree.nodeData(node).node_and_token[0], yes, no),
            .bool_not => return b.condition(tree.nodeData(node).node, no, yes),
            .bool_and => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const next = try b.newBlock();
                try b.condition(lhs, next, no);
                b.here = next;
                return b.condition(rhs, yes, no);
            },
            .bool_or => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const next = try b.newBlock();
                try b.condition(lhs, yes, next);
                b.here = next;
                return b.condition(rhs, yes, no);
            },
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (std.mem.eql(u8, name, "true")) return b.jump(yes);
                if (std.mem.eql(u8, name, "false")) return b.jump(no);
            },
            .field_access => {
                const lhs, const token = tree.nodeData(node).node_and_token;
                if (std.mem.eql(u8, tree.tokenSlice(token), "found_existing")) {
                    const x = try b.located(lhs);
                    if (b.exact(x.place)) |c| try b.emitIn(yes, token, .{ .existing = c });
                }
            },
            .equal_equal, .bang_equal => if (translate.nullTested(tree, node)) |operand| {
                const x = try b.located(operand);
                const cell = b.exact(x.place);
                try b.found(tree.firstToken(node), cell, if (tree.nodeTag(node) == .equal_equal) no else yes, if (tree.nodeTag(node) == .equal_equal) yes else no);
                return;
            },
            else => {},
        }
        _ = try b.value(node);
        if (b.here) |from| try b.blocks.items[from].next.append(b.arena, yes);
        try b.jump(no);
    }

    /// Goes to `some` if what the cell is is there, and to `none` if it is
    /// `null` or an error.
    fn found(b: *Builder, token: Ast.TokenIndex, cell: ?Cell, some: u32, none: u32) Allocator.Error!void {
        const there = try b.fork();
        const gone = try b.fork();
        b.here = there;
        if (cell) |c| try b.emit(token, .{ .present = c });
        try b.jump(some);
        b.here = gone;
        if (cell) |c| try b.emit(token, .{ .absent = c });
        try b.jump(none);
    }

    /// What an `if` or `while` tests: a condition, or an optional or error
    /// union whose payload `capture` names.
    fn tested(b: *Builder, node: Node.Index, capture: ?Ast.TokenIndex, other: ?Ast.TokenIndex, yes: u32, no: u32) Allocator.Error!?Located {
        if (capture == null and other == null) {
            try b.condition(node, yes, no);
            return null;
        }
        const x = try b.located(node);
        const cell = b.exact(x.place);
        try b.found(b.tree.firstToken(node), cell, yes, no);
        // `fetchPut` returns what had the key, and keeps that key.
        var buffer: [1]Node.Index = undefined;
        const tested_ = if (b.tree.nodeTag(node) == .@"try") b.tree.nodeData(node).node else node;
        if (b.tree.fullCall(&buffer, tested_)) |full| if (cell) |c| {
            const token = b.tree.lastToken(full.ast.fn_expr);
            if (std.mem.startsWith(u8, b.tree.tokenSlice(token), "fetchPut")) try b.emitIn(yes, token, .{ .existing = c });
        };
        return .{ .place = x.place, .ty = payload(x.ty), .above = if (x.ty == .optional or x.ty == .error_union) 0 else null };
    }

    /// Names what the capture at `token`, `x` or `*x`, takes from `of`.
    fn captured(b: *Builder, token: Ast.TokenIndex, of: Located) Allocator.Error!void {
        const tree = b.tree;
        const pointer = tree.tokenTag(token) == .asterisk;
        const at = if (pointer) token + 1 else token;
        const name = tree.tokenSlice(at);
        if (std.mem.eql(u8, name, "_")) return;
        const p = of.place orelse {
            return b.names.append(b.arena, .{ .name = name, .cell = null, .ty = if (pointer) try b.t.pointerTo(of.ty, true) else of.ty });
        };
        if (pointer) {
            const cell = (try b.declare(name, try b.t.pointerTo(of.ty, true))).?;
            return b.emit(at, .{ .borrow = .{ .to = cell, .of = p, .above = of.above } });
        }
        if (!try b.holds(of.ty)) {
            try b.emit(at, .{ .read = p });
            return b.names.append(b.arena, .{ .name = name, .cell = null, .ty = of.ty });
        }
        const cell = (try b.declare(name, of.ty)).?;
        try b.emit(at, .{ .load = .{ .to = cell, .from = p, .handle = try effects.holds(b.t, of.ty, 0) == .handles } });
    }

    fn conditional(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const full = tree.fullIf(node).?;
        const ty = b.typeOf(node);
        const to: ?Cell = if (full.ast.else_expr != .none and (!b.t.types.contains(node) or try b.holds(ty))) try b.temporary(try b.text(node)) else null;
        const yes = try b.newBlock();
        const no = try b.newBlock();
        const after = try b.newBlock();
        const of = try b.tested(full.ast.cond_expr, full.payload_token, full.error_token, yes, no);
        b.here = yes;
        try b.arm(full.ast.then_expr, full.payload_token, of, to, after);
        b.here = no;
        if (full.ast.else_expr.unwrap()) |other| {
            try b.arm(other, full.error_token, .{ .place = null, .ty = caught }, to, after);
        } else {
            b.blocks.items[after].guard = if (b.decides(full.ast.cond_expr)) .always else .weak;
            if (b.testedReturn(full.ast.cond_expr, full.ast.then_expr)) |c| try b.emit(tree.firstToken(node), .{ .doubt = c });
            try b.jump(after);
        }
        b.here = after;
        return .{ .cell = to, .ty = ty };
    }

    /// The local that `if (x.n != 0) return x;` tests a part of and returns,
    /// which may say whether it owns something. Provisional name.
    fn testedReturn(b: *Builder, condition_: Node.Index, node: Node.Index) ?Cell {
        const tree = b.tree;
        if (tree.nodeTag(node) != .@"return") return null;
        const value_ = tree.nodeData(node).opt_node.unwrap() orelse return null;
        if (tree.nodeTag(value_) != .identifier) return null;
        const name = tree.tokenSlice(tree.nodeMainToken(value_));
        const x = b.named(name) orelse return null;
        for (tree.firstToken(condition_)..tree.lastToken(condition_)) |i| {
            const token: Ast.TokenIndex = @intCast(i);
            if (tree.tokenTag(token) == .identifier and tree.tokenTag(token + 1) == .period and std.mem.eql(u8, tree.tokenSlice(token), name)) return x.cell;
        }
        return null;
    }

    /// Whether the condition `node` may say who owns something: it tests a
    /// local `var`, a part of something, or what the build is for.
    /// Provisional name.
    fn decides(b: *Builder, node: Node.Index) bool {
        const tree = b.tree;
        for (tree.firstToken(node)..tree.lastToken(node) + 1) |i| {
            const token: Ast.TokenIndex = @intCast(i);
            switch (tree.tokenTag(token)) {
                .keyword_comptime => return true,
                .period => if (tree.tokenTag(token + 1) == .identifier and tree.tokenTag(token - 1) == .identifier and tree.tokenTag(token + 2) != .l_paren) return true,
                .identifier => if (b.named(tree.tokenSlice(token))) |x| if (x.changes and x.ty == .bool) return true,
                else => {},
            }
        }
        return false;
    }

    /// The arm `node` of a branch, whose value goes to `to` if that is one.
    fn arm(b: *Builder, node: Node.Index, capture: ?Ast.TokenIndex, of: ?Located, to: ?Cell, after: u32) Allocator.Error!void {
        const names = b.names.items.len;
        try b.open(.{});
        if (capture) |token| try b.captured(token, of.?);
        if (to != null) {
            const x = try b.value(node);
            try b.give(b.tree.firstToken(node), to, x);
        } else try b.statement(node);
        try b.close(b.tree.lastToken(node));
        b.names.shrinkRetainingCapacity(names);
        try b.jump(after);
    }

    fn switched(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const full = tree.fullSwitch(node).?;
        const ty = b.typeOf(node);
        // zct may not know the type, as where it could not read the condition.
        const to: ?Cell = if (!b.t.types.contains(node) or try b.holds(ty)) try b.temporary(try b.text(node)) else null;
        const start = tree.firstToken(full.ast.condition);
        var of = try b.located(full.ast.condition);
        if (of.place) |p| try b.emit(start, .{ .read = p });
        const after = try b.newBlock();
        const again: ?u32 = if (totality.goesRound(tree, node)) try b.newBlock() else null;
        if (again) |head| {
            // Each round tests another value.
            if (try b.holds(of.ty)) {
                const cell = try b.temporary(try b.text(full.ast.condition));
                const x: Value = if (of.place) |p| try b.load(start, p, of.ty, try b.text(full.ast.condition)) else plain(of.ty);
                try b.give(start, cell, .{ .cell = x.cell, .ty = of.ty });
                of.place = .{ .cell = cell };
            } else of.place = null;
            try b.jump(head);
            b.here = head;
        }
        const starts = try b.arena.alloc(u32, full.ast.cases.len);
        for (starts) |*start_| start_.* = try b.fork();
        try b.open(.{
            .prongs = full.ast.cases,
            .starts = starts,
            .label = if (full.label_token) |l| tree.tokenSlice(l) else null,
            .after = after,
            .again = again,
            .result = to,
            .tested = if (of.place) |p| p.cell else null,
        });
        for (full.ast.cases, starts) |case_node, start_| {
            const case = tree.fullSwitchCase(case_node).?;
            b.here = start_;
            var payload_ = of;
            if (of.ty == .tagged_union) if (b.exact(of.place)) |c| if (try b.variantsOf(full.ast.cases, case)) |names| {
                try b.emit(tree.firstToken(case_node), .{ .only = .{ .cell = c, .parts = names, .others = case.ast.values.len == 0 } });
            };
            // The code says nothing about another variant, so what it owns
            // is not known. A `deinit` would say it.
            if (case.payload_token == null and of.ty == .tagged_union and try b.deinitOf(of.ty) == null) {
                const owns = for (try b.t.membersOf(of.ty)) |m| {
                    const named_ = for (case.ast.values) |item| {
                        if (tree.nodeTag(item) == .enum_literal and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(item)), m.name)) break true;
                    } else false;
                    if (named_ and try b.holds(m.ty.*)) break true;
                } else false;
                if (b.exact(of.place)) |c| try b.emit(tree.firstToken(case_node), if (owns) .{ .doubt = c } else .{ .absent = c });
            }
            if (of.place) |p| if (case.payload_token != null and case.ast.values.len == 1 and tree.nodeTag(case.ast.values[0]) == .enum_literal and of.ty == .tagged_union) {
                const name = tree.tokenSlice(tree.nodeMainToken(case.ast.values[0]));
                const member = for (try b.t.membersOf(of.ty)) |m| {
                    if (std.mem.eql(u8, m.name, name)) break m.ty.*;
                } else of.ty;
                payload_ = .{
                    .place = if (!p.deref and p.path.len == 0 and try b.holds(member)) .{ .cell = try b.child(p.cell, name, member, if (try b.deinitOf(of.ty)) |d| d.key else null) } else .{ .cell = p.cell, .deref = p.deref, .far = p.far, .path = try std.mem.concat(b.arena, []const u8, &.{ p.path, &.{name} }) },
                    .ty = member,
                    .above = 1,
                };
            };
            try b.arm(case.ast.target_expr, case.payload_token, payload_, to, after);
        }
        _ = b.scopes.pop();
        b.here = after;
        return .{ .cell = to, .ty = ty };
    }

    /// The variants that the prong `case` is for, or if it is the `else`,
    /// those that the other ones are for. Null if zct cannot tell.
    fn variantsOf(b: *Builder, cases: []const Node.Index, case: Ast.full.SwitchCase) Allocator.Error!?[]const []const u8 {
        const tree = b.tree;
        var names: std.ArrayList([]const u8) = .empty;
        var values = case.ast.values;
        var i: usize = 0;
        while (true) {
            for (values) |item| {
                if (tree.nodeTag(item) != .enum_literal) return null;
                try names.append(b.arena, tree.tokenSlice(tree.nodeMainToken(item)));
            }
            if (case.ast.values.len > 0 or i == cases.len) return names.items;
            values = tree.fullSwitchCase(cases[i]).?.ast.values;
            i += 1;
        }
    }

    fn whileLoop(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const full = tree.fullWhile(node).?;
        const ty = b.typeOf(node);
        const ends = full.ast.else_expr != .none or std.mem.eql(u8, try b.text(full.ast.cond_expr), "true");
        const to: ?Cell = if (ends and try b.holds(ty)) try b.temporary(try b.text(node)) else null;
        const head = try b.newBlock();
        const yes = try b.newBlock();
        const no = try b.newBlock();
        const again = try b.newBlock();
        const after = try b.newBlock();
        try b.jump(head);
        b.here = head;
        // What the condition makes ends with each test of it.
        try b.open(.{ .label = if (full.label_token) |l| tree.tokenSlice(l) else null, .loop = true, .after = after, .again = again, .result = to });
        try b.open(.{});
        const of = try b.tested(full.ast.cond_expr, full.payload_token, full.error_token, yes, no);
        b.here = yes;
        try b.arm(full.ast.then_expr, full.payload_token, of, null, again);
        const cells = b.scopes.pop().?.cells.items;
        _ = b.scopes.pop();
        b.here = again;
        if (full.ast.cont_expr.unwrap()) |cont| try b.statement(cont);
        try b.ended(cells, tree.lastToken(node));
        try b.jump(head);
        b.here = no;
        try b.ended(cells, tree.lastToken(node));
        if (full.ast.else_expr.unwrap()) |other| {
            try b.arm(other, full.error_token, .{ .place = null, .ty = caught }, to, after);
        } else try b.jump(after);
        b.here = after;
        return .{ .cell = to, .ty = ty };
    }

    fn ended(b: *Builder, cells: []const Cell, token: Ast.TokenIndex) Allocator.Error!void {
        for (cells) |c| try b.emit(token, .{ .end = .{ .cell = c, .exit = .scope } });
    }

    fn forLoop(b: *Builder, node: Node.Index) Allocator.Error!Value {
        const tree = b.tree;
        const full = tree.fullFor(node).?;
        const ty = b.typeOf(node);
        const to: ?Cell = if (full.ast.else_expr != .none and try b.holds(ty)) try b.temporary(try b.text(node)) else null;
        var inputs: std.ArrayList(Located) = .empty;
        for (full.ast.inputs) |input| {
            if (tree.nodeTag(input) == .for_range) {
                const first, const last = tree.nodeData(input).node_and_opt_node;
                _ = try b.value(first);
                if (last.unwrap()) |l| _ = try b.value(l);
                try inputs.append(b.arena, .{ .place = null, .ty = .void });
                continue;
            }
            var x = try b.located(input);
            // The loop goes on with the slice that it starts with.
            if (x.ty == .slice) if (b.exact(x.place)) |c| if (b.cells.items[c].parent != null) {
                const held = try b.temporary(try b.text(input));
                try b.emit(tree.firstToken(input), .{ .load = .{ .to = held, .from = x.place.? } });
                x.place = .{ .cell = held };
            };
            var over = x.ty;
            const through = over == .pointer;
            if (through) over = over.pointer.child.*;
            const elem: Type = switch (over) {
                .slice => |s| s.elem.*,
                .array => |a| a.elem.*,
                else => .void,
            };
            const place: ?Place = if (x.place) |p|
                if (over == .array and !through)
                    .{ .cell = p.cell, .deref = p.deref, .far = p.far, .path = try std.mem.concat(b.arena, []const u8, &.{ p.path, &.{"[]"} }) }
                else if (p.deref or p.path.len > 0) deeper(p) else .{ .cell = p.cell, .deref = true }
            else
                null;
            try inputs.append(b.arena, .{ .place = place, .ty = elem });
        }
        const head = try b.newBlock();
        const after = try b.newBlock();
        try b.jump(head);
        b.here = head;
        const body = try b.fork();
        const no = try b.fork();
        b.here = body;
        try b.open(.{ .label = if (full.label_token) |l| tree.tokenSlice(l) else null, .loop = true, .after = after, .again = head, .result = to });
        const names = b.names.items.len;
        try b.open(.{});
        var token = full.payload_token;
        for (inputs.items) |input| {
            try b.captured(token, input);
            token += if (tree.tokenTag(token) == .asterisk) 3 else 2;
        }
        try b.statement(full.ast.then_expr);
        try b.close(tree.lastToken(full.ast.then_expr));
        b.names.shrinkRetainingCapacity(names);
        try b.jump(head);
        _ = b.scopes.pop();
        b.here = no;
        if (full.ast.else_expr.unwrap()) |other| {
            try b.arm(other, null, null, to, after);
        } else try b.jump(after);
        b.here = after;
        return .{ .cell = to, .ty = ty };
    }

    // Statements.

    /// The statements of the block `node`, whose names its scope keeps until
    /// what it defers has run.
    fn block(b: *Builder, node: Node.Index) Allocator.Error!void {
        var buffer: [2]Node.Index = undefined;
        for (b.tree.blockStatements(&buffer, node).?) |s| try b.statement(s);
    }

    fn statement(b: *Builder, node: Node.Index) Allocator.Error!void {
        if (b.here == null) return;
        const tree = b.tree;
        switch (tree.nodeTag(node)) {
            .@"defer", .@"errdefer" => return b.scopes.items[b.scopes.items.len - 1].deferred.append(b.arena, node),
            else => {},
        }
        if (tree.fullVarDecl(node)) |decl| return b.variable(decl);
        try b.open(.{});
        defer _ = b.scopes.pop();
        const token = tree.firstToken(node);
        const main = tree.nodeMainToken(node);
        switch (tree.nodeTag(node)) {
            .assign => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                try b.assigned(lhs, rhs);
            },
            .assign_destructure => {
                const full = tree.assignDestructure(node);
                var buffer: [2]Node.Index = undefined;
                const elements: ?[]const Node.Index = if (tree.fullArrayInit(&buffer, full.ast.value_expr)) |a| a.ast.elements else null;
                const x: ?Value = if (elements == null) try b.value(full.ast.value_expr) else null;
                var values: std.ArrayList(Value) = .empty;
                for (0..full.ast.variables.len) |i| try values.append(b.arena, x orelse try b.value(elements.?[i]));
                for (full.ast.variables, values.items) |variable_, v| {
                    if (tree.fullVarDecl(variable_)) |decl| {
                        const name = tree.tokenSlice(decl.ast.mut_token + 1);
                        const ty = b.t.types.get(variable_) orelse v.ty;
                        if (v.cell == null or !try b.holds(ty)) {
                            // In the scope around the statement's own.
                            try b.names.append(b.arena, .{ .name = name, .cell = null, .ty = ty });
                            continue;
                        }
                        const cell = try b.newCell(.{ .name = name });
                        try b.scopes.items[b.scopes.items.len - 2].cells.append(b.arena, cell);
                        try b.names.append(b.arena, .{ .name = name, .cell = cell, .ty = ty });
                        try b.give(main, cell, v);
                    } else try b.set(variable_, v, null);
                }
            },
            .assign_add, .assign_add_wrap, .assign_add_sat, .assign_sub, .assign_sub_wrap, .assign_sub_sat, .assign_mul, .assign_mul_wrap, .assign_mul_sat, .assign_div, .assign_mod, .assign_shl, .assign_shl_sat, .assign_shr, .assign_bit_and, .assign_bit_or, .assign_bit_xor => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                _ = try b.value(rhs);
                const x = try b.located(lhs);
                const p = x.place orelse return b.unwind(b.scopes.items.len - 1, .scope, tree.lastToken(node));
                try b.emit(token, .{ .write = .{ .place = p } });
                switch (tree.nodeTag(node)) {
                    .assign_add, .assign_add_wrap, .assign_add_sat => {},
                    // It may be another item that goes.
                    else => if (b.lengthOf(lhs)) try b.emit(token, .{ .spoil = .{ .of = p, .harm = .unsure, .inside = true } }),
                }
            },
            else => _ = try b.value(node),
        }
        try b.outlive();
        try b.unwind(b.scopes.items.len - 1, .scope, tree.lastToken(node));
    }

    fn variable(b: *Builder, decl: Ast.full.VarDecl) Allocator.Error!void {
        const tree = b.tree;
        const token = decl.ast.mut_token + 1;
        const name = tree.tokenSlice(token);
        const init = decl.ast.init_node.unwrap() orelse return;
        if (tree.nodeTag(init) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(init)), "undefined")) {
            const ty = try b.t.readType(decl.ast.type_node.unwrap() orelse return) orelse return;
            const cell = (try b.declare(name, ty)).?;
            return b.emit(token, .{ .plain = cell });
        }
        const known = if (b.arenaOf(init) != null) null else b.t.types.get(init);
        try b.open(.{});
        const x = try b.value(init);
        const names = b.names.items.len;
        // Another name of a namespace, such as `std.Target.arm.cpu`: what it
        // declares lives as long as the program.
        const namespace = known == null and x.cell == null and tree.tokenTag(decl.ast.mut_token) == .keyword_const and
            (tree.nodeTag(init) == .field_access or tree.nodeTag(init) == .identifier);
        // So does what a type declares, whose name starts with a capital.
        const type_ = tree.tokenTag(decl.ast.mut_token) == .keyword_const and decl.ast.type_node == .none and std.ascii.isUpper(name[0]);
        const cell = if (namespace or type_) null else try b.newCell(.{ .name = name });
        try b.give(token, cell, x);
        try b.outlive();
        try b.unwind(b.scopes.items.len - 1, .scope, tree.lastToken(init));
        _ = b.scopes.pop();
        b.names.shrinkRetainingCapacity(names);
        if (cell) |c| try b.scopes.items[b.scopes.items.len - 1].cells.append(b.arena, c);
        const ty = if (decl.ast.type_node.unwrap()) |type_node| try b.t.readType(type_node) orelse known orelse x.ty else x.ty;
        const fixed = tree.tokenTag(decl.ast.mut_token) == .keyword_const and translate.isAllocator(ty);
        const allocator: ownership.Origin = if (hasFallback(ty)) fallback: {
            var buffer: [1]Node.Index = undefined;
            const full = tree.fullCall(&buffer, init) orelse break :fallback .none;
            break :fallback if (full.ast.params.len == 0) .none else b.allocatorOf(full.ast.params[full.ast.params.len - 1]);
        } else if (!fixed) .none else switch (b.allocatorOf(init)) {
            .none => originNamed(name),
            else => |known_| known_,
        };
        try b.names.append(b.arena, .{ .name = name, .cell = cell, .ty = ty, .allocator = allocator, .changes = tree.tokenTag(decl.ast.mut_token) == .keyword_var });
    }

    fn assigned(b: *Builder, lhs: Node.Index, rhs: Node.Index) Allocator.Error!void {
        const tree = b.tree;
        // What it held stays gone, as after `free(self.buf)` in a `deinit`.
        if (tree.nodeTag(rhs) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(rhs)), "undefined")) {
            const to = try b.located(lhs);
            if (to.place) |p| try b.emit(tree.firstToken(lhs), .{ .spoil = .{ .of = p, .harm = .ended, .inside = false } });
            return;
        }
        // `buf = buf[n..]` leaves what is before `n` alone.
        if (tree.fullSlice(rhs)) |full| {
            const same = std.mem.eql(u8, translate.nodeText(tree, lhs), translate.nodeText(tree, full.ast.sliced));
            if (same and b.whole(rhs) == rhs) b.advances = rhs;
        }
        const x = try b.value(rhs);
        try b.set(lhs, x, rhs);
        if (!b.lengthOf(lhs)) return;
        const harm: ownership.Harm = effects.shrinks(tree, lhs, rhs) orelse return;
        const to = try b.located(lhs);
        if (to.place) |p| try b.emit(tree.firstToken(lhs), .{ .spoil = .{ .of = p, .harm = harm, .inside = true } });
    }

    /// Whether `node` is the `len` of a slice.
    fn lengthOf(b: *Builder, node: Node.Index) bool {
        const tree = b.tree;
        if (tree.nodeTag(node) != .field_access) return false;
        const of, const token = tree.nodeData(node).node_and_token;
        return std.mem.eql(u8, tree.tokenSlice(token), "len") and b.typeOf(of) == .slice;
    }

    /// Writes `x` to the place `lhs`.
    fn set(b: *Builder, lhs: Node.Index, x: Value, value_: ?Node.Index) Allocator.Error!void {
        const tree = b.tree;
        const token = tree.firstToken(lhs);
        if (tree.nodeTag(lhs) == .identifier and std.mem.eql(u8, tree.tokenSlice(token), "_")) return;
        const to = try b.located(lhs);
        if (value_) |node| if (tree.nodeTag(lhs) == .field_access) if (b.fieldOf(lhs)) |field| {
            try b.stored.append(b.arena, .{ .key = field.field.key, .index = field.field.index, .name = field.field.name, .origin = b.allocatorOf(node), .at = tree.tokenStart(token) });
        };
        // A global, say, may keep it for good.
        const p = to.place orelse return if (x.cell) |c| b.emit(token, .{ .lose = c });
        if (!p.deref and p.path.len == 0 and try b.holds(to.ty)) return b.give(token, p.cell, x);
        try b.emit(token, .{ .write = .{ .place = p } });
        if (x.cell) |from| try b.emit(token, .{ .store = .{ .to = p.cell, .from = from, .leaf = try b.isLeaf(x.ty) } });
    }

    fn returned(b: *Builder, node: Node.Index) Allocator.Error!void {
        const tree = b.tree;
        const token = tree.firstToken(node);
        const operand = tree.nodeData(node).opt_node.unwrap() orelse {
            try b.unwind(0, .@"return", token);
            try b.emit(token, .{ .leave = .{ .value = null } });
            b.here = null;
            return;
        };
        const x = try b.value(operand);
        if (b.here == null) return;
        const errors = b.t.return_type == .error_union;
        const outcome: Outcome = if (!errors) .value else if (x.ty == .error_set) .failure else b.outcomeOf(operand);
        if (outcome == .failure) return b.fail(token);
        // No scope ends it, so what it is stays alive until the end.
        const result: ?Cell = if (x.cell != null) try b.newCell(.{ .name = try b.text(operand), .temporary = true }) else null;
        try b.give(token, result, x);
        if (outcome == .either and x.ty == .error_union) {
            const ok = try b.fork();
            b.here = try b.fork();
            // Also for the call it came from.
            if (result) |c| try b.emit(token, .{ .absent = c });
            try b.fail(token);
            b.here = ok;
            if (result) |c| try b.emit(token, .{ .present = c });
        }
        try b.unwind(0, .@"return", token);
        try b.emit(token, .{ .leave = .{ .value = result, .by_value = try b.deinitOf(x.ty) != null } });
        b.here = null;
    }

    /// What the value of an expression is, whose type may be an error.
    /// Provisional names.
    const Outcome = enum {
        /// It has none, as `return` and `unreachable`.
        none,
        value,
        failure,
        either,

        fn both(x: Outcome, y: Outcome) Outcome {
            if (x == .none or x == y) return y;
            return if (y == .none) x else .either;
        }

        fn of(ty: Type) Outcome {
            return switch (ty) {
                .error_set => .failure,
                .error_union, .unknown, .void => .either,
                else => .value,
            };
        }
    };

    fn elementOf(b: *Builder, node: Node.Index) ?Type {
        return switch (b.typeOf(node)) {
            .slice => |s| s.elem.*,
            .array => |a| a.elem.*,
            else => null,
        };
    }

    /// What `node` is over all its arms: `switch (x) { .a => .{ .n = 1 },
    /// .b => unreachable }` is no error. Provisional name.
    fn outcomeOf(b: *Builder, node: Node.Index) Outcome {
        const tree = b.tree;
        return switch (tree.nodeTag(node)) {
            .grouped_expression => b.outcomeOf(tree.nodeData(node).node_and_token[0]),
            .@"if", .if_simple => arms: {
                const full = tree.fullIf(node).?;
                const other = if (full.ast.else_expr.unwrap()) |x| b.outcomeOf(x) else .value;
                break :arms b.outcomeOf(full.ast.then_expr).both(other);
            },
            .@"switch", .switch_comma => arms: {
                var all: Outcome = .none;
                for (tree.fullSwitch(node).?.ast.cases) |case| all = all.both(b.outcomeOf(tree.fullSwitchCase(case).?.ast.target_expr));
                break :arms all;
            },
            .@"return", .@"break", .@"continue", .unreachable_literal => .none,
            .error_value => .failure,
            .@"try", .struct_init_one, .struct_init_one_comma, .struct_init_dot_two, .struct_init_dot_two_comma, .struct_init_dot, .struct_init_dot_comma, .struct_init, .struct_init_comma => .value,
            // The type that the translation records for an arm is the result's.
            .number_literal, .char_literal, .string_literal, .address_of, .bool_and, .bool_or, .bool_not => .value,
            .add, .add_wrap, .add_sat, .sub, .sub_wrap, .sub_sat, .mul, .mul_wrap, .mul_sat, .div, .mod => .value,
            .slice, .slice_open, .slice_sentinel => .value,
            .array_access => if (b.elementOf(tree.nodeData(node).node_and_node[0])) |ty| Outcome.of(ty) else .either,
            .identifier => if (b.named(tree.tokenSlice(tree.nodeMainToken(node)))) |x| Outcome.of(x.ty) else .either,
            .field_access => if (b.typeOf(tree.nodeData(node).node_and_token[0]) == .slice) .value else Outcome.of(b.typeOf(node)),
            else => Outcome.of(b.typeOf(node)),
        };
    }

    fn jumped(b: *Builder, node: Node.Index) Allocator.Error!void {
        const tree = b.tree;
        const token = tree.firstToken(node);
        const label, const operand = tree.nodeData(node).opt_token_and_opt_node;
        const again = tree.nodeTag(node) == .@"continue";
        const x: ?Value = if (operand.unwrap()) |o| try b.value(o) else null;
        if (b.here == null) return;
        var i = b.scopes.items.len;
        const target = while (i > 0) {
            i -= 1;
            const scope = b.scopes.items[i];
            if (label.unwrap()) |l| {
                if (scope.label != null and std.mem.eql(u8, scope.label.?, tree.tokenSlice(l))) break scope;
            } else if (scope.loop) break scope;
        } else {
            b.here = null;
            return;
        };
        if (if (again) target.tested else target.result) |to| try b.give(token, to, x orelse plain(.void));
        try b.unwind(i + 1, .jump, token);
        const to = if (!again) target.after.? else b.prongOf(target, operand.unwrap()) orelse target.again.?;
        try b.jump(to);
    }

    /// Where the prong starts that a `continue` with the value `operand`
    /// goes to, if the source says which one: the states of a machine that
    /// name the next one would otherwise all follow each other.
    fn prongOf(b: *Builder, scope: Scope, operand: ?Node.Index) ?u32 {
        const tree = b.tree;
        const value_ = operand orelse return null;
        switch (tree.nodeTag(value_)) {
            .enum_literal, .number_literal, .char_literal => {},
            else => return null,
        }
        var default: ?u32 = null;
        for (scope.prongs, scope.starts) |prong, start| {
            const case = tree.fullSwitchCase(prong).?;
            if (case.ast.values.len == 0) default = start;
            for (case.ast.values) |item| {
                // Another spelling may be the same value.
                if (tree.nodeTag(item) != tree.nodeTag(value_)) return null;
                if (std.mem.eql(u8, translate.nodeText(tree, item), translate.nodeText(tree, value_))) return start;
            }
        }
        return default;
    }
};
