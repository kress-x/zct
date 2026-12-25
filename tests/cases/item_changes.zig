// options: --doubts error
//@ check
//! Changes to one item of a container while something points at an item
//! (ownership spec, "Items of a container"). Doubts are errors that say `may`
//! or `possible` here, so that each has its place.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Item = struct {
    text: std.ArrayList(u8),
    n: usize,

    fn deinit(i: *Item, gpa: Allocator) void {
        i.text.deinit(gpa);
    }
};

/// Spec scenario "Items freed one by one": the keys are none of what the
/// values own.
fn freesItems(gpa: Allocator, set: *std.array_hash_map.Auto(u32, Item)) usize {
    // expect: 29:22: error: cannot prove set.values().len == set.keys().len (unequal lengths)
    // expect: 29:22: note: known facts: set.keys().len >= 0, set.keys().len <= 18446744073709551615, set.values().len >= 0, set.values().len <= 18446744073709551615
    // expect: 29:22: note: the facts allow set.keys().len = 0, set.values().len = 1
    // expect: 31:9: error: 'set' is deinitialized while 'set.keys()' may still borrow from it
    // expect: 29:10: note: borrowed here
    // expect: 29:37: note: 'set.keys()' is used later here
    var n: usize = 0;
    for (set.keys(), set.values()) |k, *v| {
        n +|= k;
        v.text.deinit(gpa);
    }
    set.deinit(gpa);
    return n;
}

/// Spec scenario "Another part of the item".
fn otherPart(gpa: Allocator, item: *Item) usize {
    const n = &item.n;
    item.text.deinit(gpa);
    return n.*;
}

fn samePart(gpa: Allocator, item: *Item) usize {
    // expect: 49:5: error: 'item' is deinitialized while 'text' still borrows from it
    // expect: 48:18: note: borrowed here
    // expect: 50:12: note: 'text' is used later here
    const text = &item.text;
    item.text.deinit(gpa);
    return text.items.len;
}

/// Spec scenario "Item that an iterator gives": zct does not tell a key from
/// a value.
fn moves(arena: Allocator, from: *std.array_hash_map.String(std.ArrayList(u8)), to: *std.array_hash_map.String([]const u8)) !void {
    // expect: 61:60: error: 'from' may change through 'entry.value_ptr' while 'entry.key_ptr.*' still borrows from it
    // expect: 61:39: note: borrowed here
    // expect: 61:9: note: 'entry.key_ptr.*' is used later here
    var it = from.iterator();
    while (it.next()) |entry| {
        to.putAssumeCapacityNoClobber(entry.key_ptr.*, try entry.value_ptr.toOwnedSlice(arena));
    }
}

const Screens = struct { all: std.EnumMap(enum { primary, alternate }, usize) };

/// Spec scenario "Container without memory of its own".
fn cleans(screens: *Screens) void {
    var it = screens.all.iterator();
    while (it.next()) |entry| {
        if (entry.value.* > 3) _ = screens.all.remove(entry.key);
    }
}

const Reader = struct { static: []u8, n: usize };
const Conn = struct { reader: ?Reader, k: usize };

fn made(buf: []u8) Reader {
    return .{ .static = buf, .n = 1 };
}

fn counts(conn: *Conn) void {
    conn.k = 4;
}

/// Spec scenario "Call that gets only what leads there": `counts` may not
/// look at the reader.
fn leavesDangling(gpa: Allocator, conn: *Conn) !void {
    // expect: 94:11: error: 'buf' is freed while 'conn.reader' may still borrow from it
    // expect: 95:19: note: borrowed here
    // expect: 92:18: note: 'conn' is used later here
    defer counts(conn);
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    conn.reader = made(buf);
    conn.k = 3;
}

fn Queue(comptime T: type) type {
    return struct {
        const Self = @This();
        data: [8]T,
        len: usize,

        fn push(self: *Self, value: T) usize {
            if (self.len >= 8) return 0;
            self.data[self.len] = value;
            self.len += 1;
            return self.len;
        }
    };
}

/// Spec scenario "Result that says whether it was kept".
fn sends(gpa: Allocator, queue: *Queue([]u8)) !void {
    // expect: 120:5: error: 'refs' is freed while 'queue.data' may still borrow from it
    // expect: 119:9: note: borrowed here
    const refs = try gpa.alloc(u8, 3);
    if (queue.push(refs) != 0) return;
    gpa.free(refs);
}
// expect: 29:10: note: 'set.keys' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 29:22: note: 'set.values' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 33:5: note: 'set.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 59:14: note: 'from.iterator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 60:12: note: 'it.next' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 61:9: note: 'to.putAssumeCapacityNoClobber' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 69:14: note: 'screens.all.iterator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 71:36: note: 'screens.all.remove' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 29:10: note: 'set.keys' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 29:22: note: 'set.values' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 59:14: note: 'from.iterator' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 60:12: note: 'it.next' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 61:9: note: 'to.putAssumeCapacityNoClobber' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 69:14: note: 'screens.all.iterator' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 70:12: note: 'it.next' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
