//! Code that breaks the rule of a struct: each function is one that
//! `struct_rules.zig` has, with a bug. All of them trap when they run.
//@ check
const std = @import("std");

//@ invariant |s| s.len <= s.buf.len
pub const Stack = struct {
    buf: []u8,
    len: usize = 0,

    // expect: 12:26: error: cannot prove s.len <= s.buf.len (struct rule)
    const wrong: Stack = .{ .buf = &.{}, .len = 1 };

    pub fn init(buf: []u8) Stack {
        return .{ .buf = buf };
    }

    //@ ensures |r| r.len == self.len
    pub fn items(self: *const Stack) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn push(self: *Stack, x: u8) error{Full}!void {
        // expect: 27:9: error: cannot prove self.len <= self.buf.len (struct rule)
        if (self.len == self.buf.len) return error.Full;
        self.buf[self.len] = x;
        self.len +|= 2;
    }

    pub fn reset(self: *Stack, new: []u8) void {
        // expect: 33:9: error: cannot prove self.len <= self.buf.len (struct rule)
        self.buf = new;
        self.len = 1;
    }

    // `alloc` may fail while the rule does not hold.
    pub fn grow(self: *Stack, gpa: std.mem.Allocator) error{OutOfMemory}!void {
        // expect: 39:9: error: cannot prove self.len <= self.buf.len (struct rule)
        self.buf = self.buf[0..0];
        const new = try gpa.alloc(u8, 8);
        self.buf = new;
        self.len = 0;
    }

    // `items` would see the stack between the two.
    pub fn resetLate(self: *Stack, new: []u8) usize {
        // expect: 48:9: error: cannot prove self.len <= self.buf.len (struct rule)
        self.buf = new;
        const n = self.items().len;
        self.len = 0;
        return n;
    }

    // So would it here, where the last assignment calls it.
    pub fn resetLater(self: *Stack, new: []u8) void {
        // expect: 57:9: error: cannot prove self.len <= self.buf.len (struct rule)
        self.buf = new;
        self.len = self.items().len;
    }
};

//@ invariant |p| p.last <= p.stack.len
pub const Parser = struct {
    stack: Stack,
    last: usize = 0,

    // The stack keeps its own rule, but not that of the parser.
    pub fn clear(self: *Parser) usize {
        // expect: 70:9: error: cannot prove self.last <= self.stack.len (struct rule)
        self.stack.len = 0;
        return self.stack.buf[self.last..self.stack.len].len;
    }

    pub fn clearByCall(self: *Parser) usize {
        // expect: 76:9: error: cannot prove self.last <= self.stack.len (struct rule)
        zero(&self.stack.len);
        return self.stack.buf[self.last..self.stack.len].len;
    }
};

//@ ensures n.* == 0
fn zero(n: *usize) void {
    n.* = 0;
}

pub fn literal() usize {
    // expect: 88:22: error: cannot prove s.len <= s.buf.len (struct rule)
    const s: Stack = .{ .buf = &.{}, .len = 1 };
    return s.items().len;
}

pub fn constant() usize {
    return Stack.wrong.items().len;
}

pub fn inElements(xs: []Stack) usize {
    // expect: 98:19: error: cannot prove x.len <= x.buf.len (struct rule)
    for (xs) |*x| x.buf = &.{};
    return if (xs.len > 0) xs[0].items().len else 0;
}

pub fn onePath(s: *Stack, c: bool) usize {
    // expect: 104:27: error: cannot prove s.len <= s.buf.len (struct rule)
    if (c) s.len = 0 else s.len +|= 1;
    return s.items().len;
}

pub fn inLoop(s: *Stack, n: usize) usize {
    // expect: 110:20: error: cannot prove s.len <= s.buf.len (struct rule)
    for (0..n) |_| s.len +|= 1;
    return s.items().len;
}

pub fn undefinedFirst(buf: []u8) usize {
    // expect: 120:12: error: cannot prove s.len <= s.buf.len (struct rule)
    var s: Stack = undefined;
    s.buf = buf;
    const more = buf.len +| 1;
    s.len = more;
    return s.items().len;
}

// `b` may point at the stack that `a` does.
pub fn twoPointers(a: *Stack, b: *Stack) usize {
    // expect: 126:5: error: cannot prove a.len <= a.buf.len (struct rule)
    a.len = a.buf.len +| 1;
    return b.buf[0..b.len].len;
}

pub fn runs(a: *Stack, b: *Stack) usize {
    // expect: 132:5: error: cannot prove a.len <= a.buf.len (struct rule)
    a.buf = a.buf[0..0];
    const n = b.buf[0..b.len].len;
    a.len = 0;
    return n;
}

pub fn deferred(s: *Stack) usize {
    // expect: 141:15: error: cannot prove s.len <= s.buf.len (struct rule)
    {
        defer s.len +|= 1;
        s.len = s.buf.len;
    }
    return s.items().len;
}

var state: Stack = .{ .buf = &.{} };

pub fn inGlobal() usize {
    // expect: 151:5: error: cannot prove state.len <= state.buf.len (struct rule)
    state.len = 1;
    return state.items().len;
}

// zct does not follow a pointer to a field that a rule names.
pub fn byPointer(s: *Stack) usize {
    // expect: 158:16: error: unsupported construct: pointer to 's.len', which the rule of 'Stack' names
    const n = &s.len;
    n.* = s.buf.len +| 1;
    return s.items().len;
}

pub fn both(s: *Stack) usize {
    // expect: 165:12: error: unsupported construct: call that gets both a 'Stack' and a pointer to 's.len', which its rule names
    return change(s, &s.len);
}

fn change(s: *const Stack, n: *usize) usize {
    n.* = 9;
    return s.items().len;
}

//@ invariant |n| n.low <= n.high
pub const Link = struct {
    next: *Link,
    low: usize,
    high: usize,

    pub fn width(self: *const Link) usize {
        return self.high - self.low;
    }
};

// `l.next` may be `l`, so that the last assignment changes `other`.
pub fn relinked(l: *Link, other: *Link) usize {
    // expect: 187:5: error: cannot prove l.next.low <= l.next.high (struct rule)
    l.next.low = 9;
    l.next.next = other;
    l.next.high = std.math.maxInt(usize);
    return l.width();
}

// `links` may point at `links[0].next`.
pub fn inPointers(links: []const *Link, other: *Link) usize {
    // expect: 198:5: error: cannot prove links[0].low <= links[0].high (struct rule)
    if (links.len == 0) return 0;
    const first = links[0];
    links[0].low = 9;
    links[0].next = other;
    links[0].high = std.math.maxInt(usize);
    return first.width();
}

// A method runs while the last assignment is still being made.
pub fn usedInAssignment(buf: []u8) usize {
    // expect: 210:13: error: cannot prove s.len <= s.buf.len (struct rule)
    var s: Stack = undefined;
    s.buf = buf;
    s.len = buf.len +| 1;
    s.len = s.items().len;
    return s.len;
}

// Each pointer leads to the field beside the other.
pub fn byTwoPointers(l: *Link) usize {
    // expect: 217:5: error: cannot prove l.low <= l.high (struct rule)
    crossed(&l.low, &l.high);
    return l.width();
}

fn crossed(low: *usize, high: *usize) void {
    low.* = 5;
    high.* = 3;
}

pub fn alwaysFails(s: *Stack) usize {
    // expect: 228:5: error: cannot prove s.len <= s.buf.len (struct rule)
    fails(&s.len) catch {};
    return s.items().len;
}

fn fails(n: *usize) error{No}!void {
    n.* = 9;
    return error.No;
}

//@ invariant |r| r.first <= r.last
pub const Range = struct {
    first: usize,
    last: usize,
    far: bool = false,
};

// zct follows two paths from the comparison, and the range breaks its rule
// on both.
pub fn moved(r: *Range, to: usize) usize {
    r.first = to;
    // expect: 249:5: error: cannot prove r.first <= r.last (struct rule)
    r.far = to > 100;
    return r.last - r.first;
}

// Trusted code keeps the rule, but what this one ensures breaks it.
pub fn byTrusted(r: *Range) usize {
    // expect: 256:5: error: cannot prove r.first <= r.last (struct rule)
    setTo(&r.first, 7);
    return r.last - r.first;
}

//@ trusted
//@ ensures n.* == x
fn setTo(n: *usize, x: usize) void {
    n.* = x;
}
