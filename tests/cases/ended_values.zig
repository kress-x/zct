// options: --doubts note
//@ check
//! What is left of a value after its `deinit` (ownership spec, "What a
//! `deinit` leaves").

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

const Keeps = struct {
    gpa: Allocator,
    data: []u8,
    label: []const u8,

    fn deinit(k: *Keeps) void {
        k.gpa.free(k.data);
    }
};

const Clears = struct {
    gpa: Allocator,
    data: []u8,

    fn deinit(c: *Clears) void {
        c.gpa.free(c.data);
        c.* = undefined;
    }
};

/// Spec scenario "Allocator read after the `deinit`".
fn destroyed(k: *Keeps) void {
    k.deinit();
    k.gpa.destroy(k);
}

/// Spec scenario "Value that the `deinit` overwrites".
fn destroyedCleared(c: *Clears) void {
    // expect: 41:5: error: use after free: 'c.gpa' is already deinitialized
    // expect: 40:5: note: 'c' is deinitialized here
    c.deinit();
    c.gpa.destroy(c);
}

/// Spec scenario "Memory that the `deinit` frees".
fn readData(k: *Keeps) usize {
    // expect: 53:5: error: 'k' is deinitialized while 'data' still borrows from it
    // expect: 52:18: note: borrowed here
    // expect: 54:12: note: 'data' is used later here
    // expect: 60:5: note: 'k' is deinitialized while 'label' may still borrow from it
    // expect: 59:19: note: borrowed here
    // expect: 61:12: note: 'label' is used later here
    const data = k.data;
    k.deinit();
    return data.len;
}

/// Spec scenario "Memory that the `deinit` leaves".
fn readLabel(k: *Keeps) usize {
    const label = k.label;
    k.deinit();
    return label.len;
}

/// The library's `deinit` overwrites what it ends.
fn capacityAfter(gpa: Allocator) !usize {
    // expect: 71:12: error: use after free: 'list' is already deinitialized
    // expect: 70:5: note: 'list' is deinitialized here
    var list: ArrayList(u8) = .empty;
    try list.append(gpa, 1);
    list.deinit(gpa);
    return list.capacity;
}

/// Spec scenario "Arena that another value goes on with".
const Tree = struct {
    arena: std.heap.ArenaAllocator.State,
    name: []const u8,

    fn init(gpa: Allocator, name: []const u8) !Tree {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const copy = try arena.allocator().dupe(u8, name);
        return .{ .arena = arena.state, .name = copy };
    }

    fn deinit(t: *Tree, gpa: Allocator) void {
        t.arena.promote(gpa).deinit();
    }
};

fn tree(gpa: Allocator) !usize {
    var t: Tree = try .init(gpa, "x");
    defer t.deinit(gpa);
    return t.name.len;
}

fn treeDropped(gpa: Allocator) !usize {
    // expect: 101:5: error: leak: 't' is not deinitialized before this return
    // expect: 100:25: note: 't' is made here
    const t: Tree = try .init(gpa, "x");
    return t.name.len;
}

test "what a deinit leaves" {
    const gpa = std.testing.allocator;
    const k = try gpa.create(Keeps);
    k.* = .{ .gpa = gpa, .data = try gpa.alloc(u8, 1), .label = "x" };
    destroyed(k);
    var other: Keeps = .{ .gpa = gpa, .data = try gpa.alloc(u8, 1), .label = "x" };
    try std.testing.expectEqual(1, readLabel(&other));
    try std.testing.expectEqual(1, try tree(gpa));
    _ = &.{ &destroyedCleared, &readData, &capacityAfter, &treeDropped };
}
// expect: 87:9: note: 't.arena.promote' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 87:9: note: 't.arena.promote' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
