//@ check
//! Structs with pointer and slice fields (ownership spec, "Structs that
//! hold borrows"): a field that the type's `deinit` uses up is owned, and
//! each other one is a borrow of its own.
const std = @import("std");
const Allocator = std.mem.Allocator;

const Tokenizer = struct {
    source: []const u8,
    at: usize = 0,

    fn init(source: []const u8) Tokenizer {
        return .{ .source = source };
    }

    fn next(t: *Tokenizer) ?u8 {
        if (t.at >= t.source.len) return null;
        const c = t.source[t.at];
        t.at += 1;
        return c;
    }
};

/// Spec scenario "Tokenizer over its source", ...
fn overSource(gpa: Allocator) !usize {
    // expect: 32:5: error: 'text' is freed while 't.source' still borrows from it
    // expect: 30:37: note: borrowed here
    // expect: 33:9: note: 't' is used later here
    const text = try gpa.dupe(u8, "abc");
    var t: Tokenizer = .{ .source = text[0..] };
    _ = t.next();
    gpa.free(text);
    _ = t.next();
    return t.at;
}

/// ... also where a function builds the struct.
fn overSourceInit(gpa: Allocator) !usize {
    // expect: 44:5: error: 'text' is freed while 't.source' still borrows from it
    // expect: 43:24: note: borrowed here
    // expect: 45:9: note: 't' is used later here
    const text = try gpa.dupe(u8, "abc");
    var t: Tokenizer = .init(text);
    gpa.free(text);
    _ = t.next();
    return t.at;
}

const Buffer = struct {
    data: []u8,
    fn deinit(b: *Buffer, gpa: Allocator) void {
        gpa.free(b.data);
    }
};

/// Spec scenario "Owned buffer field".
fn ownedField(gpa: Allocator) !usize {
    var b: Buffer = .{ .data = try gpa.alloc(u8, 3) };
    defer b.deinit(gpa);
    return b.data.len;
}

fn ownedTwice(gpa: Allocator) !void {
    // expect: 68:5: error: double free: 'b.data' is already freed
    // expect: 67:5: note: 'b.data' is freed here
    var b: Buffer = .{ .data = try gpa.alloc(u8, 3) };
    gpa.free(b.data);
    b.deinit(gpa);
}

fn ownedNever(gpa: Allocator) !usize {
    // expect: 75:5: error: leak: 'b' is not deinitialized before this return
    // expect: 74:23: note: 'b' is made here
    const b: Buffer = .{ .data = try gpa.alloc(u8, 3) };
    return b.data.len;
}

const Two = struct { a: []const u8, b: []const u8 };

/// A struct may borrow from several owners: each field ends with its own.
fn twoOwners(gpa: Allocator, b: []const u8) !usize {
    // expect: 87:12: error: use after free: 't.a' is already freed
    // expect: 86:5: note: 't.a' is freed here
    const a = try gpa.dupe(u8, "x");
    const t: Two = .{ .a = a, .b = b };
    gpa.free(a);
    return t.a.len;
}

fn twoOwnersOther(gpa: Allocator, b: []const u8) !usize {
    const a = try gpa.dupe(u8, "x");
    const t: Two = .{ .a = a, .b = b };
    gpa.free(a);
    return t.b.len;
}

test "structs" {
    const gpa = std.testing.allocator;
    _ = try ownedField(gpa);
    _ = try twoOwnersOther(gpa, "b");
    // The others leak or use memory that is gone.
    _ = &.{ &overSource, &overSourceInit, &ownedTwice, &ownedNever, &twoOwners };
}
