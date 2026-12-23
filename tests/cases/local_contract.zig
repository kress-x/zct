//! A call that takes the address of a local: the callee's precondition is
//! proven from what is known of the local, and its `ensures` is known of the
//! local after the call.
//@ check
const std = @import("std");
const assert = std.debug.assert;

const Stack = struct {
    buf: []u8,
    len: usize,

    //@ ensures |r| r.len == 0
    fn init(buf: []u8) Stack {
        return .{ .buf = buf, .len = 0 };
    }

    //@ ensures |_| self.len <= self.buf.len
    fn push(self: *Stack, x: u8) error{Full}!void {
        assert(self.len <= self.buf.len);
        if (self.len == self.buf.len) return error.Full;
        self.buf[self.len] = x;
        self.len += 1;
    }

    //@ ensures self.len <= self.buf.len
    fn pop(self: *Stack) ?u8 {
        assert(self.len <= self.buf.len);
        if (self.len == 0) return null;
        self.len -= 1;
        return self.buf[self.len];
    }

    fn popTwice(self: *Stack) ?u8 {
        assert(self.len <= self.buf.len);
        _ = self.pop();
        return self.pop();
    }

    fn items(self: *const Stack) []const u8 {
        assert(self.len <= self.buf.len);
        return self.buf[0..self.len];
    }

    /// Promises nothing.
    fn reset(self: *Stack, len: usize) void {
        self.len = len;
    }
};

const Parser = struct {
    stack: Stack,
    depth: u32 = 0,

    //@ ensures |_| self.stack.len <= self.stack.buf.len
    fn open(self: *Parser) !void {
        assert(self.stack.len <= self.stack.buf.len);
        try self.stack.push('(');
        self.depth +|= 1;
    }

    fn openUnsure(self: *Parser) !void {
        // expect: 63:13: error: cannot prove self.stack.len <= self.stack.buf.len (precondition)
        try self.stack.push('(');
    }
};

fn precondition(buf: []u8, n: usize) !void {
    var s: Stack = .{ .buf = buf, .len = n };
    if (s.len <= s.buf.len) try s.push(1);
}

fn preconditionUnknown(buf: []u8, n: usize) !void {
    // expect: 75:38: error: cannot prove s.len <= s.buf.len (precondition)
    var s: Stack = .{ .buf = buf, .len = n };
    if (s.len <= s.buf.len +| 1) try s.push(1);
}

fn twice(buf: []u8) !usize {
    var s: Stack = .init(buf);
    try s.push(1);
    try s.push(2);
    _ = s.pop();
    return s.items().len;
}

fn fill(buf: []u8, n: usize) !usize {
    var s: Stack = .init(buf);
    var i: usize = 0;
    //@ invariant s.len <= s.buf.len
    while (i < n) : (i += 1) try s.push(1);
    return s.items().len;
}

fn nothingPromised(buf: []u8, n: usize) !void {
    // expect: 98:9: error: cannot prove s.len <= s.buf.len (precondition)
    var s: Stack = .init(buf);
    s.reset(n);
    try s.push(1);
}

/// What `push` promises, it does not promise of an error.
fn afterError(buf: []u8) usize {
    // expect: 105:28: error: cannot prove s.len <= s.buf.len (precondition)
    var s: Stack = .init(buf);
    s.push(1) catch return s.items().len;
    return s.items().len;
}

/// The promise is about `s` as the call left it.
fn writtenSince(buf: []u8, n: usize) !usize {
    // expect: 116:12: error: cannot prove s.len <= s.buf.len (precondition)
    var s: Stack = .init(buf);
    const pushed = s.push(1);
    s.len = n;
    try pushed;
    return s.items().len;
}

fn inStruct(buf: []u8) !usize {
    var p: Parser = .{ .stack = .init(buf) };
    try p.stack.push(1);
    try p.open();
    return p.stack.items().len;
}

const Gate = struct { state: u8 };

//@ ensures gate.state == 1
fn open(gate: *Gate) void {
    assert(gate.state == 0);
    gate.state = 1;
}

/// The call changes `gate.state`, so what it needed is no longer so.
fn openTwice() void {
    // expect: 139:5: error: cannot prove (&gate).state == 0 (precondition)
    var gate: Gate = .{ .state = 0 };
    open(&gate);
    open(&gate);
}

/// zct does not follow the address of an element.
fn openElement(xs: []const u8) u8 {
    // expect: 147:5: error: cannot prove (&gates[1]).state == 0 (precondition)
    // expect: 148:14: error: cannot prove 0 < xs.len (index out of bounds)
    var gates: [2]Gate = .{ .{ .state = 0 }, .{ .state = 0 } };
    open(&gates[1]);
    return xs[0];
}

//@ ensures |n| gate.state == n
fn step(gate: *Gate, stop: bool) ?u8 {
    if (stop) return null;
    gate.state = 1;
    return 1;
}

fn capture(xs: []const u8, stop: bool) u8 {
    // expect: 166:5: error: cannot prove gate.state == 0 (assert)
    // expect: 167:19: error: cannot prove 0 < xs.len (index out of bounds)
    var gate: Gate = .{ .state = 0 };
    if (step(&gate, stop)) |n| {
        assert(gate.state == n);
        return n;
    }
    assert(gate.state == 0);
    return 0 *| xs[0];
}

//@ ensures gate.state == 1
fn openOrNull(gate: *Gate, stop: bool) ?u8 {
    // expect: 173:15: error: cannot prove gate.state == 1 (postcondition)
    if (stop) return null;
    gate.state = 1;
    return 1;
}

test "the calls run" {
    var buf: [4]u8 = undefined;
    try precondition(&buf, 1);
    try preconditionUnknown(&buf, 1);
    try std.testing.expectEqual(1, twice(&buf));
    try nothingPromised(&buf, 1);
    try std.testing.expectEqual(3, fill(&buf, 3));
    try std.testing.expectEqual(1, afterError(&buf));
    try std.testing.expectEqual(2, writtenSince(&buf, 2));
    try std.testing.expectEqual(2, inStruct(&buf));
    _ = openElement(&buf);
    try std.testing.expectEqual(1, capture(&buf, false));
    var gate: Gate = .{ .state = 0 };
    _ = openOrNull(&gate, true);
    var s: Stack = .init(&buf);
    try std.testing.expectEqual(null, s.popTwice());
    var p: Parser = .{ .stack = s };
    try p.openUnsure();
    _ = &openTwice;
}
