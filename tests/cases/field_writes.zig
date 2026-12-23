//! A write to a field leaves the integers beside it as they were, and the
//! lengths of the slices too.
//@ check
const std = @import("std");
const assert = std.debug.assert;

const Stack = struct {
    buf: []u8,
    len: usize,
    pushes: u32 = 0,
};

const Parser = struct {
    stack: Stack,
    depth: u32 = 0,
    names: []const u8,
};

fn push(self: *Stack, x: u8) void {
    assert(self.len < self.buf.len);
    self.buf[self.len] = x;
    self.len += 1;
    assert(self.len <= self.buf.len);
}

fn pushTwo(self: *Stack, x: u8) void {
    // expect: 31:14: error: cannot prove self.len + 2 <= 18446744073709551615 (usize overflow)
    // expect: 32:5: error: cannot prove self.len <= self.buf.len (assert)
    assert(self.len < self.buf.len);
    self.buf[self.len] = x;
    self.len += 2;
    assert(self.len <= self.buf.len);
}

/// Each write keeps what the one before it kept.
fn twoWrites(self: *Stack) u8 {
    assert(self.len < self.buf.len);
    self.pushes = 0;
    self.pushes +|= 1;
    return self.buf[self.len];
}

/// A new slice may have any length.
fn replaced(self: *Stack, buf: []u8) u8 {
    // expect: 48:20: error: cannot prove self.len < self.buf.len (index out of bounds)
    assert(self.len < self.buf.len);
    self.buf = buf;
    return self.buf[self.len];
}

fn replacedByLonger(self: *Stack, buf: []u8) u8 {
    assert(self.len < self.buf.len and self.buf.len <= buf.len);
    self.buf = buf;
    return self.buf[self.len];
}

/// The slices beside each field on the way to the one written.
fn inner(p: *Parser) u8 {
    assert(p.stack.len < p.stack.buf.len and p.depth < p.names.len);
    p.stack.pushes = 0;
    return p.stack.buf[p.stack.len] +| p.names[p.depth];
}

/// Another struct of the type may be the same one.
fn other(a: *Stack, b: *Stack, buf: []u8) u8 {
    // expect: 69:17: error: cannot prove a.len < a.buf.len (index out of bounds)
    assert(a.len < a.buf.len);
    b.buf = buf;
    return a.buf[a.len];
}

fn throughCall(self: *Stack) u8 {
    assert(self.len < self.buf.len);
    self.pushes = 0;
    return next(self);
}

fn next(self: *const Stack) u8 {
    assert(self.len < self.buf.len);
    return self.buf[self.len];
}

/// A struct in a slice is as good as one behind a pointer.
fn ofElement(stacks: []Stack, i: usize) u8 {
    assert(i < stacks.len and stacks[i].len < stacks[i].buf.len);
    stacks[i].pushes = 0;
    return stacks[i].buf[stacks[i].len];
}

fn ofOtherElement(stacks: []Stack, i: usize, j: usize) u8 {
    // expect: 94:25: error: cannot prove stacks[i].len < stacks[i].buf.len (index out of bounds)
    assert(i < stacks.len and j < stacks.len and stacks[i].len < stacks[i].buf.len);
    stacks[j].len = 3;
    return stacks[i].buf[stacks[i].len];
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    var bytes = "abcd".*;
    var stack: Stack = .{ .buf = &bytes, .len = 0 };
    push(&stack, 'x');
    pushTwo(&stack, 'y');
    try expectEqual(3, stack.len);
    try expectEqual('d', twoWrites(&stack));
    try expectEqual('d', replaced(&stack, &bytes));
    try expectEqual('d', replacedByLonger(&stack, &bytes));
    var second = stack;
    try expectEqual('d', other(&stack, &second, bytes[0..1]));
    try expectEqual('d', throughCall(&stack));
    var stacks = [_]Stack{ stack, stack };
    try expectEqual('d', ofElement(&stacks, 0));
    try expectEqual('d', ofOtherElement(&stacks, 0, 1));
    var parser: Parser = .{ .stack = stack, .names = "\x01" };
    try expectEqual('e', inner(&parser));
}
