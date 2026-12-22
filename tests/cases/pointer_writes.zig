//@ check
//! Writes through a pointer that a capture or a field holds, and writes of
//! the variables of a file.
const std = @import("std");
const assert = std.debug.assert;

/// `|*n|` points at the payload, so the write changes `x`.
fn bumped(start: u8) u8 {
    var x: ?u8 = start;
    if (x) |*n| n.* = 3;
    assert(x == null or x.? <= 255);
    return x orelse 0;
}

/// What was known of `x` before the write is gone.
fn bumpedWrong(start: u8) void {
    // expect: 21:5: error: cannot prove x.? == start (assert)
    // expect: 21:13: error: cannot prove x != null (null unwrap)
    var x: ?u8 = start;
    if (x) |*n| n.* = 3;
    assert(x.? == start);
}

/// The write in the loop changes `x` for the next round too.
fn looped(xs: []const u8) void {
    // expect: 30:9: error: cannot prove x.? == 1 (assert)
    // expect: 30:17: error: cannot prove x != null (null unwrap)
    var x: ?u8 = 1;
    for (xs) |b| {
        assert(x.? == 1);
        if (x) |*n| n.* = b;
    }
}

const Counter = struct { n: u32, step: u32 };
const Holder = struct { counter: *Counter };

/// The write changes what the field points at, and no other field there.
fn counted(h: Holder) void {
    if (h.counter.n > 10) return;
    const step = h.counter.step;
    h.counter.n += 1;
    assert(h.counter.n <= 11 and h.counter.step == step);
}

fn countedWrong(h: Holder) void {
    // expect: 50:5: error: cannot prove h.counter.n <= 10 (assert)
    if (h.counter.n > 10) return;
    h.counter.n += 1;
    assert(h.counter.n <= 10);
}

fn countedMore(h: Holder) void {
    // expect: 55:17: error: cannot prove h.counter.n + 1 <= 4294967295 (u32 overflow)
    h.counter.n += 1;
}

/// Two pointers may be the same.
fn aliased(h: Holder, other: *Counter) void {
    // expect: 63:5: error: cannot prove other.n == 1 (assert)
    other.n = 1;
    h.counter.n = 2;
    assert(other.n == 1);
}

var total: u32 = 0;
const limit = 7;

/// The variables of a file may hold anything when a function starts, and
/// change with each write and call.
fn record(x: u32) void {
    total = x;
    total +%= 1;
}

fn recordMore() void {
    // expect: 78:11: error: cannot prove total + 1 <= 4294967295 (u32 overflow)
    total += 1;
}

fn remembered() void {
    // expect: 85:5: error: cannot prove total == before (assert)
    const before = total;
    record(1);
    assert(total == before);
}

fn bounded(xs: []const u8) u8 {
    if (xs.len < limit) return 0;
    return xs[limit - 1];
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(3, bumped(1));
    bumpedWrong(3);
    looped(&.{1});
    var c: Counter = .{ .n = 1, .step = 2 };
    counted(.{ .counter = &c });
    countedWrong(.{ .counter = &c });
    countedMore(.{ .counter = &c });
    var d: Counter = .{ .n = 1, .step = 2 };
    aliased(.{ .counter = &c }, &d);
    record(0);
    recordMore();
    record(1);
    remembered();
    try expectEqual(0, bounded("ab"));
}
