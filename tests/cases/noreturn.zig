//! Code that never goes on: a call of a `noreturn` function ends its path,
//! and `@panic` and `std.debug.panic` claim that no path reaches them, as
//! `unreachable` does.
//@ check
const std = @import("std");
const assert = std.debug.assert;

fn die() noreturn {
    std.process.exit(1);
}

fn forever(x: *u8) noreturn {
    while (true) x.* = 1;
}

/// The code after it knows the test failed.
fn exited(x: ?u8) u8 {
    if (x == null) std.process.exit(1);
    return x.?;
}

fn died(x: ?u8, y: ?u8) u8 {
    // expect: 27:16: error: cannot prove x.? + y.? <= 255 (u8 overflow)
    // expect: 27:19: error: cannot prove y != null (null unwrap)
    if (x == null) die();
    // The other optional was not tested.
    return x.? + y.?;
}

fn diedOnOnePath(xs: []const u8, i: usize) u8 {
    // expect: 33:14: error: cannot prove i < xs.len (index out of bounds)
    if (i > xs.len) die();
    return xs[i];
}

fn chosen(n: u8) u8 {
    return switch (n) {
        0...99 => n + 100,
        else => die(),
    };
}

/// A precondition says when a `noreturn` function may be called.
fn fail(code: u8) noreturn {
    assert(code != 0);
    std.process.exit(code);
}

fn failed(n: u8) void {
    // expect: 52:16: error: cannot prove (n - 3) != 0 (precondition)
    if (n > 3) fail(n);
    if (n > 2) fail(n - 3);
}

/// A `@panic` may stand where a value does.
fn panics(x: ?u8) u8 {
    // expect: 58:21: error: cannot prove this path is impossible (unreachable)
    return x orelse @panic("null");
}

fn neverPanics(x: ?u8, n: u8) u8 {
    assert(x != null);
    const y = x orelse @panic("null");
    const z = switch (n % 2) {
        0, 1 => y,
        else => @panic("not a remainder"),
    };
    return z;
}

fn caught(x: error{A}!u8) u8 {
    // expect: 73:20: error: cannot prove this path is impossible (unreachable)
    return x catch @panic("an error");
}

fn debugPanics(n: u8) void {
    // expect: 78:16: error: cannot prove this path is impossible (unreachable)
    if (n > 3) std.debug.panic("{d} is too large", .{n});
}

fn neverDebugPanics(n: u8) void {
    if (n % 4 > 3) std.debug.panic("{d} is not a remainder", .{n});
}

test "noreturn" {
    try std.testing.expectEqual(3, exited(3));
    try std.testing.expectEqual(101, chosen(1));
    try std.testing.expectEqual(4, neverPanics(4, 1));
    neverDebugPanics(3);
}

/// zct cannot tell that the call never returns, but Zig has checked that no
/// path reaches the end.
fn held(f: *const fn () noreturn) noreturn {
    f();
}

/// What `@panic` is given runs before it, and has its own claims.
fn explained(messages: []const []const u8, n: u8) void {
    // expect: 103:20: error: cannot prove this path is impossible (unreachable)
    // expect: 103:35: error: cannot prove n < messages.len (index out of bounds)
    if (n % 2 > 1) @panic(messages[n]);
    if (n % 2 > 0) @panic(messages[n]);
}

test held {
    _ = &held;
    explained(&.{}, 2);
}
