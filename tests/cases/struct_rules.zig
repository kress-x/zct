//! The rule of a struct is a fact about each value that code gets, and code
//! that makes or changes one keeps it.
//@ check
const std = @import("std");
const assert = std.debug.assert;

//@ invariant |s| s.len <= s.buf.len
const Stack = struct {
    buf: []u8,
    len: usize = 0,

    const empty: Stack = .{ .buf = &.{} };

    fn init(buf: []u8) Stack {
        return .{ .buf = buf };
    }

    fn items(self: *const Stack) []const u8 {
        return self.buf[0..self.len];
    }

    fn push(self: *Stack, x: u8) error{Full}!void {
        if (self.len == self.buf.len) return error.Full;
        self.buf[self.len] = x;
        self.len += 1;
    }

    fn pop(self: *Stack) ?u8 {
        if (self.len == 0) return null;
        self.len -= 1;
        return self.buf[self.len];
    }

    // The rule holds only after both.
    fn reset(self: *Stack, new: []u8) void {
        self.buf = new;
        self.len = 0;
    }

    fn full(self: *Stack, new: []u8) void {
        self.len, self.buf = .{ new.len, new };
    }
};

// `s.last <= s.stack.len` is about a field of a field.
//@ invariant |p| p.last <= p.stack.len
//@ invariant |p| p.stack.len < 1000
const Parser = struct {
    stack: Stack,
    last: usize = 0,
    seen: u64 = 0,

    fn open(self: *Parser) usize {
        self.last = self.stack.len;
        self.seen +%= 1;
        return self.stack.buf[self.last..self.stack.len].len;
    }

    // zct proves the rule of `self` after a call that may change
    // `self.stack`, which has no rule about `last`.
    fn clear(self: *Parser) void {
        self.last = 0;
        zero(&self.stack.len);
    }
};

const Pair = struct {
    a: Stack,
    b: Stack,

    fn step(self: *Pair) error{Full}!void {
        try self.a.push('(');
        _ = self.b.pop();
        self.a.len = 0;
    }
};

//@ ensures n.* == 0
fn zero(n: *usize) void {
    n.* = 0;
}

fn afterCall(s: *Stack) error{Full}!usize {
    try s.push(1);
    return s.buf[0..s.len].len;
}

fn onLocal(buf: []u8) error{Full}!usize {
    var s: Stack = .init(buf);
    try s.push(1);
    _ = s.pop();
    return s.buf[0..s.len].len;
}

fn byValue(s: Stack, o: ?Stack, e: error{Bad}!Stack) error{Bad}!usize {
    if (o) |x| _ = x.buf[0..x.len];
    const y = try e;
    _ = y.buf[0..y.len];
    return s.buf[0..s.len].len;
}

fn inElements(xs: []Stack, ys: *[2]Stack) usize {
    for (xs) |*x| {
        x.buf = &.{};
        x.len = 0;
    }
    for (xs) |x| _ = x.buf[0..x.len];
    ys[1].len = 0;
    return ys[0].buf[0..ys[0].len].len;
}

fn inLoop(s: *Stack, buf: []u8, n: usize) usize {
    var t: Stack = .init(buf);
    for (0..n) |_| {
        _ = s.pop();
        if (t.len < t.buf.len) t.len += 1;
    }
    _ = t.buf[0..t.len];
    return s.buf[0..s.len].len;
}

fn onePath(s: *Stack, c: bool) usize {
    if (c) s.len = 0 else s.len /= 2;
    return s.buf[0..s.len].len;
}

// zct proves the rule at the first use, not at the declaration.
fn undefinedFirst(buf: []u8) usize {
    var s: Stack = undefined;
    s.buf = buf;
    const half = buf.len / 2;
    s.len = half;
    return s.items().len;
}

// `init` gets a value that no code set a part of.
fn undefinedWhole(buf: []u8) usize {
    var s: Stack = undefined;
    s.reset(buf);
    return s.items().len;
}

fn twoPointers(a: *Stack, b: *Stack) usize {
    a.len = a.buf.len;
    b.* = a.*;
    return b.buf[0..b.len].len;
}

var state: Stack = .empty;

fn inGlobal() usize {
    state.len = 0;
    const s = state;
    return s.buf[0..s.len].len;
}
