//! Bug: the loop reads `n.next` after it destroyed `n`.
//! `nodes_fixed.zig` is the fix.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

const Node = struct {
    value: u8,
    next: ?*Node,
};

/// Frees every node of a list.
fn destroyAll(gpa: Allocator, first: ?*Node) void {
    // expect: 19:16: error: use after free: 'n.next' is already destroyed
    // expect: 18:9: note: 'n' is destroyed here
    var node = first;
    while (node) |n| {
        gpa.destroy(n);
        node = n.next;
    }
}

test "destroying an empty list" {
    destroyAll(std.testing.allocator, null);
}
