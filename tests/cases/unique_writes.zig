//@ check
//! Writes through a new allocation: nothing else points at it, so they keep
//! what zct knows about other memory (ownership spec, "Unique
//! allocations"), until code makes another pointer to it.
const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

/// Spec scenario "Write through a fresh buffer".
fn freshBuffer(gpa: Allocator, xs: []const u8) !void {
    if (xs.len == 0 or xs[0] != 7) return;
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    buf[0] = 1;
    assert(xs[0] == 7);
    assert(buf[0] == 1);
}

/// A write to other memory keeps what the allocation holds, ...
fn otherWay(gpa: Allocator, xs: []u8) !void {
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    buf[0] = 1;
    if (xs.len > 0) xs[0] = 2;
    assert(buf[0] == 1);
}

/// ... as does one to another allocation, ...
fn twoBuffers(gpa: Allocator) !void {
    const a = try gpa.alloc(u8, 4);
    defer gpa.free(a);
    const b = try gpa.alloc(u8, 4);
    defer gpa.free(b);
    a[0] = 1;
    b[0] = 2;
    assert(a[0] == 1);
}

/// ... but one to the same does not.
fn sameBuffer(gpa: Allocator, i: usize) !void {
    // expect: 47:5: error: cannot prove a[0] == 1 (assert)
    const a = try gpa.alloc(u8, 4);
    defer gpa.free(a);
    if (i >= 4) return;
    a[0] = 1;
    a[i] = 2;
    assert(a[0] == 1);
}

fn copied(gpa: Allocator, xs: []const u8) !void {
    if (xs.len == 0 or xs[0] != 7) return;
    const buf = try gpa.dupe(u8, xs);
    defer gpa.free(buf);
    @memset(buf, 0);
    assert(xs[0] == 7);
}

fn inLoop(gpa: Allocator, xs: []const u8) !void {
    // expect: 65:5: error: cannot prove xs[0] == 7 (assert)
    if (xs.len == 0 or xs[0] != 7) return;
    const buf = try gpa.alloc(u8, xs.len);
    defer gpa.free(buf);
    for (buf, 0..) |_, i| buf[i] = 0;
    // A loop that writes forgets all memory.
    assert(xs[0] == 7);
}

const Node = struct { value: u32, next: ?*const Node = null };

/// A pointer from `create` is one too.
fn created(gpa: Allocator, other: *const Node) !void {
    if (other.value != 3) return;
    const p = try gpa.create(Node);
    defer gpa.destroy(p);
    p.* = .{ .value = 1 };
    p.value = 2;
    assert(other.value == 3);
}

/// Another pointer to it, such as a slice, ends that, ...
fn sliced(gpa: Allocator) !void {
    // expect: 87:5: error: 'buf' changes while 'part' still borrows from it
    // expect: 89:5: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    const part = buf[0..2];
    buf[0] = 1;
    part[0] = 2;
    assert(buf[0] == 1);
}

/// ... from then on.
fn slicedLater(gpa: Allocator, xs: []const u8) !void {
    // expect: 103:5: error: cannot prove xs[0] == 7 (assert)
    if (xs.len == 0 or xs[0] != 7) return;
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    buf[0] = 1;
    assert(xs[0] == 7);
    const part = buf[0..2];
    assert(buf[0] == 1);
    part[0] = 2;
    assert(xs[0] == 7);
}

fn address(gpa: Allocator) !void {
    // expect: 113:5: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    const alias = buf;
    buf[0] = 1;
    alias[0] = 2;
    assert(buf[0] == 1);
}

fn zero(xs: []u8) void {
    if (xs.len > 0) xs[0] = 0;
}

/// A call may keep it.
fn given(gpa: Allocator) !void {
    // expect: 127:5: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    buf[0] = 1;
    zero(buf);
    assert(buf[0] == 1);
}

/// A later round may see what an earlier one stored.
fn storedInLoop(gpa: Allocator, n: usize) !void {
    // expect: 139:9: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    var last: []u8 = &.{};
    for (0..n) |_| {
        buf[0] = 1;
        if (last.len > 0) last[0] = 2;
        assert(buf[0] == 1);
        last = buf;
    }
}

fn captured(gpa: Allocator) !void {
    // expect: 150:9: error: 'buf' changes while 'x' still borrows from it
    // expect: 152:9: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 1);
    defer gpa.free(buf);
    for (buf) |*x| {
        buf[0] = 1;
        x.* = 2;
        assert(buf[0] == 1);
    }
}

fn inBranch(gpa: Allocator, cond: bool) !void {
    // expect: 164:5: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    var last: []u8 = &.{};
    if (cond) last = buf;
    buf[0] = 1;
    if (last.len > 0) last[0] = 2;
    assert(buf[0] == 1);
}

fn inArm(gpa: Allocator, cond: bool, other: []u8) !void {
    // expect: 174:5: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    const last = if (cond) buf else other;
    buf[0] = 1;
    if (last.len > 0) last[0] = 2;
    assert(buf[0] == 1);
}

fn freedFirst(gpa: Allocator, xs: []const u8) !void {
    if (xs.len == 0 or xs[0] != 7) return;
    const buf = try gpa.alloc(u8, 4);
    buf[0] = 1;
    gpa.free(buf);
    assert(xs[0] == 7);
}

//@ ensures |r| r.len == 4 and r[0] == 1
fn returned(gpa: Allocator, xs: []u8) ![]u8 {
    const buf = try gpa.alloc(u8, 4);
    buf[0] = 1;
    if (xs.len > 0) xs[0] = 2;
    return buf;
}

/// Ghost code may name it too.
fn ghostSlice(gpa: Allocator) !void {
    // expect: 202:9: error: cannot prove s[0] == before (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    buf[0] = 1;
    //@ const s = buf[0..2];
    //@ const before = s[0];
    buf[0] = 2;
    //@ assert(s[0] == before);
}

fn ghostAlias(gpa: Allocator) !void {
    // expect: 212:9: error: cannot prove s[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    buf[0] = 1;
    //@ const s = buf;
    buf[0] = 2;
    //@ assert(s[0] == 1);
}

const Inner = struct { a: [4]u8, n: u32 };

fn innerArray(gpa: Allocator) !void {
    // expect: 223:5: error: 'p' changes while 's' still borrows from it
    // expect: 225:5: error: cannot prove p.a[0] == 1 (assert)
    const p = try gpa.create(Inner);
    defer gpa.destroy(p);
    const s = p.a[0..];
    p.a[0] = 1;
    s[0] = 2;
    assert(p.a[0] == 1);
}

fn elementAddress(gpa: Allocator) !void {
    // expect: 234:5: error: 'p' changes while 's' still borrows from it
    // expect: 236:5: error: cannot prove p[0].n == 1 (assert)
    const p = try gpa.alloc(Inner, 2);
    defer gpa.free(p);
    const s = &p[0];
    p[0].n = 1;
    s.n = 2;
    assert(p[0].n == 1);
}

fn blockArm(gpa: Allocator, c: bool, other: []u8) !void {
    // expect: 250:5: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    const last = blk: {
        if (c) break :blk buf;
        break :blk other;
    };
    if (last.len == 0) return;
    buf[0] = 1;
    last[0] = 2;
    assert(buf[0] == 1);
}

/// Deferred code runs after what follows it.
fn deferred(gpa: Allocator, xs: []u8) !void {
    // expect: 263:9: error: cannot prove buf[0] == 1 (assert)
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    var last: []u8 = xs;
    if (last.len == 0) return;
    defer {
        buf[0] = 1;
        if (last.len > 0) last[0] = 2;
        assert(buf[0] == 1);
    }
    last = buf;
}

/// What it holds may point anywhere.
fn pointers(gpa: Allocator, x: *u32) !void {
    // expect: 276:5: error: cannot prove x.* == 1 (assert)
    const buf = try gpa.alloc(*u32, 1);
    defer gpa.free(buf);
    buf[0] = x;
    x.* = 1;
    buf[0].* = 2;
    assert(x.* == 1);
}

test "unique" {
    const gpa = std.testing.allocator;
    var seven = "7".*;
    seven[0] = 7;
    try freshBuffer(gpa, &seven);
    try otherWay(gpa, &seven);
    try twoBuffers(gpa);
    seven[0] = 7;
    try copied(gpa, &seven);
    try inLoop(gpa, &seven);
    try created(gpa, &.{ .value = 3 });
    try slicedLater(gpa, &seven);
    try freedFirst(gpa, &seven);
    gpa.free(try returned(gpa, &seven));
    try ghostSlice(gpa);
    try ghostAlias(gpa);
    // The others fail when run.
    _ = &.{ &sameBuffer, &sliced, &address, &given, &storedInLoop, &captured, &inBranch, &inArm, &innerArray, &elementAddress, &blockArm, &deferred, &pointers };
}
