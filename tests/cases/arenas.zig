//@ check
//! Arenas: what an arena's allocator makes needs no `free` and borrows from
//! the arena, whose `deinit` ends it (ownership spec, "Arenas are
//! regions").
const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

/// Spec scenario "Arena allocation without free".
fn withoutFree(gpa: Allocator, n: usize) !usize {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const buf = try arena.allocator().alloc(u8, n);
    return if (buf.len == 0) 0 else buf[0];
}

/// Spec scenario "Use after arena deinit".
fn afterDeinit(gpa: Allocator) !u8 {
    // expect: 32:12: error: use after free: 'buf' is already deinitialized
    // expect: 31:5: note: 'arena' is deinitialized here
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const buf = arena.allocator().alloc(u8, 1) catch |err| {
        arena.deinit();
        return err;
    };
    if (buf.len == 0) {
        arena.deinit();
        return 0;
    }
    buf[0] = 1;
    arena.deinit();
    return buf[0];
}

/// Also by another name of the allocator, for each way to allocate, ...
fn named(gpa: Allocator) !usize {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const a = state.allocator();
    var list: ArrayList(u32) = .empty;
    try list.append(a, 1);
    const p = try a.create(u32);
    p.* = 2;
    const copy = try a.dupe(u8, "abc");
    return list.items.len +| copy.len;
}

fn listAfterDeinit(gpa: Allocator) !usize {
    // expect: 56:12: error: use after free: 'list.items' is already deinitialized
    // expect: 55:5: note: 'state' is deinitialized here
    var state: std.heap.ArenaAllocator = .init(gpa);
    errdefer state.deinit();
    var list: ArrayList(u32) = .empty;
    try list.append(state.allocator(), 1);
    state.deinit();
    return list.items.len;
}

/// ... and for a parameter that is named for one.
fn parameter(arena: Allocator) ![]u8 {
    _ = try arena.alloc(u8, 1);
    return arena.alloc(u8, 2);
}

fn general(gpa: Allocator) !void {
    // expect: 68:28: error: leak: 'gpa.alloc(u8, 1)' is not freed before it goes out of scope
    // expect: 68:13: note: 'gpa.alloc(u8, 1)' is allocated here
    _ = try gpa.alloc(u8, 1);
}

/// What it made does not outlive the function that ends it.
fn escapes(gpa: Allocator) ![]u8 {
    // expect: 77:5: error: use after free: 'arena.allocator().dupe(u8, "abc")' is already deinitialized
    // expect: 76:11: note: 'arena' is deinitialized here
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return arena.allocator().dupe(u8, "abc");
}

/// The arena itself is a resource.
fn arenaLeaks(gpa: Allocator) !usize {
    // expect: 87:54: error: leak: 'arena' is not deinitialized before this return
    // expect: 86:42: note: 'arena' is made here
    // expect: 88:5: error: leak: 'arena' is not deinitialized before this return
    // expect: 86:42: note: 'arena' is made here
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const buf = arena.allocator().alloc(u8, 1) catch return 0;
    return if (buf.len == 0) 0 else buf[0];
}

/// A struct may own the arena that its other fields come from.
const Tree = struct {
    arena: std.heap.ArenaAllocator,
    names: []const []const u8,

    fn init(gpa: Allocator) !Tree {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const names = try arena.allocator().alloc([]const u8, 1);
        if (names.len > 0) names[0] = "a";
        return .{ .arena = arena, .names = names };
    }

    fn deinit(t: *Tree) void {
        t.arena.deinit();
    }
};

fn tree(gpa: Allocator) !usize {
    var t: Tree = try .init(gpa);
    defer t.deinit();
    return t.names.len;
}

fn treeGone(gpa: Allocator) !usize {
    // expect: 121:5: error: 't' is deinitialized while 'names' still borrows from it
    // expect: 120:19: note: borrowed here
    // expect: 122:39: note: 'names' is used later here
    var t: Tree = try .init(gpa);
    const names = t.names;
    t.deinit();
    return if (names.len == 0) 0 else names[0].len;
}

/// A `FixedBufferAllocator` is one over the buffer it gets.
fn fixed() !usize {
    var buffer: [16]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buffer);
    const buf = try fba.allocator().alloc(u8, 4);
    return if (buf.len == 0) 0 else buf[0];
}

test "arenas" {
    const gpa = std.testing.allocator;
    _ = try withoutFree(gpa, 3);
    _ = try named(gpa);
    _ = try tree(gpa);
    _ = try fixed();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = try parameter(arena.allocator());
    // The others leak or use memory that is gone.
    _ = &.{ &afterDeinit, &listAfterDeinit, &general, &escapes, &arenaLeaks, &treeGone };
}
// expect: 128:46: note: '.init' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 129:21: note: 'fba.allocator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 128:46: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
