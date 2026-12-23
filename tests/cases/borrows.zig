//! Borrows (ownership spec, "Borrows are shared or mutable", "Borrows live
//! until their last use", "Borrows do not outlive their owner" and
//! "Returned borrows name their source"): a pointer or slice into something
//! ends its use before that changes, moves or ends.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

/// Spec scenario "Two mutable borrows".
fn overlapping(gpa: Allocator) !void {
    // expect: 19:5: error: 'buf' changes through 'a' while 'b' still borrows from it
    // expect: 18:15: note: borrowed here
    // expect: 20:5: note: 'b' is used later here
    const buf = try gpa.alloc(u8, 8);
    defer gpa.free(buf);
    const a = buf[0..4];
    const b = buf[2..6];
    a[0] = 1;
    b[0] = 2;
}

/// One after the other is no conflict.
fn oneByOne(gpa: Allocator) !void {
    const buf = try gpa.alloc(u8, 8);
    defer gpa.free(buf);
    const a = buf[0..4];
    a[0] = 1;
    const b = buf[2..6];
    b[0] = 2;
}

/// Spec scenario "Shared borrows together".
fn shared(buf: []const u8) u8 {
    if (buf.len < 8) return 0;
    const a: []const u8 = buf[0..4];
    const b: []const u8 = buf[2..6];
    return a[0] +| b[0] +| a[1];
}

/// Spec scenario "Pointer into a list that grows", as in
/// probes/dangling.zig.
fn dangling(gpa: Allocator) !void {
    // expect: 52:9: error: 'list' changes while 'p' still borrows from it
    // expect: 51:15: note: borrowed here
    // expect: 53:5: note: 'p' is used later here
    var list: ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    if (list.items.len == 0) return;
    const p = &list.items[0];
    try list.append(gpa, 2);
    p.* = 5;
}

/// Spec scenario "Borrow no longer used".
fn byValue(gpa: Allocator) !u32 {
    var list: ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 1);
    if (list.items.len == 0) return 0;
    const one = list.items[0];
    try list.append(gpa, 2);
    return one;
}

/// The slice of the items is one too, ...
fn items(gpa: Allocator, list: *ArrayList(u32)) !usize {
    // expect: 73:9: error: 'list' changes while 'old' still borrows from it
    // expect: 72:17: note: borrowed here
    // expect: 75:16: note: 'old' is used later here
    const old = list.items;
    try list.append(gpa, 1);
    var n: usize = 0;
    for (old) |x| n +|= x;
    return n;
}

fn localItems(gpa: Allocator) !usize {
    // expect: 86:9: error: 'list' changes while 'old' still borrows from it
    // expect: 85:17: note: borrowed here
    // expect: 88:16: note: 'old' is used later here
    var list: ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    const old = list.items;
    try list.append(gpa, 1);
    var n: usize = 0;
    for (old) |x| n +|= x;
    return n;
}

fn grow(gpa: Allocator, list: *ArrayList(u32)) !void {
    try list.append(gpa, 1);
}

/// ... also where another function grows the list, ...
fn itemsAcross(gpa: Allocator, list: *ArrayList(u32)) !usize {
    // expect: 102:9: error: 'list' changes while 'old' still borrows from it
    // expect: 101:17: note: borrowed here
    // expect: 104:16: note: 'old' is used later here
    const old = list.items;
    try grow(gpa, list);
    var n: usize = 0;
    for (old) |x| n +|= x;
    return n;
}

/// ... but not after it gets the new one, or once a loop is over.
fn itemsAgain(gpa: Allocator, list: *ArrayList(u32)) !usize {
    var now = list.items;
    try list.append(gpa, 1);
    now = list.items;
    for (now) |*x| x.* +|= 1;
    try list.append(gpa, 1);
    return list.items.len;
}

/// Growing a list while a loop goes over it is an error.
fn whileOver(gpa: Allocator, list: *ArrayList(u32)) !void {
    // expect: 124:25: error: 'list' changes while 'list.items' still borrows from it
    // expect: 123:10: note: borrowed here
    // expect: 123:23: note: 'list.items' is used later here
    for (list.items) |x| {
        if (x == 0) try list.append(gpa, 1);
    }
}

fn first(xs: []u8) *u8 {
    std.debug.assert(xs.len > 0);
    return &xs[0];
}

/// A callee's result borrows from its argument, ...
fn throughCall(gpa: Allocator) !u8 {
    // expect: 141:5: error: 'buf' is freed while 'p' still borrows from it
    // expect: 140:15: note: borrowed here
    // expect: 142:12: note: 'p' is used later here
    const buf = try gpa.alloc(u8, 4);
    @memset(buf, 1);
    const p = first(buf);
    gpa.free(buf);
    return p.*;
}

const Cursor = struct { at: []const u8 };

/// ... and so does a struct with a pointer into it.
fn throughStruct(gpa: Allocator) !usize {
    // expect: 154:5: error: 'buf' is freed while 'cursor.at' still borrows from it
    // expect: 153:37: note: borrowed here
    // expect: 155:12: note: 'cursor' is used later here
    const buf = try gpa.alloc(u8, 4);
    const cursor: Cursor = .{ .at = buf[1..] };
    gpa.free(buf);
    return cursor.at.len;
}

/// Spec scenario "Pointer to a local returned".
fn local(n: usize) []const u8 {
    // expect: 165:5: error: the returned value points into 'buf', which ends when 'local' returns
    // expect: 165:12: note: borrowed here
    std.debug.assert(n < 16);
    var buf: [16]u8 = undefined;
    @memset(&buf, 0);
    return buf[0..n];
}

fn keepLocal(out: *[]const u8) void {
    // expect: 173:1: error: 'buf' ends while 'out' still points into it
    // expect: 172:13: note: borrowed here
    var buf = [_]u8{ 1, 2, 3 };
    out.* = &buf;
}

fn keepFreed(gpa: Allocator, list: *ArrayList([]const u8)) !void {
    // expect: 181:5: error: 'buf' is freed while 'list' still borrows from it
    // expect: 180:9: note: borrowed here
    const buf = try gpa.dupe(u8, "x");
    errdefer gpa.free(buf);
    try list.append(gpa, buf);
    gpa.free(buf);
}

/// Spec scenario "Ambiguous source".
fn unclear(a: []const u8, b: []const u8) []const u8 {
    // expect: 185:4: error: the result of 'unclear' may point into 'a' or 'b': say which with '//@ ensures |r| borrows(r, a)' or '//@ ensures |r| borrows(r, b)', or both
    return if (a.len < b.len) b else a;
}

/// The line may name one, ...
//@ ensures |r| borrows(r, a)
fn longest(a: []const u8, b: []const u8) []const u8 {
    return if (a.len < b.len) a else a[0..b.len];
}

/// ... or a line each for more, ...
//@ ensures |r| borrows(r, a)
//@ ensures |r| borrows(r, b)
//@ ensures |r| r.len >= a.len
fn longer(a: []const u8, b: []const u8) []const u8 {
    // expect: 206:17: error: cannot prove that the result borrows from 'a': it may point into 'b'
    return if (a.len < b.len) b else a;
}

/// ... and is proven.
//@ ensures |r| borrows(r, a)
fn wrongSource(a: []const u8, b: []const u8) []const u8 {
    return if (a.len < b.len) b else a;
}

/// Spec scenario "Caller keeps the source alive".
fn callerFrees(gpa: Allocator) !usize {
    // expect: 220:5: error: 'a' is freed while 'r' still borrows from it
    // expect: 219:15: note: borrowed here
    // expect: 221:12: note: 'r' is used later here
    const b = try gpa.dupe(u8, "ab");
    defer gpa.free(b);
    const a = try gpa.dupe(u8, "abc");
    const r = longest(a, b);
    gpa.free(a);
    return r.len;
}

fn callerFreesOther(gpa: Allocator) !usize {
    const a = try gpa.dupe(u8, "abc");
    defer gpa.free(a);
    const b = try gpa.dupe(u8, "ab");
    const r = longest(a, b);
    gpa.free(b);
    return r.len;
}

/// A `trusted` function has nothing else to say it.
//@ trusted
//@ ensures |r| borrows(r, xs)
fn middle(xs: []const u8) []const u8 {
    return xs[xs.len / 2 ..];
}

fn trustedBorrow(gpa: Allocator) !usize {
    // expect: 247:5: error: 'a' is freed while 'r' still borrows from it
    // expect: 246:15: note: borrowed here
    // expect: 248:12: note: 'r' is used later here
    // expect: 251:17: error: 'borrows' takes the name after 'ensures' and a parameter, as in '//@ ensures |r| borrows(r, p)'
    const a = try gpa.dupe(u8, "abc");
    const r = middle(a);
    gpa.free(a);
    return r.len;
}

//@ ensures |r| borrows(r, c)
fn noParameter(a: []const u8) []const u8 {
    return a;
}

/// An optional or an error union is one with a payload.
fn find(xs: []const u8, ys: []const u8) ?*const u8 {
    // expect: 257:4: error: the result of 'find' may point into 'xs' or 'ys': say which with '//@ ensures |r| borrows(r, xs)' or '//@ ensures |r| borrows(r, ys)', or both
    if (xs.len > 0) return &xs[0];
    if (ys.len > 0) return &ys[0];
    return null;
}

const Entry = struct { name: []const u8 = "", link: []const u8 = "", size: u64 = 0 };

fn fill(buf: []u8) ![]const u8 {
    if (buf.len == 0) return error.Empty;
    buf[0] = 1;
    return buf[0..1];
}

/// Only the part that borrows counts: another value ends its borrow, ...
fn refilled(n: usize, one: []u8, two: []u8) !usize {
    var entry: Entry = .{};
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (i > 3) entry.name = try fill(one) else entry.link = try fill(two);
        if (entry.size == 0) entry.size = 1;
    }
    return entry.name.len +| entry.link.len;
}

/// ... and the other parts are no use of it.
fn otherParts(buf: []u8, other: []u8) !u64 {
    var entry: Entry = .{ .size = 3 };
    entry.name = try fill(buf);
    entry.link = try fill(other);
    if (buf.len > 0) buf[0] = 2;
    return entry.size +| entry.link.len;
}

fn samePart(buf: []u8) !usize {
    // expect: 298:13: error: 'buf' changes while 'entry.name' still borrows from it
    // expect: 297:22: note: borrowed here
    // expect: 299:12: note: 'entry' is used later here
    var entry: Entry = .{};
    entry.name = try fill(buf);
    _ = try fill(buf);
    return entry.name.len;
}

fn inArray(buf: []u8) !u8 {
    // expect: 307:13: error: 'buf' changes while 'names' still borrows from it
    // expect: 306:41: note: borrowed here
    // expect: 308:17: note: 'names' is used later here
    const names: [2][]const u8 = .{ try fill(buf), "b" };
    _ = try fill(buf);
    const one = names[0];
    if (one.len == 0) return 0;
    return one[0];
}

fn entryOf(name: []const u8, link: []const u8) Entry {
    return .{ .name = name, .link = link };
}

/// A result borrows part by part.
fn partOfResult(name: []u8, link: []u8) !usize {
    const entry = entryOf(name, link);
    _ = try fill(link);
    return entry.name.len;
}

fn samePartOfResult(name: []u8, link: []u8) !usize {
    // expect: 329:13: error: 'name' changes while 'entry.name' still borrows from it
    // expect: 328:19: note: borrowed here
    // expect: 330:12: note: 'entry' is used later here
    const entry = entryOf(name, link);
    _ = try fill(name);
    return entry.name.len;
}

const Index = enum(u32) { none = 0, _ };
const Pair = packed struct(u32) { a: u16, b: u16 };

const Table = struct {
    names: ArrayList(u8) = .empty,

    fn at(t: *Table) Index {
        _ = t.names.items.len;
        return .none;
    }

    fn pair(t: *Table) Pair {
        return .{ .a = @truncate(t.names.items.len), .b = 0 };
    }
};

/// An index and a packed struct hold no pointer.
fn indexOf(gpa: Allocator, t: *Table) !bool {
    const i = t.at();
    const p = t.pair();
    try t.names.append(gpa, 1);
    return i == .none and p.a == 0;
}

test "borrows" {
    const gpa = std.testing.allocator;
    try oneByOne(gpa);
    try overlapping(gpa);
    _ = shared("abcdefgh");
    _ = try byValue(gpa);
    var list: ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    _ = try itemsAgain(gpa, &list);
    _ = longest("a", "b");
    _ = longer("a", "b");
    _ = try callerFreesOther(gpa);
    _ = unclear("a", "b");
    _ = wrongSource("a", "b");
    _ = noParameter("a");
    _ = find("a", "b");
    var one = "abc".*;
    var two = "def".*;
    _ = try refilled(2, &one, &two);
    _ = try otherParts(&one, &two);
    _ = try samePart(&one);
    _ = try inArray(&one);
    _ = try partOfResult(&one, &two);
    _ = try samePartOfResult(&one, &two);
    var table: Table = .{};
    defer table.names.deinit(gpa);
    _ = try indexOf(gpa, &table);
    // The others use memory that is gone.
    _ = &.{ &dangling, &items, &itemsAcross, &localItems, &whileOver, &throughCall, &throughStruct, &local, &keepLocal, &keepFreed, &callerFrees, &trustedBorrow };
}
// expect: 236:1: note: 'middle' is trusted: zct does not check its body
// expect: 246:15: note: 'middle' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
