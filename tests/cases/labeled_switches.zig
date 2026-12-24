//@ check

//! `continue :label value` runs a labeled `switch` again, as the next round of a loop.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Tag = enum { space, word, end };

/// The test before the switch holds only in the first round.
fn testBefore(tags: []const Tag, start: usize) ?usize {
    // expect: 17:15: error: cannot prove i - 1 >= 0 (usize overflow)
    var i = start;
    if (i == 0 or i >= tags.len) return null;
    tag: switch (tags[i]) {
        .space => {
            i -= 1;
            continue :tag tags[i];
        },
        .word => return i,
        .end => {},
    }
    return null;
}

fn testInProng(tags: []const Tag, start: usize) ?usize {
    var i = start;
    if (i >= tags.len) return null;
    tag: switch (tags[i]) {
        .space => {
            if (i == 0) return null;
            i -= 1;
            continue :tag tags[i];
        },
        .word => return i,
        .end => {},
    }
    return null;
}

/// The value that a `continue` gives has the type of the operand.
fn valueOfNextRound(x: u8) u8 {
    // expect: 47:32: error: cannot prove x - 7 >= 0 (u8 overflow)
    const y: u8 = again: switch (x) {
        0 => 1,
        1...5 => |v| continue :again v - 1,
        6 => continue :again x - 7,
        else => break :again 9,
    };
    return y;
}

const Shape = union(enum) { side: u32, name: []const u8, none };

fn unionOfNextRound(shape: Shape) u32 {
    // expect: 61:41: error: cannot prove 1 < s.len (index out of bounds)
    return again: switch (shape) {
        .side => |n| n,
        .name => |s| {
            if (s.len == 0) continue :again .none;
            continue :again .{ .side = s[1] };
        },
        .none => 0,
    };
}

/// A `continue` without a label is for the loop around the switch. What that
/// loop shows of `i` holds only in the first round of the switch.
fn insideLoop(xs: []const u8) void {
    // expect: 74:29: error: cannot prove i + 1 <= 18446744073709551615 (usize overflow)
    // expect: 79:19: error: cannot prove i + 1 <= 18446744073709551615 (usize overflow)
    // expect: 83:27: error: cannot prove i < xs.len (index out of bounds)
    var i: usize = 0;
    while (i < xs.len) : (i += 1) {
        next: switch (xs[i]) {
            'a' => continue,
            'b' => break,
            'c' => {
                i += 1;
                if (i >= xs.len) return;
                continue :next xs[i];
            },
            else => _ = xs[i],
        }
        _ = xs[i];
    }
}

/// `defer` runs before the next round.
fn deferredInRound(gpa: Allocator, x: u8) !void {
    again: switch (x) {
        0 => {
            const m = try gpa.alloc(u8, 3);
            defer gpa.free(m);
            m[0] = 1;
            continue :again 1;
        },
        else => {},
    }
}

fn leakInRound(gpa: Allocator, x: u8) !void {
    // expect: 108:13: error: leak: 'm' is not freed before this jump
    again: switch (x) {
        0 => {
            const m = try gpa.alloc(u8, 3);
            m[0] = 1;
            continue :again 1;
        },
        else => {},
    }
}

fn freedInTwoRounds(gpa: Allocator, x: u8) !void {
    // expect: 123:17: error: double free: 'm' is already freed
    // expect: 125:1: error: leak: 'm' is not freed before it goes out of scope
    const m = try gpa.alloc(u8, 3);
    again: switch (x) {
        0 => {
            gpa.free(m);
            continue :again 1;
        },
        else => gpa.free(m),
    }
}

fn freedInLastRound(gpa: Allocator, x: u8) !void {
    const m = try gpa.alloc(u8, 3);
    again: switch (x) {
        0 => continue :again 1,
        else => gpa.free(m),
    }
}

fn leakAfterBreak(gpa: Allocator, x: u8) !void {
    // expect: 143:1: error: leak: 'm' is not freed before it goes out of scope
    const m = try gpa.alloc(u8, 3);
    again: switch (x) {
        0 => break :again,
        1 => continue :again 0,
        else => gpa.free(m),
    }
}

fn givenByRound(gpa: Allocator, x: u8) ![]u8 {
    return again: switch (x) {
        0 => try gpa.alloc(u8, 1),
        1 => continue :again 0,
        else => break :again try gpa.alloc(u8, 2),
    };
}

test "the cases compile" {
    const tags = [_]Tag{ .end, .space, .word };
    try std.testing.expectEqual(2, testBefore(&tags, 2));
    try std.testing.expectEqual(null, testInProng(&tags, 1));
    try std.testing.expectEqual(1, valueOfNextRound(5));
    try std.testing.expectEqual('b', unionOfNextRound(.{ .name = "ab" }));
    insideLoop("xcab");
    const gpa = std.testing.allocator;
    try deferredInRound(gpa, 0);
    try leakInRound(gpa, 1);
    try freedInTwoRounds(gpa, 1);
    try freedInLastRound(gpa, 0);
    try leakAfterBreak(gpa, 2);
    gpa.free(try givenByRound(gpa, 1));
}
