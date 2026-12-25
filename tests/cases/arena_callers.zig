//@ check
//! Which `Allocator` parameters are arenas, the callers say (ownership
//! spec, "Arenas behind parameters").

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Spec scenario "Every caller has an arena".
fn everyCaller(alloc: Allocator) !usize {
    const a = try alloc.alloc(u8, 1);
    return a.len;
}

/// It passes on what it gets.
fn between(alloc: Allocator) !usize {
    const same = alloc;
    return everyCaller(same);
}

/// Spec scenario "One caller without".
fn oneWithout(alloc: Allocator) !usize {
    // expect: 26:5: error: leak: 'a' is not freed before this return
    // expect: 25:19: note: 'a' is allocated here
    // expect: 95:13: note: this call passes 'alloc' a general-purpose allocator
    const a = try alloc.alloc(u8, 1);
    return a.len;
}

/// Spec scenario "Arena in name only".
fn inNameOnly(arena: Allocator) !usize {
    // expect: 35:5: error: leak: 'a' is not freed before this return
    // expect: 34:19: note: 'a' is allocated here
    // expect: 96:13: note: this call passes 'arena' a general-purpose allocator
    const a = try arena.alloc(u8, 1);
    return a.len;
}

fn inName(arena: Allocator) !usize {
    const a = try arena.alloc(u8, 1);
    return a.len;
}

fn unclear(alloc: Allocator) !usize {
    // expect: 48:5: error: leak: 'a' is not freed before this return
    // expect: 47:19: note: 'a' is allocated here
    // expect: 88:13: note: zct cannot tell whether 'alloc' is an arena's allocator in this call
    const a = try alloc.alloc(u8, 1);
    return a.len;
}

/// Nothing calls it, so its name says it.
fn uncalled(arena: Allocator) !usize {
    const a = try arena.alloc(u8, 1);
    return a.len;
}

/// Nothing says that this is one.
fn uncalledOther(alloc: Allocator) !usize {
    // expect: 62:5: error: leak: 'a' is not freed before this return
    // expect: 61:19: note: 'a' is allocated here
    const a = try alloc.alloc(u8, 1);
    return a.len;
}

/// Only a call that passes an arena on to itself.
fn again(alloc: Allocator, n: usize) !usize {
    const a = try alloc.alloc(u8, n);
    if (n == 0) return a.len;
    return again(alloc, n - 1);
}

fn caller(gpa: Allocator) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const alloc = state.allocator();
    _ = try between(alloc);
    _ = try everyCaller(state.allocator());
    _ = try oneWithout(alloc);
    _ = try again(alloc, 3);
    _ = try inNameOnly(alloc);
    _ = try unclear(alloc);
}

/// Nothing calls it, so zct cannot tell what `alloc` is: that does not take
/// `inName` its name, and is not enough for `unclear`.
fn uncalledCaller(alloc: Allocator) !void {
    _ = try inName(alloc);
    _ = try unclear(alloc);
}

/// What these two make leaks.
fn general() !void {
    // expect: 95:24: error: unsupported construct: name 'gpa'
    const gpa = std.heap.smp_allocator;
    _ = try oneWithout(gpa);
    _ = try inNameOnly(gpa);
}

/// A build frees all that it made at once.
fn build(b: *std.Build) !void {
    const a = try b.allocator.alloc(u8, 1);
    _ = try ofBuild(b.allocator, a.len);
}

fn ofBuild(alloc: Allocator, n: usize) !usize {
    const a = try alloc.alloc(u8, n);
    return a.len;
}

test "arenas behind parameters" {
    const gpa = std.testing.allocator;
    try caller(gpa);
    try general();
    _ = &.{ &uncalled, &uncalledOther, &uncalledCaller, &build };
}
