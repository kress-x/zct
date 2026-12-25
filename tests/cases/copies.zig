// options: --doubts error
//@ check
//! Copies of a value that owns memory (ownership spec, "Copied values").
//! Two names are one value until one of them changes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

/// Spec scenario "Copy that is freed through either name".
fn either(gpa: Allocator) !usize {
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    var other = list;
    other.deinit(gpa);
    return 0;
}

/// Reading the first name is fine while nothing changed.
fn readsFirst(gpa: Allocator) !usize {
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    var other = list;
    defer other.deinit(gpa);
    return list.items.len;
}

/// Spec scenario "Copy that is freed through both names".
fn both(gpa: Allocator) !void {
    // expect: 36:5: error: double free: 'list' is already deinitialized
    // expect: 35:5: note: 'list' is deinitialized here
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    var other = list;
    other.deinit(gpa);
    list.deinit(gpa);
}

/// Spec scenario "Copy that changes": the list may have moved, so the
/// first name has the old memory.
fn grows(gpa: Allocator) !usize {
    // expect: 49:12: error: use after move: 'list.items' is already moved
    // expect: 46:9: note: 'list' is moved into 'other' here
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    var other = list;
    defer other.deinit(gpa);
    try other.append(gpa, 2);
    return list.items.len;
}

/// Freed once through each name is twice, also after the copy changed.
fn growsAndFrees(gpa: Allocator) !void {
    // expect: 57:11: error: use after move: 'list' is already moved
    // expect: 59:9: note: 'list' is moved into 'other' here
    var list: ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    var other = list;
    defer other.deinit(gpa);
    try other.append(gpa, 2);
}

/// Spec scenario "Copy that nothing frees".
fn neither(gpa: Allocator) !usize {
    // expect: 71:5: error: leak: 'list' is not deinitialized before this return
    // expect: 68:32: note: 'list' is made here
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    const other = list;
    return other.items.len;
}

const Pair = struct {
    name: []u8,
    count: usize,

    fn deinit(p: *Pair, gpa: Allocator) void {
        gpa.free(p.name);
    }

    /// Spec scenario "Method that only calls the `deinit`".
    fn close(p: *Pair, gpa: Allocator) void {
        p.deinit(gpa);
    }
};

fn closes(gpa: Allocator) !usize {
    var pair: Pair = .{ .name = try gpa.dupe(u8, "x"), .count = 1 };
    defer pair.close(gpa);
    return pair.count;
}

fn closesTwice(gpa: Allocator) !void {
    // expect: 99:5: error: double free: 'pair' is already used up
    // expect: 98:5: note: 'pair' is used up by this call
    var pair: Pair = .{ .name = try gpa.dupe(u8, "x"), .count = 1 };
    pair.close(gpa);
    pair.deinit(gpa);
}

/// Spec scenario "Literal whose parts are freed one by one": the literal
/// owns nothing but its parts.
fn byParts(gpa: Allocator) !void {
    const pair: Pair = .{ .name = try gpa.dupe(u8, "x"), .count = 1 };
    gpa.free(pair.name);
}

/// Spec scenario "Literal that owns nothing".
fn constant() usize {
    const pair: Pair = .{ .name = &.{}, .count = 1 };
    return pair.count;
}

/// Spec scenario "Literal with a part that nothing frees".
fn forgetsPart(gpa: Allocator) !usize {
    // expect: 120:5: error: leak: 'pair' is not deinitialized before this return
    // expect: 119:24: note: 'pair' is made here
    const pair: Pair = .{ .name = try gpa.dupe(u8, "x"), .count = 1 };
    return pair.count;
}

/// Spec scenario "Slice that goes forward": `rest` still points into the
/// memory of `text`, and `text` is not what changes.
fn advances(text: []const u8) usize {
    var rest = text;
    var n: usize = 0;
    while (rest.len > 2) : (n +|= 1) {
        rest = rest[1..];
    }
    return n;
}
