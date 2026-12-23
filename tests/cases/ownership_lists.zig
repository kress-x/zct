//! Resources in linked lists: a loop frees one node after another, and the
//! next node is no part of the one that it frees.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const Node = struct { value: u8, next: ?*Node };
const List = struct {
    first: ?*Node = null,
    len: usize = 0,

    fn deinit(l: *List, gpa: Allocator) void {
        var node = l.first;
        while (node) |n| {
            const next = n.next;
            gpa.destroy(n);
            node = next;
        }
    }
    fn clear(l: *List, gpa: Allocator) void {
        var node = l.first;
        while (node) |n| {
            node = n.next;
            gpa.destroy(n);
        }
        l.first = null;
        l.len = 0;
    }
    fn clearBad(l: *List, gpa: Allocator) usize {
        // expect: 36:30: error: use after free: 'l.first' is already destroyed
        // expect: 34:13: note: 'l.first' is destroyed here
        var node = l.first;
        while (node) |n| {
            node = n.next;
            gpa.destroy(n);
        }
        return if (l.first) |f| f.value else 0;
    }
    fn pop(l: *List, gpa: Allocator) ?u8 {
        const n = l.first orelse return null;
        const v = n.value;
        l.first = n.next;
        gpa.destroy(n);
        return v;
    }
    fn popBad(l: *List, gpa: Allocator) ?u8 {
        // expect: 50:19: error: use after free: 'n.next' is already destroyed
        // expect: 49:9: note: 'n' is destroyed here
        const n = l.first orelse return null;
        gpa.destroy(n);
        l.first = n.next;
        return n.value;
    }
    fn popAll(l: *List, gpa: Allocator) void {
        while (l.first) |n| {
            l.first = n.next;
            gpa.destroy(n);
        }
    }
    fn push(l: *List, gpa: Allocator, v: u8) !void {
        const n = try gpa.create(Node);
        n.* = .{ .value = v, .next = l.first };
        l.first = n;
    }
};
fn destroyTwice(gpa: Allocator, first: ?*Node) void {
    // expect: 73:17: error: use after free: 'first' is already destroyed
    // expect: 71:9: note: 'first' is destroyed here
    var node = first;
    while (node) |n| {
        node = n.next;
        gpa.destroy(n);
    }
    if (first) |f| gpa.destroy(f);
}
fn destroyRec(gpa: Allocator, first: ?*Node) void {
    const n = first orelse return;
    destroyRec(gpa, n.next);
    gpa.destroy(n);
}
fn destroyBoth(gpa: Allocator, first: *Node) void {
    // expect: 87:9: error: double free: 'n' is already destroyed
    // expect: 86:9: note: 'n' is destroyed here
    var node: ?*Node = first;
    while (node) |n| {
        const next = n.next;
        gpa.destroy(n);
        gpa.destroy(n);
        node = next;
    }
}
fn popTwice(gpa: Allocator, l: *List) ?u8 {
    _ = l.pop(gpa);
    return l.pop(gpa);
}
fn popThenOld(gpa: Allocator, l: *List) ?u8 {
    // expect: 100:9: error: 'l' changes while 'n' still borrows from it
    // expect: 99:15: note: borrowed here
    // expect: 101:12: note: 'n' is used later here
    const n = l.first orelse return null;
    _ = l.pop(gpa);
    return n.value;
}
fn popAllThenUse(gpa: Allocator, l: *List) bool {
    l.popAll(gpa);
    return l.first == null;
}
fn clearThenUse(gpa: Allocator, l: *List) bool {
    l.clear(gpa);
    return l.first == null;
}
fn deinitThenUse(gpa: Allocator, l: *List) bool {
    // expect: 115:12: error: use after free: 'l.first' is already deinitialized
    // expect: 114:5: note: 'l' is deinitialized here
    l.deinit(gpa);
    return l.first == null;
}
fn destroyRecUse(gpa: Allocator, first: *Node) u8 {
    // expect: 121:12: error: use after free: 'first' is already used up
    // expect: 120:5: note: 'first' is used up by this call
    destroyRec(gpa, first);
    return first.value;
}
fn local(gpa: Allocator) !void {
    var l: List = .{};
    defer l.deinit(gpa);
    try l.push(gpa, 1);
    try l.push(gpa, 2);
    _ = l.pop(gpa);
}

test "lists" {
    const gpa = std.testing.allocator;
    try local(gpa);
    var l: List = .{};
    try l.push(gpa, 1);
    try l.push(gpa, 2);
    try std.testing.expect(popTwice(gpa, &l) == 1);
    try l.push(gpa, 3);
    try std.testing.expect(popAllThenUse(gpa, &l));
    try std.testing.expect(clearThenUse(gpa, &l));
    // They use nodes that they freed.
    _ = .{ &List.clearBad, &List.popBad, &destroyTwice, &destroyBoth, &popThenOld, &deinitThenUse, &destroyRecUse };
}
