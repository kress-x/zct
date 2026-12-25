// options: --doubts error
//@ check
//! What a value is that code only reads, passes on or names (ownership
//! spec, "Values that code reads").

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Spec scenario "Length of a freed slice": a slice keeps its length, and no
/// memory that is gone says it.
fn lengthLeft(gpa: Allocator) !usize {
    const buf = try gpa.alloc(u8, 4);
    gpa.free(buf);
    return buf.len;
}

fn itemLeft(gpa: Allocator) !usize {
    // expect: 21:37: error: use after free: 'buf' is already freed
    const buf = try gpa.alloc(u8, 4);
    gpa.free(buf);
    return if (buf.len == 0) 0 else buf[0];
}

const Tree = struct {
    text: []const u8,

    fn from(t: Tree, i: usize) []const u8 {
        return if (i > t.text.len) "" else t.text[i..];
    }
};
const Module = struct { path: []const u8, tree: Tree };

const Modules = struct {
    gpa: Allocator,
    all: std.StringHashMapUnmanaged(Module) = .empty,

    /// Spec scenario "Method that takes a value": what the text points at
    /// does not lie in the map.
    fn byValue(m: *Modules, one: Module) !u8 {
        const x = m.all.getPtr("a") orelse return 0;
        const tree = &x.tree;
        const name = tree.from(1);
        try m.all.put(m.gpa, one.path, one);
        return if (name.len == 0) 0 else name[0];
    }

    fn inMap(m: *Modules, one: Module) !u8 {
        // expect: 51:13: error: 'm.all' changes while 'tree' still borrows from it
        const x = m.all.getPtr("a") orelse return 0;
        const tree = &x.tree;
        try m.all.put(m.gpa, one.path, one);
        const name = tree.from(1);
        return if (name.len == 0) 0 else name[0];
    }
};

/// Spec scenario "Text that a map got before": nothing leads on from text.
fn ownKey(map: *std.StringHashMapUnmanaged(u32), gpa: Allocator, name: []const u8) !void {
    const own = try gpa.dupe(u8, name);
    errdefer gpa.free(own);
    const e = try map.getOrPut(gpa, own);
    if (e.found_existing) {
        gpa.free(own);
        return;
    }
    e.key_ptr.* = own;
    e.value_ptr.* = 1;
}

fn Table(comptime n: usize) type {
    // expect: 72:12: error: unsupported construct: 'struct'
    return struct {
        const data: [n]u8 = @splat(1);
    };
}

/// Spec scenario "Constant of a local type": it lives as long as the program.
fn constants(comptime n: usize) []const u8 {
    const T = Table(n);
    return &T.data;
}

fn useConstants() usize {
    return constants(3).len;
}

const Corner = struct { node: std.DoublyLinkedList.Node = .{}, x: u32 = 0 };

/// Spec scenario "Node of a list": `@fieldParentPtr` leads from the node to
/// the corner.
fn linked(gpa: Allocator, corners: *std.DoublyLinkedList) !void {
    const n = try gpa.create(Corner);
    n.* = .{};
    corners.prepend(&n.node);
}

fn unlinked(gpa: Allocator) !u32 {
    // expect: 101:5: error: leak: 'n' is not destroyed before this return
    const n = try gpa.create(Corner);
    n.* = .{};
    return n.x;
}

/// Spec scenario "Arm that cannot fail": only the call of `check` can.
fn arms(gpa: Allocator, n: usize) !usize {
    // expect: 108:5: error: leak: 'buf' is not freed before this return
    const buf = try gpa.alloc(u8, n);
    return if (buf.len == 0) 0 else buf[0];
}

fn check(n: usize) !usize {
    return if (n == 3) error.Three else n;
}

fn failingArm(gpa: Allocator, n: usize) !usize {
    // expect: 119:5: error: leak: 'buf' is not freed before this return
    // expect: 119:5: error: leak: 'buf' is not freed if this fails
    const buf = try gpa.alloc(u8, n);
    return if (buf.len == 0) check(n) else buf[0];
}

const Image = struct {
    buf: []u8,

    fn init(gpa: Allocator, n: usize) !Image {
        return .{ .buf = try gpa.alloc(u8, n) };
    }

    fn deinit(i: *Image, gpa: Allocator) void {
        gpa.free(i.buf);
    }

    fn surface(i: Image) Surface {
        return .{ .image = i };
    }
};

const Surface = union(enum) {
    image: Image,
    none,

    /// zct cannot read it.
    fn deinit(s: *Surface, gpa: Allocator) void {
        // expect: 146:24: error: unsupported construct: capture by pointer
        switch (s.*) {
            .image => |*i| i.deinit(gpa),
            .none => {},
        }
    }
};

/// Spec scenario "Result made of an argument".
fn surfaceOf(gpa: Allocator, n: usize) !Surface {
    return (try Image.init(gpa, n)).surface();
}

fn drawn(gpa: Allocator, n: usize) !void {
    const image = try Image.init(gpa, n);
    var s = image.surface();
    s.deinit(gpa);
}

fn dropped(gpa: Allocator, n: usize) !void {
    // expect: 165:42: error: leak: 'Image.init(gpa, n)' is not deinitialized before it goes out of scope
    _ = (try Image.init(gpa, n)).surface();
}

fn PixelsOf(comptime T: type) type {
    return struct {
        buf: []T,

        fn init(gpa: Allocator, n: usize) !PixelsOf(T) {
            return .{ .buf = try gpa.alloc(T, n) };
        }

        fn deinit(p: *PixelsOf(T), gpa: Allocator) void {
            gpa.free(p.buf);
        }

        /// zct cannot read which arm it takes, and each hands `p` on.
        fn pixels(p: PixelsOf(T)) Pixels {
            // expect: 183:28: error: unsupported construct: name 'T'
            return switch (T) {
                u8 => .{ .small = p },
                else => .{ .large = p },
            };
        }
    };
}

const Pixels = union(enum) { small: PixelsOf(u8), large: PixelsOf(u16) };

/// Spec scenario "Result of arms that zct cannot read".
fn pixelsOf(gpa: Allocator, n: usize) !Pixels {
    return (try PixelsOf(u16).init(gpa, n)).pixels();
}

const Names = struct {
    all: std.StringHashMapUnmanaged(u32) = .empty,

    fn deinit(n: *Names, gpa: Allocator) void {
        n.all.deinit(gpa);
        n.* = undefined;
    }
};

const Linter = struct {
    gpa: Allocator,
    names: Names = .{},
    found: std.ArrayList(u32) = .empty,
    map: []u32 = &.{},

    fn init(gpa: Allocator) Linter {
        return .{ .gpa = gpa };
    }

    fn deinit(l: *Linter) void {
        l.found.deinit(l.gpa);
        l.names.deinit(l.gpa);
        if (l.map.len > 0) l.gpa.free(l.map);
        l.* = undefined;
    }
};

/// Spec scenario "Value over an arena": its `deinit` ends no arena.
fn inArena(gpa: Allocator, n: usize) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    for (0..n) |_| {
        var linter: Linter = .init(arena);
        defer linter.deinit();
        try linter.found.append(arena, 1);
    }
}

/// A parameter of a type that zct cannot read, before the type of the result
/// is known.
fn unreadParameter(p: @Vector(4, f32), gpa: Allocator) ![]u8 {
    _ = p;
    return gpa.alloc(u8, 1);
}
