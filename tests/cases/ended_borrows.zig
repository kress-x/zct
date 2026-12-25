// options: --doubts error
//! What ends a borrow (ownership spec, "What ends a borrow", "Doubts",
//! "Functions that are not checked", "Owners named by a tag" and "Copied
//! handles"). Doubts are errors that say `may` here, so that each has its
//! place.
//@ check
const std = @import("std");
const arguments = @import("lib/arguments.zig");
const unread = @import("lib/unread.zig");
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;

const Item = struct { id: u32 = 0, tag: u8 = 0 };
const Items = std.ArrayList(Item);
const Map = std.AutoHashMapUnmanaged(u32, u32);

// Errors: what the pointer points at is gone.

/// Spec scenario "List that grows".
fn grows(gpa: Allocator, list: *Items) !void {
    // expect: 24:9: error: 'list' changes while 'p' still borrows from it
    if (list.items.len == 0) return;
    const p = &list.items[0];
    try list.append(gpa, .{});
    p.id = 5;
}

/// Spec scenario "Item removed".
fn itemRemoved(list: *Items) u32 {
    // expect: 33:9: error: 'list' changes while 'first' still borrows from it
    if (list.items.len == 0) return 0;
    const first = &list.items[0];
    _ = list.orderedRemove(0);
    return first.id;
}

/// Spec scenario "Map value removed".
fn valueRemoved(map: *Map) u32 {
    // expect: 41:9: error: 'map' changes while 'p' still borrows from it
    const p = map.getPtr(1) orelse return 0;
    _ = map.remove(1);
    return p.*;
}

/// Spec scenario "Reader that goes on".
fn readsOn(r: *Reader) !u8 {
    // expect: 49:13: error: 'r' changes while 'a' still borrows from it
    const a = try r.take(4);
    _ = try r.take(4);
    if (a.len == 0) return 0;
    return a[0];
}

/// Spec scenario "Buffer filled twice".
fn filledTwice(buf: []u8, x: u32, y: u32) !usize {
    // expect: 58:19: error: 'buf' changes while 'a' still borrows from it
    const a = try std.fmt.bufPrint(buf, "{d}", .{x});
    const b = try std.fmt.bufPrint(buf, "{d}", .{y});
    return if (a.len == 0) b.len else a[0];
}

const Chunk = struct { bytes: [4]u8 = @splat(0), used: u8 = 0 };
const Stream = struct {
    chunk: ?Chunk = null,
    pool: Items = .empty,
    n: u32 = 0,
    full: bool = false,

    fn drop(self: *Stream) void {
        self.chunk = null;
    }

    fn fill(self: *Stream) void {
        self.full = true;
    }
};

/// Spec scenario "Payload of an optional".
fn payload(self: *Stream) u8 {
    // expect: 83:5: error: 'self' changes while 'c' still borrows from it
    if (self.chunk == null) return 0;
    const c = &self.chunk.?;
    self.drop();
    return c.used;
}

// Nothing: what the pointer points at is still there.

/// Spec scenario "Another field".
fn anotherField(self: *Stream) usize {
    const pool = &self.pool;
    self.fill();
    return pool.items.len;
}

/// Spec scenario "Same place through another name".
fn samePlace(self: *Stream) u32 {
    const p = &self.n;
    self.n = 4;
    return p.*;
}

/// Spec scenario "Pointer to the container".
fn container(gpa: Allocator, self: *Stream) !usize {
    const l = &self.pool;
    try self.pool.append(gpa, .{});
    return l.items.len;
}

/// Growing the capacity first is what keeps a pointer right.
fn withinCapacity(gpa: Allocator, list: *Items) !u32 {
    try list.ensureUnusedCapacity(gpa, 2);
    list.appendAssumeCapacity(.{});
    if (list.items.len == 0) return 0;
    const p = &list.items[0];
    list.appendAssumeCapacity(.{});
    return p.id;
}

/// A value that `get` copied is no part of the map.
fn copied(map: *Map) u32 {
    const v = map.get(1) orelse return 0;
    _ = map.remove(1);
    return v;
}

/// Spec scenario "Allocator kept in the object".
const Parser = struct {
    gpa: Allocator,
    bytes: []u8,

    fn deinit(self: *Parser) void {
        self.gpa.free(self.bytes);
    }

    fn destroy(self: *Parser) void {
        const gpa = self.gpa;
        self.deinit();
        gpa.destroy(self);
    }
};

// Doubts: zct cannot tell.

/// Spec scenario "Function without source".
fn withoutSource(list: *Items, visit: *const fn (*Items) void) usize {
    // expect: 149:5: error: 'list' may change while 'part' still borrows from it
    const part = list.items[0..];
    visit(list);
    return if (part.len == 0) 0 else part[0].id;
}

/// Spec scenario "Bytes in place".
fn inPlace(line: []u8) u8 {
    // expect: 158:5: error: 'line' may change through 'line[0..4]' while 'key' still borrows from it
    if (line.len < 8) return 0;
    const key = line[0..4];
    @memmove(line[0..4], line[4..8]);
    return key[0];
}

extern fn successor(item: *Item) *Item;

/// What a function without source returns may point into its argument, if
/// their types allow it.
fn mayGiveBack(gpa: Allocator) !u32 {
    // expect: 171:5: error: 'p' is destroyed while 'q' may still borrow from it
    const p = try gpa.create(Item);
    p.* = .{};
    const q = successor(p);
    gpa.destroy(p);
    return q.id;
}

fn mayGiveBackOfArena(gpa: Allocator) !u32 {
    // expect: 183:12: error: use after free: 'q' may be already deinitialized
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const p = try arena.allocator().create(Item);
    p.* = .{};
    const q = successor(p);
    arena.deinit();
    return q.id;
}

/// Spec scenario "Doubt settled".
fn settled(list: *Items, sort: *const fn (*Items) void) usize {
    const part = list.items[0..];
    //@ ignore borrow "sort() moves nothing here"
    sort(list);
    return if (part.len == 0) 0 else part[0].id;
}

// Functions that are not checked.

/// Spec scenario "Reader of a slice".
fn onlyRead(buf: []u8) usize {
    const part = buf[0..];
    const n = unread.sum(buf);
    return if (part.len == 0) n else part[0];
}

/// Spec scenario "Function that frees".
fn frees(gpa: Allocator, list: *std.ArrayList(u32)) usize {
    // expect: 207:5: error: 'list' changes while 'part' still borrows from it
    const part = list.items[0..];
    unread.release(gpa, list);
    return if (part.len == 0) 0 else part[0];
}

/// One that writes the elements leaves a doubt.
fn writes(buf: []u8) usize {
    // expect: 215:5: error: 'buf' may change while 'part' still borrows from it
    const part = buf[0..];
    unread.zero(buf);
    return if (part.len == 0) 0 else part[0];
}

// Owners named by a tag.

const Buffer = struct { kind: enum { heap, borrowed }, data: []u8 };

/// Spec scenario "Tag that says who owns it".
fn byTag(gpa: Allocator, buffer: *Buffer) void {
    // expect: 224:4: error: 'byTag' uses up 'buffer.data' on some paths only, so its caller may not know who owns it
    switch (buffer.kind) {
        .heap => gpa.free(buffer.data),
        .borrowed => {},
    }
}

/// Spec scenario "Other condition": what the caller knows about `done` is
/// not known here, so this is a doubt too.
fn byOther(gpa: Allocator, buf: []u8, done: bool) void {
    // expect: 234:4: error: 'byOther' uses up 'buf' on some paths only, so its caller may not know who owns it
    if (done) gpa.free(buf);
}

// What a callee keeps.

/// Spec scenario "Struct that is read".
fn readsStruct(data: []const u8) !unread.Row {
    var reader: Reader = .fixed(data);
    return try unread.readStruct(&reader, unread.Row);
}

/// The names that a directory's iterator gives lie in its buffer.
fn lastName(io: std.Io, dir: std.Io.Dir) !usize {
    // expect: 252:16: error: 'it' changes while 'last' still borrows from it
    var it = dir.iterate();
    var last: []const u8 = "";
    while (try it.next(io)) |entry| last = entry.name;
    return if (last.len == 0) 0 else last[0];
}

/// Spec scenario "Memory that a callee keeps".
fn keepsName(gpa: Allocator, names: *unread.Names) !void {
    const name = try gpa.alloc(u8, 4);
    names.set(name);
}

// Values without a name.

/// Spec scenario "Method of a returned value": it lives as long as the block.
fn rowOf() usize {
    const cells = unread.makeRow().all();
    return if (cells.len == 0) 0 else cells[0];
}

/// Spec scenario "Pointer out of a block".
fn outOfBlock() usize {
    // expect: 275:9: error: 'row' ends while 'blk: { const row = unread.makeRow(); break :blk row.all(); }' still points into it
    const cells = blk: {
        const row = unread.makeRow();
        break :blk row.all();
    };
    return if (cells.len == 0) 0 else cells[0];
}

// Values not handed over yet.

const Part = struct {
    buf: []u8,

    fn init(gpa: Allocator) !Part {
        return .{ .buf = try gpa.alloc(u8, 4) };
    }

    fn deinit(self: *Part, gpa: Allocator) void {
        gpa.free(self.buf);
    }
};
const Whole = struct { part: Part, count: u32 };

/// Spec scenario "Later field fails".
fn laterFails(gpa: Allocator, source: *Reader) !Whole {
    var part: Part = try .init(gpa);
    errdefer part.deinit(gpa);
    return .{ .part = part, .count = try source.takeInt(u32, .little) };
}

/// A field that nothing frees if a later one fails.
fn laterLeaks(gpa: Allocator) !struct { a: []u8, b: []u8 } {
    // expect: 305:47: error: leak: '.{ .a = try gpa.alloc(u8, 4), .b = try gpa.alloc(u8, 4) }.a' is not freed if this fails
    return .{ .a = try gpa.alloc(u8, 4), .b = try gpa.alloc(u8, 4) };
}

/// Spec scenario "Result of a block".
fn ofBlock(gpa: Allocator, some: bool) !usize {
    var part = if (some) blk: {
        var part = try Part.init(gpa);
        errdefer part.deinit(gpa);
        if (part.buf.len == 0) return error.Empty;
        break :blk part;
    } else blk: {
        break :blk try Part.init(gpa);
    };
    defer part.deinit(gpa);
    return part.buf.len;
}

/// Its type has no name, so `deinit` says that it frees each part.
fn pair(gpa: Allocator) !usize {
    // expect: 331:11: error: 'both' may change through 'both.a' while 'both.a.buf.len' still borrows from it
    var both = blk: {
        var a: Part = try .init(gpa);
        errdefer a.deinit(gpa);
        const b: Part = try .init(gpa);
        break :blk .{ .a = a, .b = b };
    };
    defer both.a.deinit(gpa);
    defer both.b.deinit(gpa);
    return both.a.buf.len;
}

/// `iter` has a value whose type zct cannot read, which its `deinit` ends.
fn usesArguments(gpa: Allocator, args: std.process.Args) !void {
    var iter = try arguments.of(gpa, args);
    defer iter.deinit();
    try skips(&iter);
}

fn skips(iter: anytype) !void {
    if (iter.iterator.next() == null) return error.Empty;
}
