//! Memory that goes into containers and structs: what they hold is theirs,
//! and each round of a loop makes its own.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const Inner = std.AutoArrayHashMapUnmanaged(u32, std.ArrayList(u8));
fn nested(gpa: Allocator, m: *std.AutoArrayHashMapUnmanaged(u32, Inner)) void {
    for (m.values()) |*inner| {
        for (inner.values()) |*l| l.deinit(gpa);
        inner.deinit(gpa);
    }
    m.deinit(gpa);
}

fn lists(gpa: Allocator, ls: *std.ArrayList(std.ArrayList(u8))) void {
    for (ls.items) |*l| l.deinit(gpa);
    ls.deinit(gpa);
}

const Sym = union(enum) {
    define: []u8,
    undefine,
    fn deinit(s: *Sym, gpa: Allocator) void {
        switch (s.*) {
            .define => |v| gpa.free(v),
            .undefine => {},
        }
    }
};
const Options = struct {
    gpa: Allocator,
    symbols: std.StringArrayHashMapUnmanaged(Sym) = .empty,
    fn define(self: *Options, key: []const u8, value: []const u8) !void {
        const k = try self.gpa.dupe(u8, key);
        errdefer self.gpa.free(k);
        const v = try self.gpa.dupe(u8, value);
        errdefer self.gpa.free(v);
        try self.symbols.put(self.gpa, k, .{ .define = v });
    }
};
const Pragma = struct { n: u8 };
const Pack = struct {
    pragma: Pragma,
    stack: u8 = 0,
};
fn intrusive(gpa: Allocator) !*Pragma {
    const p = try gpa.create(Pack);
    p.* = .{ .pragma = .{ .n = 1 } };
    return &p.pragma;
}

const Parser = struct {
    state: State,
    left: u8,

    const State = struct { arena: Allocator };

    fn may(p: *Parser) !bool {
        if (p.left == 0) return error.No;
        p.left -= 1;
        return p.left > 0;
    }

    fn attrs(p: *Parser) ![]u8 {
        var list: std.ArrayList(u8) = .empty;
        while (try p.may()) {
            try list.append(p.state.arena, 3);
        }
        return list.toOwnedSlice(p.state.arena);
    }
};
const Object = struct { kind: u8, data: []u8 };
const Lru = struct { data: u64, node: std.DoublyLinkedList.Node };
const Entry = struct { object: Object, lru_node: *Lru };
const Cache = struct {
    map: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
    nodes: std.DoublyLinkedList = .{},
    fn put(c: *Cache, gpa: Allocator, k: u64, object: Object) !void {
        const lru_node = try gpa.create(Lru);
        errdefer gpa.destroy(lru_node);
        lru_node.data = k;
        const e = try c.map.getOrPut(gpa, k);
        e.value_ptr.* = .{ .object = object, .lru_node = lru_node };
        c.nodes.append(&lru_node.node);
    }

    fn read(c: *Cache, gpa: Allocator, k: u64) !Object {
        const data = try gpa.alloc(u8, 3);
        errdefer gpa.free(data);
        const o: Object = .{ .kind = 1, .data = data };
        try c.put(gpa, k, o);
        return o;
    }

    fn chain(c: *Cache, gpa: Allocator, first: Object, n: usize) ![]const u8 {
        var base = first.data;
        for (0..n) |i| {
            const data = try gpa.alloc(u8, 3);
            errdefer gpa.free(data);
            if (base.len == 7) return error.No;
            try c.put(gpa, i, .{ .kind = first.kind, .data = data });
            base = data;
        }
        return base;
    }

    fn use(c: *Cache, gpa: Allocator) !u8 {
        const o = try c.read(gpa, 1);
        return o.kind;
    }

    fn useChain(c: *Cache, gpa: Allocator) !usize {
        const o = try c.read(gpa, 1);
        const p = try c.chain(gpa, o, 3);
        return p.len;
    }
};
fn all(gpa: Allocator, names: []const []const u8) !std.ArrayList([]u8) {
    var list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (list.items) |x| gpa.free(x);
        list.deinit(gpa);
    }
    for (names) |n| {
        const d = try gpa.dupe(u8, n);
        errdefer gpa.free(d);
        try list.append(gpa, d);
    }
    return list;
}

fn allBad(gpa: Allocator, names: []const []const u8) !std.ArrayList([]u8) {
    // expect: 142:9: error: leak: 'd' is not freed if this fails
    // expect: 141:23: note: 'd' is allocated here
    // expect: 143:9: error: 'd' is freed while 'list' still borrows from it
    // expect: 142:13: note: borrowed here
    // expect: 145:12: note: 'list' is used later here
    var list: std.ArrayList([]u8) = .empty;
    errdefer list.deinit(gpa);
    for (names) |n| {
        const d = try gpa.dupe(u8, n);
        try list.append(gpa, d);
        gpa.free(d);
    }
    return list;
}

test "stored memory" {
    const gpa = std.testing.allocator;
    var m: std.AutoArrayHashMapUnmanaged(u32, Inner) = .empty;
    try m.put(gpa, 1, .empty);
    nested(gpa, &m);
    var ls: std.ArrayList(std.ArrayList(u8)) = .empty;
    try ls.append(gpa, .empty);
    lists(gpa, &ls);

    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    var options: Options = .{ .gpa = arena };
    try options.define("a", "b");
    var parser: Parser = .{ .state = .{ .arena = arena }, .left = 3 };
    try std.testing.expect((try parser.attrs()).len == 2);
    try std.testing.expect((try intrusive(arena)).n == 1);
    var cache: Cache = .{};
    try std.testing.expect(try cache.use(arena) == 1);
    try std.testing.expect(try cache.useChain(arena) == 3);
    var list = try all(gpa, &.{ "a", "b" });
    defer list.deinit(gpa);
    for (list.items) |x| gpa.free(x);
    // It frees what the list still has.
    _ = &allBad;
}
// expect: 8:10: note: 'm.values' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 9:14: note: 'inner.values' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 10:9: note: 'inner.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 12:5: note: 'm.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 38:13: note: 'self.symbols.put' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 82:23: note: 'c.map.getOrPut' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 84:9: note: 'c.nodes.append' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 8:10: note: 'm.values' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 38:13: note: 'self.symbols.put' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 82:23: note: 'c.map.getOrPut' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
