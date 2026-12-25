//@ check
//! Values that more than one part of another one holds, and values that a
//! function keeps on some paths (ownership spec, "Values kept and shared").

const std = @import("std");
const Allocator = std.mem.Allocator;

const Key = enum { primary, other };
const Screen = struct { n: u32 };

/// Spec scenario "Two fields that hold one value".
const Set = struct {
    active: *Screen,
    all: std.EnumMap(Key, *Screen),

    fn init(gpa: Allocator) !Set {
        const screen = try gpa.create(Screen);
        errdefer gpa.destroy(screen);
        screen.* = .{ .n = 1 };
        return .{ .active = screen, .all = .init(.{ .primary = screen }) };
    }

    fn deinit(s: *Set, gpa: Allocator) void {
        var it = s.all.iterator();
        while (it.next()) |e| gpa.destroy(e.value.*);
    }
};

fn may() !void {}

fn screens(gpa: Allocator) !u32 {
    var s: Set = try .init(gpa);
    defer s.deinit(gpa);
    try may();
    return s.active.n;
}

fn screensDropped(gpa: Allocator) !u32 {
    // expect: 44:5: error: leak: 's' is not deinitialized if this fails
    // expect: 43:24: note: 's' is made here
    // expect: 45:5: error: leak: 's' is not deinitialized before this return
    // expect: 43:24: note: 's' is made here
    const s: Set = try .init(gpa);
    try may();
    return s.active.n;
}

/// Spec scenario "Container with an allocator of its own".
fn scanned(gpa: Allocator, text: []const u8) !u32 {
    var scanner: std.json.Scanner = .initCompleteInput(gpa, text);
    defer scanner.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return std.json.parseFromTokenSourceLeaky(u32, arena.allocator(), &scanner, .{});
}

const Pool = struct {
    gpa: Allocator,
    free: [2][]u8 = undefined,
    len: usize = 0,

    /// Spec scenario "Freed or kept".
    fn release(p: *Pool, buf: []u8) void {
        if (p.len >= p.free.len) return p.gpa.free(buf);
        p.free[p.len] = buf;
        p.len += 1;
    }

    /// It neither frees nor keeps it on the last path.
    fn releaseSome(p: *Pool, buf: []u8) void {
        // expect: 70:8: error: 'releaseSome' uses up 'buf' on some paths only, so its caller cannot know who owns it
        if (p.len == p.free.len) return;
        p.gpa.free(buf);
    }
};

/// Spec scenario "Function that a thread starts with".
fn started(io: std.Io, gpa: Allocator) !void {
    const text = try gpa.dupe(u8, "x");
    var future = io.async(finish, .{ gpa, text });
    future.await(io);
}

fn finish(gpa: Allocator, text: []u8) void {
    gpa.free(text);
}

/// Spec scenario "Buffer with an allocator behind it".
fn first(gpa: Allocator) !usize {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var buf: [8]u8 = undefined;
    var state: std.heap.BufferFirstAllocator = .init(&buf, arena.allocator());
    const text = try state.allocator().dupe(u8, "x");
    return text.len;
}

fn firstDropped(gpa: Allocator) !usize {
    // expect: 104:5: error: leak: 'text' is not freed before this return
    // expect: 103:22: note: 'text' is allocated here
    var buf: [8]u8 = undefined;
    var state: std.heap.BufferFirstAllocator = .init(&buf, gpa);
    const text = try state.allocator().dupe(u8, "x");
    return text.len;
}

test "kept and shared values" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(1, try screens(gpa));
    try std.testing.expectEqual(7, try scanned(gpa, "7"));
    var pool: Pool = .{ .gpa = gpa };
    for (0..3) |_| pool.release(try gpa.alloc(u8, 1));
    for (pool.free) |buf| gpa.free(buf);
    try started(std.testing.io, gpa);
    try std.testing.expectEqual(1, try first(gpa));
    _ = &.{ &screensDropped, &Pool.releaseSome, &firstDropped };
}
// expect: 20:44: note: '.init' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 24:18: note: 's.all.iterator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 25:16: note: 'it.next' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 50:37: note: '.initCompleteInput' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 51:11: note: 'scanner.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 54:12: note: 'std.json.parseFromTokenSourceLeaky' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 80:18: note: 'io.async' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 81:5: note: 'future.await' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 94:22: note: 'state.allocator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 20:44: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 24:18: note: 's.all.iterator' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 25:16: note: 'it.next' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 50:37: note: '.initCompleteInput' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 54:12: note: 'std.json.parseFromTokenSourceLeaky' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 80:18: note: 'io.async' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 81:5: note: 'future.await' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 93:48: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 94:22: note: 'state.allocator' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
