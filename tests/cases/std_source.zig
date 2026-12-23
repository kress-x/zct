//! zct reads the types of the standard library in its source, and what a
//! function outside the contract table takes and returns. A call of one is
//! an unchecked call: zct knows nothing of its result but the type.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// `startsWith` returns a `bool`, and takes `const` slices, so that it
/// changes nothing.
fn prefix(xs: []u8, ys: []const u8) u8 {
    if (xs.len == 0) return 0;
    const before = xs[0];
    if (!std.mem.startsWith(u8, xs, ys)) return 1;
    assert(xs[0] == before);
    return before;
}

/// ... but `reverse` may write to what it takes.
fn reversed(xs: []u8) void {
    // expect: 27:5: error: cannot prove xs[0] == before (assert)
    // expect: 27:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 27:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    std.mem.reverse(u8, xs);
    assert(xs.len > 0);
    assert(xs[0] == before);
}

/// The payload is a `u8`, which `T` stands for in the declaration.
fn parsed(text: []const u8) !u8 {
    // expect: 37:14: error: cannot prove n + 1 <= 255 (u8 overflow)
    // expect: 37:14: note: known facts: n >= 0, n <= 255
    // expect: 37:14: note: the facts allow n = 255
    // expect: 37:14: note: to fix: assert a bound at the start of the function, or use '+%'
    const n = try std.fmt.parseInt(u8, text, 10);
    return n + 1;
}

/// The fields of a struct of the library.
fn seconds(day: std.time.epoch.DaySeconds) u17 {
    // expect: 46:21: error: cannot prove day.secs + 1 <= 131071 (u17 overflow)
    // expect: 46:21: note: known facts: day.secs >= 0, day.secs <= 131071
    // expect: 46:21: note: the facts allow day.secs = 131071
    // expect: 46:21: note: to fix: assert a bound at the start of the function, or use '+%'
    return day.secs + 1;
}

/// A type that a generic function of the library returns, and its methods.
fn firstWord(text: []const u8) usize {
    // expect: 57:22: error: cannot prove first.len + 1 <= 18446744073709551615 (usize overflow)
    // expect: 57:22: note: known facts: first.len >= 0, first.len <= 18446744073709551615
    // expect: 57:22: note: the facts allow first.len = 18446744073709551615
    // expect: 57:22: note: to fix: assert a bound at the start of the function, or use '+%'
    var words = std.mem.splitScalar(u8, text, ' ');
    const first = words.next() orelse return 0;
    return first.len + 1;
}

/// The variants of an enum of the library.
fn sign(order: std.math.Order) i8 {
    return switch (order) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

/// Methods of structs that the table declares only in part, ...
fn removed(gpa: std.mem.Allocator, list: *std.ArrayList(u8)) !u8 {
    const all = try gpa.dupeSentinel(u8, list.items, 0);
    defer gpa.free(all);
    const copy = try list.clone(gpa);
    list.* = copy;
    return list.orderedRemove(0) / 2;
}

/// ... and one that it has.
fn grown(gpa: std.mem.Allocator, xs: []u8) ![]u8 {
    const ys = try gpa.realloc(xs, 4);
    ys[3] = 0;
    return ys;
}

test "each function runs on values that do not trap" {
    const expectEqual = std.testing.expectEqual;
    var xs = [_]u8{ 1, 2, 1 };
    try expectEqual(1, prefix(&xs, &.{1}));
    reversed(&xs);
    try expectEqual(8, try parsed("7"));
    try expectEqual(1, seconds(.{ .secs = 0 }));
    try expectEqual(4, firstWord("one two"));
    try expectEqual(-1, sign(.lt));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var list: std.ArrayList(u8) = .empty;
    try list.append(gpa, 6);
    try expectEqual(3, try removed(gpa, &list));
    const ys = try grown(gpa, try gpa.alloc(u8, 1));
    try expectEqual(0, ys[3]);
}
// expect: 13:10: note: 'std.mem.startsWith' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 25:5: note: 'std.mem.reverse' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 36:19: note: 'std.fmt.parseInt' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 55:17: note: 'std.mem.splitScalar' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 56:19: note: 'words.next' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 71:21: note: 'gpa.dupeSentinel' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 73:22: note: 'list.clone' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 75:12: note: 'list.orderedRemove' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 55:17: note: 'std.mem.splitScalar' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 56:19: note: 'words.next' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 73:22: note: 'list.clone' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
