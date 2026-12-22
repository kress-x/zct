//! Allocators and containers (zig-subset spec, "Standard library
//! contracts"): zct knows what `std.mem.Allocator`,
//! `std.heap.ArenaAllocator` and `std.ArrayList` are, from the table in
//! src/std_table.zig, and checks calls of their methods such as
//! `gpa.alloc(u8, n)` and `list.append(gpa, x)`. Ownership, such as a
//! missing `free`, is not checked yet.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

/// `alloc` gives a slice of the length asked for, ...
fn firstByte(gpa: Allocator, n: usize) !u8 {
    const xs = try gpa.alloc(u8, n);
    if (n == 0) {
        gpa.free(xs);
        return 0;
    }
    xs[0] = 1;
    const r = xs[0];
    gpa.free(xs);
    return r;
}

/// ... which may be empty.
fn unguarded(gpa: Allocator, n: usize) !u8 {
    // expect: 36:7: error: cannot prove 0 < xs.len (index out of bounds)
    // expect: 36:7: note: known facts: n >= 0, n <= 18446744073709551615, xs.len >= 0, xs.len <= 18446744073709551615, xs.len == n
    // expect: 36:7: note: the facts allow xs.len = 0, n = 0
    // expect: 36:7: note: to fix: test 'if (0 < xs.len)' first, or assert it at the start of the function
    // expect: 37:17: error: cannot prove 0 < xs.len (index out of bounds)
    // expect: 37:17: note: known facts: n >= 0, n <= 18446744073709551615, xs.len >= 0, xs.len <= 18446744073709551615, xs.len == n
    // expect: 37:17: note: the facts allow xs.len = 0, n = 0
    // expect: 37:17: note: to fix: test 'if (0 < xs.len)' first, or assert it at the start of the function
    const xs = try gpa.alloc(u8, n);
    xs[0] = 1;
    const r = xs[0];
    gpa.free(xs);
    return r;
}

/// `dupe` gives a slice as long as the one it copies, ...
fn copied(gpa: Allocator, src: []const u8) ![]u8 {
    const ys = try gpa.dupe(u8, src);
    if (src.len > 2) ys[2] = 0;
    return ys;
}

/// ... and `create` a pointer that `destroy` takes back.
fn boxed(gpa: Allocator) !u32 {
    const p = try gpa.create(u32);
    p.* = 5;
    const v = p.*;
    gpa.destroy(p);
    return v;
}

/// An `ArrayList` starts `.empty`, and `append` and `deinit` take it by
/// pointer, as Zig passes `&list` for `list.append(...)`, ...
fn filled(gpa: Allocator) !usize {
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    try list.append(gpa, 2);
    const n = list.items.len;
    list.deinit(gpa);
    return n;
}

/// ... so zct knows nothing about the list after either, not even that
/// `append` made it longer, ...
fn appended(gpa: Allocator) !u32 {
    // expect: 78:25: error: cannot prove 0 < list.items.len (index out of bounds)
    // expect: 78:25: note: known facts: list.items.len >= 0, list.items.len <= 18446744073709551615
    // expect: 78:25: note: the facts allow list.items.len = 0
    // expect: 78:25: note: to fix: test 'if (0 < list.items.len)' first, or assert it at the start of the function
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    const v = list.items[0];
    list.deinit(gpa);
    return v;
}

/// ... and a test of its length is what lets the code index it.
fn guarded(gpa: Allocator) !u32 {
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    if (list.items.len == 0) return 0;
    list.items[0] = 5;
    const v = list.items[0];
    list.deinit(gpa);
    return v;
}

/// What zct knew about the list before `deinit` does not hold after it,
/// on the path that calls it, ...
fn maybeDropped(gpa: Allocator, drop: bool) !u32 {
    // expect: 105:22: error: cannot prove 0 < list.items.len (index out of bounds)
    // expect: 105:22: note: known facts: list.items.len >= 0, list.items.len <= 18446744073709551615
    // expect: 105:22: note: the facts allow list.items.len = 0
    // expect: 105:22: note: to fix: test 'if (0 < list.items.len)' first, or assert it at the start of the function
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    if (list.items.len == 0) return 0;
    if (drop) list.deinit(gpa);
    return list.items[0];
}

/// ... or after a loop that may call it. The file's own function `deinit`
/// is another function, and changes nothing.
fn droppedInLoop(gpa: Allocator, given: ArrayList(u32), n: u32) !u32 {
    // expect: 121:22: error: cannot prove 0 < list.items.len (index out of bounds)
    // expect: 121:22: note: known facts: list.items.len >= 0, list.items.len <= 18446744073709551615
    // expect: 121:22: note: the facts allow list.items.len = 0
    // expect: 121:22: note: to fix: test 'if (0 < list.items.len)' first, assert it at the start of the function, or state a loop invariant
    var list = given;
    if (list.items.len == 0) return 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (deinit(i) == 2) list.deinit(gpa);
    }
    return list.items[0];
}

fn deinit(x: u32) u32 {
    return x;
}

/// A method takes a pointer receiver as it is.
fn viaPointer(gpa: Allocator, list: *ArrayList(u32)) !void {
    try list.append(gpa, 7);
}

/// An arena gives an allocator like any other.
fn arena(gpa: Allocator) !u8 {
    var a = std.heap.ArenaAllocator.init(gpa);
    const al = a.allocator();
    const xs = try al.alloc(u8, 4);
    xs[3] = 9;
    const r = xs[3];
    a.deinit();
    return r;
}

const Holder = struct { list: ArrayList(u32) };

/// The receiver of a method must be a local or a parameter, ...
fn fieldReceiver(gpa: Allocator, h: *Holder) !void {
    // expect: 150:9: error: unsupported construct: call to 'h.list.append'
    // expect: 150:9: note: to call it from checked code, wrap it in a '//@ trusted' function with a contract
    try h.list.append(gpa, 1);
}

/// ... not a pointer when the method takes a value, ...
fn pointerReceiver(p: *Allocator) !void {
    // expect: 156:20: error: unsupported construct: call of 'alloc', which takes a value, through the pointer 'p'
    const xs = try p.alloc(u8, 1);
    p.free(xs);
}

/// ... and a call that takes it by pointer must not be inside an
/// expression that branches.
fn inBranch(gpa: Allocator, c: bool) void {
    // expect: 165:23: error: unsupported construct: call of 'allocator' on 'a' inside an expression that branches
    var a = std.heap.ArenaAllocator.init(gpa);
    const al = if (c) a.allocator() else gpa;
    _ = al;
    a.deinit();
}

/// An `ArrayList` has no literal: its fields are not all in the table.
fn literal() usize {
    // expect: 173:33: error: unsupported construct: 'std.ArrayList(u8)' literal
    const list: ArrayList(u8) = .{ .items = &.{}, .capacity = 0, .pointer_stability = .{} };
    return list.items.len;
}

const Point = struct {
    x: u8,
    fn get(p: Point) u8 {
        return p.x;
    }
};

/// A method of a struct of the file is unsupported, ...
fn fileMethod(p: Point) u8 {
    // expect: 188:12: error: unsupported construct: call to 'p.get'
    // expect: 188:12: note: to call it from checked code, wrap it in a '//@ trusted' function with a contract
    return p.get();
}

/// ... and so is one that the table does not declare.
fn undeclared(gpa: Allocator) !void {
    // expect: 196:9: error: unsupported construct: call to 'list.ensureTotalCapacity'
    // expect: 196:9: note: to call it from checked code, wrap it in a '//@ trusted' function with a contract
    var list: ArrayList(u32) = .empty;
    try list.ensureTotalCapacity(gpa, 4);
    list.deinit(gpa);
}
// expect: zct: 19 functions checked, 0 trusted, 0 unchecked calls, 0 calls from unchecked code

test "each function runs on values that do not trap" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const gpa = state.allocator();
    _ = try firstByte(gpa, 0);
    _ = try firstByte(gpa, 3);
    _ = try unguarded(gpa, 1);
    _ = try copied(gpa, "abcd");
    _ = try boxed(gpa);
    _ = try filled(gpa);
    _ = try appended(gpa);
    _ = try guarded(gpa);
    _ = try maybeDropped(gpa, false);
    var list: ArrayList(u32) = .empty;
    try viaPointer(gpa, &list);
    _ = try droppedInLoop(gpa, list, 1);
    _ = try arena(gpa);
    var h: Holder = .{ .list = .empty };
    try fieldReceiver(gpa, &h);
    var al = gpa;
    try pointerReceiver(&al);
    inBranch(gpa, true);
    _ = literal();
    _ = fileMethod(.{ .x = 1 });
    try undeclared(gpa);
}
