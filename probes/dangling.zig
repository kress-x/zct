const std = @import("std");

fn bump(gpa: std.mem.Allocator) !u32 {
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    const first = &list.items[0];
    const other = try gpa.alloc(u8, 16); // another allocation right after the list's buffer
    defer gpa.free(other);
    for (0..1000) |i| try list.append(gpa, @intCast(i));
    const moved = @intFromPtr(first) != @intFromPtr(&list.items[0]);
    first.* += 1; // writes through the old pointer
    std.debug.print("moved = {}, items[0] = {d}\n", .{ moved, list.items[0] });
    return list.items[0];
}

test "testing allocator" {
    _ = try bump(std.testing.allocator);
}

test "fixed buffer allocator" {
    var buf: [64 * 1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    _ = try bump(fba.allocator());
}
