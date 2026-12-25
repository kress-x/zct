//@ check
//! What a function that takes a value out of a field hands to its caller
//! (ownership spec, "Values taken out of a field").

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

const Node = struct { value: u32, next: ?*Node = null };

/// It has no `deinit`, so nothing says that it owns the nodes.
const Iterator = struct {
    current: ?*Node,

    fn next(it: *Iterator) ?*Node {
        const node = it.current orelse return null;
        it.current = node.next;
        return node;
    }
};

/// Spec scenario "Iterator".
fn sum(first: *Node) u32 {
    var it: Iterator = .{ .current = first };
    var total: u32 = 0;
    while (it.next()) |node| total +|= node.value;
    return total;
}

const Slot = struct {
    data: ?[]u8 = null,

    fn take(s: *Slot) ?[]u8 {
        const data = s.data;
        s.data = null;
        return data;
    }

    fn deinit(s: *Slot, gpa: Allocator) void {
        if (s.data) |data| gpa.free(data);
    }
};

/// Spec scenario "Field that its `deinit` frees".
fn dropped(slot: *Slot) usize {
    // expect: 49:5: error: leak: 'data' is not freed before this return
    // expect: 48:18: note: 'data' is allocated here
    const data = slot.take() orelse return 0;
    return data.len;
}

fn freed(gpa: Allocator, slot: *Slot) usize {
    const data = slot.take() orelse return 0;
    defer gpa.free(data);
    return data.len;
}

const Holder = struct {
    data: []u8,

    fn swap(h: *Holder, data: []u8) []u8 {
        const old = h.data;
        h.data = data;
        return old;
    }
};

/// Spec scenario "What the caller put there".
fn swapped(gpa: Allocator) !usize {
    // expect: 77:5: error: leak: '.{ .data = try gpa.alloc(u8, 1) }.data' is not freed before this return
    // expect: 72:36: note: '.{ .data = try gpa.alloc(u8, 1) }.data' is allocated here
    var h: Holder = .{ .data = try gpa.alloc(u8, 1) };
    errdefer gpa.free(h.data);
    const new = try gpa.alloc(u8, 2);
    const old = h.swap(new);
    defer gpa.free(new);
    return old.len;
}

fn swappedAndFreed(gpa: Allocator) !usize {
    var h: Holder = .{ .data = try gpa.alloc(u8, 1) };
    errdefer gpa.free(h.data);
    const new = try gpa.alloc(u8, 2);
    defer gpa.free(new);
    const old = h.swap(new);
    defer gpa.free(old);
    return old.len;
}

const nothing: ArrayList(u8) = .empty;

/// Spec scenario "Address of a constant".
fn listOr(list: ?*const ArrayList(u8)) *const ArrayList(u8) {
    return list orelse &nothing;
}

fn emptyOr(list: ?*const ArrayList(u8)) *const ArrayList(u8) {
    return list orelse &.empty;
}

/// Spec scenario "Slice that a list takes over".
fn reopened(gpa: Allocator, text: []u8) !usize {
    var list: ArrayList(u8) = .fromOwnedSlice(text);
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    return list.items.len;
}

fn joined(gpa: Allocator) !usize {
    const text = try gpa.dupe(u8, "x");
    var list: ArrayList(u8) = .fromOwnedSlice(text);
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    return list.items.len;
}

fn joinedAndDropped(gpa: Allocator) !usize {
    // expect: 122:5: error: leak: 'list' is not deinitialized before this return
    // expect: 121:33: note: 'list' is made here
    const text = try gpa.dupe(u8, "x");
    const list: ArrayList(u8) = .fromOwnedSlice(text);
    return list.items.len;
}

/// Spec scenario "Slice of a list in an arena".
fn inArena(gpa: Allocator) !usize {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    defer out.deinit();
    try out.writer.writeAll("x");
    const text = try out.toOwnedSlice();
    return text.len;
}

fn outOfArena(gpa: Allocator) !usize {
    // expect: 143:5: error: leak: 'text' is not freed before this return
    // expect: 142:22: note: 'text' is allocated here
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try out.writer.writeAll("x");
    const text = try out.toOwnedSlice();
    return text.len;
}

test "values taken out of fields" {
    const gpa = std.testing.allocator;
    var last: Node = .{ .value = 2 };
    var first: Node = .{ .value = 1, .next = &last };
    try std.testing.expectEqual(3, sum(&first));
    var slot: Slot = .{ .data = try gpa.alloc(u8, 3) };
    defer slot.deinit(gpa);
    try std.testing.expectEqual(3, freed(gpa, &slot));
    try std.testing.expectEqual(1, try swappedAndFreed(gpa));
    try std.testing.expectEqual(0, listOr(null).items.len);
    try std.testing.expectEqual(0, emptyOr(null).items.len);
    try std.testing.expectEqual(2, try joined(gpa));
    try std.testing.expectEqual(1, try inArena(gpa));
    _ = &.{ &dropped, &swapped, &reopened, &joinedAndDropped, &outOfArena };
}
// expect: 103:31: note: '.fromOwnedSlice' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 129:41: note: '.init' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 130:11: note: 'out.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 131:9: note: 'out.writer.writeAll' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 132:22: note: 'out.toOwnedSlice' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 103:31: note: '.fromOwnedSlice' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 129:41: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 132:22: note: 'out.toOwnedSlice' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
