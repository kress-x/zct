//! The fix for `payload.zig`: a packet shorter than its header has no
//! payload.
//@ check
const std = @import("std");

fn payload(packet: []const u8) []const u8 {
    if (packet.len < 4) return packet[0..0];
    return packet[4..];
}

test "payload of a full packet and of a short one" {
    const packet = [_]u8{ 0, 0, 0, 1, 42 };
    try std.testing.expectEqualSlices(u8, &.{42}, payload(&packet));
    try std.testing.expectEqual(@as(usize, 0), payload(packet[0..2]).len);
}
