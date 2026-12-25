//@ check
//! A container that starts empty in another value needs a `deinit` once
//! something is added to it, wherever that is (ownership spec, "Containers
//! that grow in place").

const std = @import("std");
const Allocator = std.mem.Allocator;

const Scope = struct {
    gpa: Allocator,
    items: std.ArrayList(u32) = .empty,

    fn deinit(s: *Scope) void {
        s.items.deinit(s.gpa);
    }
};

const Set = struct {
    keys: std.AutoArrayHashMapUnmanaged(u32, void) = .empty,

    fn deinit(s: *Set, gpa: Allocator) void {
        s.keys.deinit(gpa);
    }
};

fn grow(s: *Scope) !void {
    try s.items.append(s.gpa, 2);
}

fn twice(s: *Scope, n: u32) error{OutOfMemory}!void {
    if (n > 0) try twice(s, n - 1);
    try grow(s);
}

/// Spec scenario "Field that grows".
fn here(gpa: Allocator) !usize {
    // expect: 41:5: error: leak: 's.items' is not deinitialized before this return
    // expect: 40:9: note: 's.items' is made here
    var s: Scope = .{ .gpa = gpa };
    try s.items.append(gpa, 1);
    return s.items.items.len;
}

/// Spec scenario "Callee that adds to a field".
fn inCallee(gpa: Allocator) !usize {
    // expect: 50:5: error: leak: 's.items' is not deinitialized before this return
    // expect: 49:9: note: 's.items' is made here
    var s: Scope = .{ .gpa = gpa };
    try twice(&s, 3);
    return s.items.items.len;
}

fn onError(gpa: Allocator) !Scope {
    // expect: 58:5: error: leak: 's.items' is not deinitialized if this fails
    // expect: 57:9: note: 's.items' is made here
    var s: Scope = .{ .gpa = gpa };
    try grow(&s);
    try grow(&s);
    return s;
}

fn freedTwice(gpa: Allocator) !void {
    // expect: 68:5: error: double free: 's.items' is already deinitialized
    // expect: 67:5: note: 's.items' is deinitialized here
    var s: Scope = .{ .gpa = gpa };
    try s.items.append(gpa, 1);
    s.items.deinit(gpa);
    s.items.deinit(gpa);
}

/// A field of a container is a part of it.
fn set(gpa: Allocator) !Set {
    var s: Set = .{};
    errdefer s.deinit(gpa);
    try s.keys.entries.setCapacity(gpa, 2);
    try s.keys.put(gpa, 1, {});
    return s;
}

fn right(gpa: Allocator) !usize {
    var s: Scope = .{ .gpa = gpa };
    defer s.deinit();
    try twice(&s, 3);
    try s.items.append(gpa, 1);
    var keys = try set(gpa);
    defer keys.deinit(gpa);
    return s.items.items.len;
}

/// Spec scenario "Field that grows in an arena".
fn inArena(gpa: Allocator) !usize {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var s: Scope = .{ .gpa = arena.allocator() };
    try twice(&s, 3);
    try s.items.append(arena.allocator(), 1);
    return s.items.items.len;
}

const Inner = struct {
    a: []u8,
    b: []u8,

    fn init(gpa: Allocator) !Inner {
        const a = try gpa.alloc(u8, 1);
        errdefer gpa.free(a);
        return .{ .a = a, .b = try gpa.alloc(u8, 1) };
    }

    /// It forgets `b`.
    fn deinit(i: *Inner, gpa: Allocator) void {
        gpa.free(i.a);
    }
};

const Outer = struct {
    inner: Inner,

    fn init(gpa: Allocator) !Outer {
        return .{ .inner = try .init(gpa) };
    }

    fn deinit(o: *Outer, gpa: Allocator) void {
        o.inner.deinit(gpa);
    }
};

/// A `deinit` frees no more than it says, also in another.
fn forgotten(gpa: Allocator) !usize {
    // expect: 134:5: error: leak: 'o.inner.b' is not freed before this return
    // expect: 132:24: note: 'o.inner.b' is allocated here
    var o: Outer = try .init(gpa);
    defer o.deinit(gpa);
    return o.inner.a.len;
}

/// What an arena gets its memory from is no arena's.
fn ofChild(arena: *std.heap.ArenaAllocator) !usize {
    // expect: 142:5: error: leak: 'buf' is not freed before this return
    // expect: 141:21: note: 'buf' is allocated here
    const buf = try arena.child_allocator.alloc(u8, 1);
    return if (buf.len == 0) 0 else buf[0];
}

const Request = struct {
    arena: std.heap.ArenaAllocator,

    /// It is in the arena itself.
    fn destroy(r: *Request) void {
        var arena = r.arena;
        arena.deinit();
    }
};

/// An arena holds an allocator, and is more than that: who copies it out
/// takes it.
fn destroyedTwice(r: *Request) void {
    // expect: 161:5: error: double free: 'r.arena' is already used up
    // expect: 160:5: note: 'r.arena' is used up by this call
    r.destroy();
    r.destroy();
}

test "containers that grow in place" {
    const gpa = std.testing.allocator;
    _ = try right(gpa);
    _ = try inArena(gpa);
    // The others leak or free twice.
    _ = &.{ &here, &inCallee, &onError, &freedTwice, &forgotten, &ofChild, &destroyedTwice };
}
// expect: 22:9: note: 's.keys.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 75:9: note: 's.keys.entries.setCapacity' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 76:9: note: 's.keys.put' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 75:9: note: 's.keys.entries.setCapacity' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 76:9: note: 's.keys.put' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
