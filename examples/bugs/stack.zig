//! Bug: `truncate` gives back memory that the stack still counts as used, so
//! that a later `items` slices past the end. The rule of `Stack` finds it at
//! the assignment. `stack_fixed.zig` is the fix.
//@ check
const std = @import("std");

/// The bytes in use are `buf[0..len]`.
//@ invariant |s| s.len <= s.buf.len
const Stack = struct {
    buf: []u8,
    len: usize = 0,

    fn push(self: *Stack, byte: u8) error{Full}!void {
        if (self.len == self.buf.len) return error.Full;
        self.buf[self.len] = byte;
        self.len += 1;
    }

    /// Keeps at most `max` bytes of room.
    fn truncate(self: *Stack, max: usize) void {
        // expect: 22:9: error: cannot prove self.len <= self.buf.len (struct rule)
        self.buf = self.buf[0..@min(max, self.buf.len)];
    }

    fn items(self: *const Stack) []const u8 {
        return self.buf[0..self.len];
    }
};

test "a stack with room to spare" {
    var buf: [4]u8 = undefined;
    var stack: Stack = .{ .buf = &buf };
    try stack.push('a');
    stack.truncate(2);
    try std.testing.expectEqualStrings("a", stack.items());
}
