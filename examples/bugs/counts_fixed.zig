//! The fix for `counts.zig`: the total's place is looked up after the last
//! `append`.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

/// The counts, after their total.
fn withTotal(gpa: Allocator, counts: []const u8) !std.ArrayList(u64) {
    var list: std.ArrayList(u64) = .empty;
    errdefer list.deinit(gpa);
    _ = try list.addOne(gpa);
    var sum: u64 = 0;
    for (counts) |count| {
        try list.append(gpa, count);
        sum +|= count;
    }
    if (list.items.len > 0) list.items[0] = sum;
    return list;
}

test "counts after their total" {
    const gpa = std.testing.allocator;
    var list = try withTotal(gpa, &.{ 1, 2 });
    defer list.deinit(gpa);
    try std.testing.expectEqualSlices(u64, &.{ 3, 1, 2 }, list.items);
}
