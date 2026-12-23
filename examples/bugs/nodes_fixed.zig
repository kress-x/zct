//! The fix for `nodes.zig`: the loop reads `n.next` before it destroys `n`.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

const Node = struct {
    value: u8,
    next: ?*Node,
};

/// Frees every node of a list.
fn destroyAll(gpa: Allocator, first: ?*Node) void {
    var node = first;
    while (node) |n| {
        node = n.next;
        gpa.destroy(n);
    }
}

test "destroying a list of two nodes" {
    const gpa = std.testing.allocator;
    const last = try gpa.create(Node);
    last.* = .{ .value = 2, .next = null };
    const first = gpa.create(Node) catch |err| {
        gpa.destroy(last);
        return err;
    };
    first.* = .{ .value = 1, .next = last };
    destroyAll(gpa, first);
}
