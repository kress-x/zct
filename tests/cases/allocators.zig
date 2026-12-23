//! Allocators and containers (zig-subset spec, "Standard library
//! contracts"): zct knows what `std.mem.Allocator`,
//! `std.heap.ArenaAllocator` and `std.ArrayList` are, from the table in
//! src/std_table.zig, and checks calls of their methods such as
//! `gpa.alloc(u8, n)` and `list.append(gpa, x)`. The ownership of what they
//! make is for the cases in ownership.zig.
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
    // expect: 32:7: error: cannot prove 0 < xs.len (index out of bounds)
    // expect: 32:7: note: known facts: n >= 0, n <= 18446744073709551615, xs.len >= 0, xs.len <= 18446744073709551615, xs.len == n
    // expect: 32:7: note: the facts allow xs.len = 0, n = 0
    // expect: 32:7: note: to fix: test 'if (0 < xs.len)' first, or assert it at the start of the function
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
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    try list.append(gpa, 2);
    return list.items.len;
}

/// ... so zct knows nothing about the list after either, not even that
/// `append` made it longer, ...
fn appended(gpa: Allocator) !u32 {
    // expect: 73:25: error: cannot prove 0 < list.items.len (index out of bounds)
    // expect: 73:25: note: known facts: list.items.len >= 0, list.items.len <= 18446744073709551615
    // expect: 73:25: note: the facts allow list.items.len = 0
    // expect: 73:25: note: to fix: test 'if (0 < list.items.len)' first, or assert it at the start of the function
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    const v = list.items[0];
    list.deinit(gpa);
    return v;
}

/// ... and a test of its length is what lets the code index it.
fn guarded(gpa: Allocator) !u32 {
    var list: ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    if (list.items.len == 0) return 0;
    list.items[0] = 5;
    return list.items[0];
}

/// What zct knew about the list before `deinit` does not hold after it,
/// on the path that calls it, ...
fn maybeDropped(gpa: Allocator, drop: bool) !u32 {
    // expect: 103:30: error: leak: 'list' is not deinitialized before this return
    // expect: 101:32: note: 'list' is made here
    // expect: 105:5: error: leak: 'list' is not deinitialized before this return
    // expect: 101:32: note: 'list' is made here
    // expect: 105:12: error: use after free: 'list.items' is already deinitialized
    // expect: 104:15: note: 'list' is deinitialized here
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
    // expect: 110:4: error: 'droppedInLoop' uses up 'given' on some paths only, so its caller cannot know who owns it
    // expect: 124:29: error: double free: 'list' is already deinitialized
    // expect: 124:29: note: 'list' is deinitialized here
    // expect: 126:12: error: use after free: 'list.items' is already deinitialized
    // expect: 124:29: note: 'list' is deinitialized here
    // expect: 126:22: error: cannot prove 0 < list.items.len (index out of bounds)
    // expect: 126:22: note: known facts: list.items.len >= 0, list.items.len <= 18446744073709551615
    // expect: 126:22: note: the facts allow list.items.len = 0
    // expect: 126:22: note: to fix: test 'if (0 < list.items.len)' first, assert it at the start of the function, or state a loop invariant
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
    defer a.deinit();
    const al = a.allocator();
    const xs = try al.alloc(u8, 4);
    xs[3] = 9;
    return xs[3];
}

const Holder = struct { list: ArrayList(u32) };

/// The receiver of a method may be a field of what a pointer points at, ...
fn fieldReceiver(gpa: Allocator, h: *Holder) !void {
    try h.list.append(gpa, 1);
}

/// ... or a pointer when the method takes a value, ...
fn pointerReceiver(p: *Allocator) !void {
    const xs = try p.alloc(u8, 1);
    p.free(xs);
}

/// ... and a call that takes it by pointer may be inside an expression
/// that branches.
fn inBranch(gpa: Allocator, c: bool) void {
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

/// A method of a struct of the file is a call like any other, ...
fn fileMethod(p: Point) u8 {
    return p.get();
}

/// ... and one that the table does not declare is an unchecked call.
fn undeclared(gpa: Allocator) !void {
    var list: ArrayList(u32) = .empty;
    try list.ensureTotalCapacityPrecise(gpa, 4);
    list.deinit(gpa);
}
// expect: 192:9: note: 'list.ensureTotalCapacityPrecise' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 192:9: note: 'list.ensureTotalCapacityPrecise' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: zct: 19 functions checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 1 ownership gap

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
