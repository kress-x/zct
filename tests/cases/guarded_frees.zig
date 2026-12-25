// options: --doubts error
//@ check
//! Values that a function frees on some paths only (ownership spec, "Owners
//! named by a condition"). Doubts are errors that say `may` or `possible`
//! here, so that each has its place.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Spec scenario "Flag that says who frees": where the flag is not set,
/// zct cannot tell that nothing is lost, so this is a doubt and no error.
fn flagged(gpa: Allocator, n: usize) !usize {
    // expect: 19:5: error: possible leak: 'buf' is not freed before this return
    // expect: 15:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, n);
    var keep = false;
    if (n > 4) keep = true;
    if (!keep) gpa.free(buf);
    return n;
}

const Options = struct { free: bool };

/// A part of a value may be such a flag too.
fn byOption(gpa: Allocator, options: Options) !void {
    // expect: 30:1: error: possible leak: 'buf' is not freed before it goes out of scope
    // expect: 28:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, 4);
    if (options.free) gpa.free(buf);
}

/// Spec scenario "Condition that says nothing about it".
fn byParameter(gpa: Allocator, c: bool) !void {
    // expect: 38:1: error: leak: 'buf' is not freed before it goes out of scope
    // expect: 36:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, 4);
    if (c) gpa.free(buf);
}

/// Spec scenario "Use after a free under a flag": the flag excuses a leak
/// only.
fn usedAfter(gpa: Allocator, n: usize) !u8 {
    // expect: 50:12: error: use after free: 'buf' is already freed
    // expect: 49:15: note: 'buf' is freed here
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    var done = false;
    if (n > 4) done = true;
    if (done) gpa.free(buf);
    return buf[0];
}

/// One without an `else` is no flag for what the other arm forgets.
fn otherArm(gpa: Allocator, n: usize) !void {
    // expect: 65:1: error: leak: 'buf' is not freed before it goes out of scope
    // expect: 57:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, 4);
    var done = false;
    if (n > 4) done = true;
    if (done) {
        gpa.free(buf);
    } else {
        buf[0] = 1;
    }
}

const Data = union(enum) { heap: []u8, count: usize, none };

/// Spec scenario "Variant without a value": only `heap` holds one.
fn drop(gpa: Allocator, data: Data) void {
    switch (data) {
        .heap => |buf| gpa.free(buf),
        .count, .none => {},
    }
}

fn dropMade(gpa: Allocator) !void {
    const data: Data = .{ .heap = try gpa.alloc(u8, 4) };
    drop(gpa, data);
}

/// The variant that holds one is still lost where its prong forgets it.
fn forgets(gpa: Allocator) !void {
    // expect: 91:1: error: possible leak: '.{ .heap = try gpa.alloc(u8, 4) }.heap' is not freed before it goes out of scope
    // expect: 86:39: note: '.{ .heap = try gpa.alloc(u8, 4) }.heap' is allocated here
    const data: Data = .{ .heap = try gpa.alloc(u8, 4) };
    switch (data) {
        .heap => {},
        .count, .none => {},
    }
}

/// Spec scenario "Loop without a condition": it ends only at its `break`.
fn endless(gpa: Allocator, tries: usize) !void {
    var n: usize = 0;
    const buf = while (true) {
        n +|= 1;
        if (n > tries) break try gpa.alloc(u8, 4);
    };
    gpa.free(buf);
}
