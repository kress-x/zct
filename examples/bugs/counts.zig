//! Bug: `append` may move the list's buffer, so `total` points to freed
//! memory when the last line writes through it. `counts_fixed.zig` is the
//! fix.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

/// The counts, after their total.
fn withTotal(gpa: Allocator, counts: []const u8) !std.ArrayList(u64) {
    // expect: 18:13: error: 'list' changes while 'total' still borrows from it
    // expect: 15:23: note: borrowed here
    // expect: 21:5: note: 'total' is used later here
    var list: std.ArrayList(u64) = .empty;
    errdefer list.deinit(gpa);
    const total = try list.addOne(gpa);
    var sum: u64 = 0;
    for (counts) |count| {
        try list.append(gpa, count);
        sum +|= count;
    }
    total.* = sum;
    return list;
}

test "no counts" {
    const gpa = std.testing.allocator;
    var list = try withTotal(gpa, "");
    defer list.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), list.items.len);
}
