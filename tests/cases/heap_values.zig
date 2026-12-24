//! Deinitializing the value in an allocation, and freeing the allocation,
//! are two things (ownership spec, "Values inside an allocation").

//@ check

const std = @import("std");
const Allocator = std.mem.Allocator;

fn arena(gpa: Allocator) !void {
    const p = try gpa.create(std.heap.ArenaAllocator);
    p.* = .init(gpa);
    p.deinit();
    gpa.destroy(p);
}

fn deferred(gpa: Allocator) !void {
    const p = try gpa.create(std.heap.ArenaAllocator);
    defer gpa.destroy(p);
    p.* = .init(gpa);
    defer p.deinit();
    _ = try p.allocator().alloc(u8, 3);
}

fn list(gpa: Allocator) !void {
    const p = try gpa.create(std.ArrayList(u8));
    defer gpa.destroy(p);
    p.* = .empty;
    defer p.deinit(gpa);
    try p.append(gpa, 1);
}

/// The caller hands over the allocation and the arena in it.
fn handed(gpa: Allocator, p: *std.heap.ArenaAllocator) void {
    p.deinit();
    gpa.destroy(p);
}

fn leftBehind(gpa: Allocator) !void {
    // expect: 44:1: error: leak: 'p' is not destroyed before it goes out of scope
    // expect: 41:19: note: 'p' is allocated here
    const p = try gpa.create(std.heap.ArenaAllocator);
    p.* = .init(gpa);
    p.deinit();
}

fn destroyedTwice(gpa: Allocator) !void {
    // expect: 53:5: error: double free: 'p' is already destroyed
    // expect: 52:5: note: 'p' is destroyed here
    const p = try gpa.create(std.heap.ArenaAllocator);
    p.* = .init(gpa);
    p.deinit();
    gpa.destroy(p);
    gpa.destroy(p);
}

fn usedAfter(gpa: Allocator) !usize {
    // expect: 64:12: error: use after free: 'p.items' is already deinitialized
    // expect: 63:5: note: 'p' is deinitialized here
    const p = try gpa.create(std.ArrayList(u8));
    defer gpa.destroy(p);
    p.* = .empty;
    try p.append(gpa, 1);
    p.deinit(gpa);
    return p.items.len;
}

test "values inside an allocation" {
    const gpa = std.testing.allocator;
    try arena(gpa);
    try deferred(gpa);
    try list(gpa);
    const p = try gpa.create(std.heap.ArenaAllocator);
    p.* = .init(gpa);
    handed(gpa, p);
    // The others leak or use memory that is gone.
    _ = &.{ &leftBehind, &destroyedTwice, &usedAfter };
}
