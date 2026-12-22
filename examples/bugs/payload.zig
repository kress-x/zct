//! Bug: a packet shorter than its 4-byte header makes the slice start past
//! the end, which traps. `payload_fixed.zig` is the fix.
//@ check
const std = @import("std");

fn payload(packet: []const u8) []const u8 {
    // expect: 8:18: error: cannot prove 4 <= packet.len (index out of bounds)
    return packet[4..];
}

test "payload of a full packet" {
    const packet = [_]u8{ 0, 0, 0, 1, 42 };
    try std.testing.expectEqualSlices(u8, &.{42}, payload(&packet));
}
