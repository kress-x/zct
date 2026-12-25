//! Who owns a resource around a call (ownership spec, "Ownership at calls
//! and returns"): what a checked function does with its parameters and its
//! result, zct finds in its body.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

fn drop(gpa: Allocator, buf: []u8) void {
    gpa.free(buf);
}

/// Spec scenario "Callee frees its argument".
fn calleeFrees(gpa: Allocator) !void {
    // expect: 19:5: error: double free: 'buf' is already used up
    // expect: 18:5: note: 'buf' is used up by this call
    const buf = try gpa.alloc(u8, 4);
    drop(gpa, buf);
    gpa.free(buf);
}

fn dropped(gpa: Allocator) !void {
    const buf = try gpa.alloc(u8, 4);
    drop(gpa, buf);
}

fn copy(gpa: Allocator, s: []const u8) ![]u8 {
    return gpa.dupe(u8, s);
}

/// Spec scenario "Allocation returned to the caller".
fn callerLeaks(gpa: Allocator) !usize {
    // expect: 36:5: error: leak: 'c' is not freed before this return
    // expect: 35:19: note: 'c' is allocated here
    const c = try copy(gpa, "abc");
    return if (c.len == 0) 0 else c[0];
}

fn callerFrees(gpa: Allocator) !usize {
    const c = try copy(gpa, "abc");
    defer gpa.free(c);
    return if (c.len == 0) 0 else c[0];
}

/// A function that uses its parameter up on some paths only is a doubt,
/// which is only counted here ...
fn some(gpa: Allocator, buf: []u8, c: bool) void {
    if (c) gpa.free(buf);
}

/// ... unless the others are those where it holds nothing.
fn dropMaybe(gpa: Allocator, buf: ?[]u8) void {
    if (buf) |b| gpa.free(b);
}

const Token = union(enum) { word: []const u8, copied: []u8, end };

fn dropToken(gpa: Allocator, token: Token) void {
    switch (token) {
        .copied => |c| gpa.free(c),
        else => {},
    }
}

/// Recursion changes nothing.
fn dropAfter(gpa: Allocator, buf: []u8, n: u32) void {
    if (n == 0) return gpa.free(buf);
    dropAfter(gpa, buf, n - 1);
}

fn dropEven(gpa: Allocator, buf: []u8, n: u32) void {
    if (n == 0) return gpa.free(buf);
    dropOdd(gpa, buf, n - 1);
}

fn dropOdd(gpa: Allocator, buf: []u8, n: u32) void {
    if (n == 0) return gpa.free(buf);
    dropEven(gpa, buf, n - 1);
}

fn afterRecursion(gpa: Allocator) !u8 {
    // expect: 88:12: error: use after free: 'b' is already used up
    // expect: 87:5: note: 'b' is used up by this call
    const a = try gpa.alloc(u8, 4);
    dropAfter(gpa, a, 3);
    const b = try gpa.alloc(u8, 4);
    dropEven(gpa, b, 3);
    return b[0];
}

/// A slice of what the callee got is still the caller's.
fn front(out: []u8, n: usize) []u8 {
    return out[0..@min(n, out.len)];
}

fn frontOf(gpa: Allocator) ![]u8 {
    const out = try gpa.alloc(u8, 8);
    return front(out, 3);
}

/// A function that fails may have used its argument up, ...
fn takeOrFail(gpa: Allocator, buf: []u8) !void {
    defer gpa.free(buf);
    if (buf.len == 0) return error.Empty;
}

fn afterFailure(gpa: Allocator) !void {
    // expect: 111:14: error: double free: 'buf' is already used up
    // expect: 112:9: note: 'buf' is used up by this call
    const buf = try gpa.alloc(u8, 4);
    errdefer gpa.free(buf);
    try takeOrFail(gpa, buf);
}

/// ... or only where it succeeds.
fn push(gpa: Allocator, list: *ArrayList([]u8), buf: []u8) !void {
    try list.append(gpa, buf);
}

fn pushed(gpa: Allocator, list: *ArrayList([]u8)) !void {
    const buf = try gpa.alloc(u8, 4);
    errdefer gpa.free(buf);
    try push(gpa, list, buf);
}

const Builder = struct {
    gpa: Allocator,
    buf: []u8 = &.{},

    /// The caller of a function that frees a field and gives it a new value
    /// sees no difference.
    fn set(b: *Builder, s: []const u8) !void {
        const new = try b.gpa.dupe(u8, s);
        b.gpa.free(b.buf);
        b.buf = new;
    }

    /// A field that the result takes along is no longer the builder's.
    fn finish(b: *Builder) []u8 {
        const out = b.buf;
        b.buf = &.{};
        return out;
    }

    fn deinit(b: *Builder) void {
        b.gpa.free(b.buf);
    }
};

fn built(gpa: Allocator) ![]u8 {
    var b: Builder = .{ .gpa = gpa };
    errdefer b.deinit();
    try b.set("abc");
    try b.set("abd");
    return b.finish();
}

fn builtAndLost(gpa: Allocator) !usize {
    // expect: 164:5: error: leak: 'b.finish()' is not freed before this return
    // expect: 164:12: note: 'b.finish()' is allocated here
    var b: Builder = .{ .gpa = gpa };
    defer b.deinit();
    try b.set("abc");
    return b.finish().len;
}

fn neverEnded(gpa: Allocator) !void {
    // expect: 173:1: error: leak: 'b' is not deinitialized before it goes out of scope
    // expect: 171:22: note: 'b' is made here
    // expect: 178:1: note: 'free' is trusted: zct does not check its body
    var b: Builder = .{ .gpa = gpa };
    try b.set("abc");
}

/// zct assumes that a function whose body it does not check only borrows,
/// so this double free shows as an ownership gap alone.
//@ trusted
fn free(gpa: Allocator, buf: []u8) void {
    gpa.free(buf);
}

fn trustedFree(gpa: Allocator) !void {
    const buf = try gpa.alloc(u8, 4);
    free(gpa, buf);
    gpa.free(buf);
}

test "ownership around calls" {
    const gpa = std.testing.allocator;
    try dropped(gpa);
    _ = try callerFrees(gpa);
    dropMaybe(gpa, null);
    dropMaybe(gpa, try gpa.alloc(u8, 1));
    dropToken(gpa, .end);
    dropToken(gpa, .{ .copied = try gpa.alloc(u8, 1) });
    dropToken(gpa, .{ .word = "a" });
    var list: ArrayList([]u8) = .empty;
    try pushed(gpa, &list);
    gpa.free(list.items[0]);
    list.deinit(gpa);
    gpa.free(try built(gpa));

    // The others leak or free twice.
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    _ = try callerLeaks(arena);
    some(arena, try arena.alloc(u8, 1), false);
    _ = try frontOf(arena);
    _ = try builtAndLost(arena);
    try neverEnded(arena);
    _ = &.{ &calleeFrees, &afterRecursion, &afterFailure, &trustedFree };
}
// expect: 184:5: note: 'free' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: zct: 26 functions checked, 0 laws proven, 1 trusted, 0 unchecked calls, 0 calls from unchecked code, 1 doubt (list with --doubts note), 1 ownership gap, laws digest 2be89f0e
