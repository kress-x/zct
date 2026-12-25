//! Resources (ownership spec, "Resources", "defer and errdefer run on exit
//! paths", "No use after a resource is used up" and "Specs do not use up
//! resources"): what a function allocates or what has a `deinit` is used up
//! exactly once on every path.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

fn parse(xs: []const u8) !void {
    if (xs.len == 0) return error.Empty;
}

/// Spec scenario "Missing free".
fn missing(gpa: Allocator, n: usize) !usize {
    // expect: 19:5: error: leak: 'buf' is not freed before this return
    // expect: 18:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, n);
    return if (buf.len == 0) 0 else buf[0];
}

/// Spec scenario "Leak on an error path".
fn onError(gpa: Allocator, n: usize) ![]u8 {
    // expect: 27:5: error: leak: 'buf' is not freed if this fails
    // expect: 26:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, n);
    try parse(buf);
    return buf;
}

/// Spec scenario "errdefer covers the error path only".
fn covered(gpa: Allocator, n: usize) ![]u8 {
    const buf = try gpa.alloc(u8, n);
    errdefer gpa.free(buf);
    try parse(buf);
    return buf;
}

fn deferred(gpa: Allocator, n: usize) !void {
    const buf = try gpa.alloc(u8, n);
    defer gpa.free(buf);
    try parse(buf);
}

/// Spec scenario "Container without deinit".
fn noDeinit(gpa: Allocator) !void {
    // expect: 51:1: error: leak: 'list' is not deinitialized before it goes out of scope
    // expect: 49:32: note: 'list' is made here
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
}

/// A list that nothing grew owns nothing, and nor does one whose first
/// `append` failed.
fn unused(gpa: Allocator, grow: bool) !void {
    var list: ArrayList(u32) = .empty;
    if (!grow) return;
    try list.append(gpa, 1);
    list.deinit(gpa);
}

const Parser = struct {
    buf: []u8,

    fn init(gpa: Allocator) !Parser {
        return .{ .buf = try gpa.alloc(u8, 8) };
    }

    fn deinit(p: *Parser, gpa: Allocator) void {
        gpa.free(p.buf);
        p.* = undefined;
    }
};

/// Spec scenario "User type with deinit".
fn parserLeak(gpa: Allocator) !usize {
    // expect: 80:5: error: leak: 'p' is not deinitialized before this return
    // expect: 79:19: note: 'p' is made here
    const p = try Parser.init(gpa);
    return p.buf.len;
}

fn parserRight(gpa: Allocator) !usize {
    var p = try Parser.init(gpa);
    defer p.deinit(gpa);
    return p.buf.len;
}

/// Spec scenario "Double free".
fn twice(gpa: Allocator, n: usize) !void {
    // expect: 95:5: error: double free: 'buf' is already freed
    // expect: 94:5: note: 'buf' is freed here
    const buf = try gpa.alloc(u8, n);
    gpa.free(buf);
    gpa.free(buf);
}

fn deferredTwice(gpa: Allocator) !void {
    // expect: 102:11: error: double free: 'buf' is already freed
    // expect: 103:5: note: 'buf' is freed here
    const buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    gpa.free(buf);
}

/// The `errdefer` does not run here, but the `defer` does.
fn returnedAndFreed(gpa: Allocator) ![]u8 {
    // expect: 113:5: error: use after free: 'buf' is already freed
    // expect: 112:11: note: 'buf' is freed here
    const buf = try gpa.alloc(u8, 4);
    errdefer gpa.free(buf);
    defer gpa.free(buf);
    return buf;
}

fn deinitTwice(gpa: Allocator) !void {
    // expect: 121:5: error: double free: 'p' is already deinitialized
    // expect: 120:5: note: 'p' is deinitialized here
    var p = try Parser.init(gpa);
    p.deinit(gpa);
    p.deinit(gpa);
}

/// Spec scenario "Use after free".
fn after(gpa: Allocator) !u8 {
    // expect: 130:12: error: use after free: 'buf' is already freed
    // expect: 129:5: note: 'buf' is freed here
    const buf = try gpa.alloc(u8, 4);
    gpa.free(buf);
    return buf[0];
}

/// Spec scenario "Copy then deinit both".
fn copyBoth(gpa: Allocator) !void {
    // expect: 141:5: error: double free: 'list' is already deinitialized
    // expect: 140:5: note: 'list' is deinitialized here
    var list: ArrayList(u32) = .empty;
    try list.append(gpa, 1);
    var b = list;
    b.deinit(gpa);
    list.deinit(gpa);
}

/// Spec scenario "Resource in an ensures line": the promise names the
/// result, and does not use it up.
//@ ensures |r| r.len == n
fn sized(gpa: Allocator, n: usize) ![]u8 {
    return gpa.alloc(u8, n);
}

fn sizedLeak(gpa: Allocator) !usize {
    // expect: 155:5: error: leak: 'buf' is not freed before this return
    // expect: 154:21: note: 'buf' is allocated here
    const buf = try sized(gpa, 4);
    return if (buf.len == 0) 0 else buf[0];
}

/// A resource that only some path uses up leaks on the others, ...
fn sometimes(gpa: Allocator, c: bool) !void {
    // expect: 164:1: error: leak: 'buf' is not freed before it goes out of scope
    // expect: 162:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, 4);
    if (c) gpa.free(buf);
}

/// ... and a loop may use it up twice, or skip its end.
fn inLoop(gpa: Allocator, n: usize) !void {
    // expect: 174:30: error: double free: 'buf' is already freed
    // expect: 174:30: note: 'buf' is freed here
    // expect: 175:1: error: leak: 'buf' is not freed before it goes out of scope
    // expect: 172:21: note: 'buf' is allocated here
    const buf = try gpa.alloc(u8, 4);
    var i: usize = 0;
    while (i < n) : (i += 1) gpa.free(buf);
}

fn skipped(gpa: Allocator, n: usize) !void {
    // expect: 183:21: error: leak: 'buf' is not freed before this jump
    // expect: 182:25: note: 'buf' is allocated here
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const buf = try gpa.alloc(u8, 4);
        if (i == 3) continue;
        gpa.free(buf);
    }
}

fn eachRound(gpa: Allocator, n: usize) !void {
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const buf = try gpa.alloc(u8, 4);
        defer gpa.free(buf);
        if (i == 3) continue;
        if (i == 5) break;
    }
}

/// An assignment may drop the last name of one, ...
fn overwritten(gpa: Allocator) !void {
    // expect: 204:5: error: leak: 'buf' is not freed before this assignment drops it
    // expect: 202:19: note: 'buf' is allocated here
    var buf = try gpa.alloc(u8, 1);
    defer gpa.free(buf);
    buf = gpa.alloc(u8, 2) catch return;
}

fn nulled(gpa: Allocator) !void {
    // expect: 211:5: error: leak: 'buf' is not freed before this assignment drops it
    // expect: 210:26: note: 'buf' is allocated here
    var buf: ?[]u8 = try gpa.alloc(u8, 1);
    buf = null;
}

/// ... but not if another name took it over.
fn swapped(gpa: Allocator) !void {
    var a = try gpa.alloc(u8, 1);
    var b = gpa.alloc(u8, 2) catch |err| {
        gpa.free(a);
        return err;
    };
    const c = a;
    a = b;
    b = c;
    gpa.free(a);
    gpa.free(b);
}

fn grown(gpa: Allocator) !usize {
    var buf = try gpa.alloc(u8, 4);
    defer gpa.free(buf);
    buf = try gpa.realloc(buf, 8);
    return if (buf.len == 0) 0 else buf[0];
}

/// One that no name holds leaks too.
fn unnamed(gpa: Allocator) !usize {
    // expect: 239:5: error: leak: 'gpa.alloc(u8, 3)' is not freed before this return
    // expect: 239:17: note: 'gpa.alloc(u8, 3)' is allocated here
    return (try gpa.alloc(u8, 3)).len;
}

fn both(a: []const u8, b: []const u8) usize {
    return if (a.len == 0) b.len else a[0];
}

fn arguments(gpa: Allocator) !usize {
    // expect: 253:5: error: leak: 'gpa.alloc(u8, 2)' is not freed before this return
    // expect: 253:43: note: 'gpa.alloc(u8, 2)' is allocated here
    // expect: 253:5: error: leak: 'gpa.alloc(u8, 1)' is not freed before this return
    // expect: 253:21: note: 'gpa.alloc(u8, 1)' is allocated here
    // expect: 253:39: error: leak: 'gpa.alloc(u8, 1)' is not freed if this fails
    // expect: 253:21: note: 'gpa.alloc(u8, 1)' is allocated here
    return both(try gpa.alloc(u8, 1), try gpa.alloc(u8, 2));
}

/// An optional may hold one, and its `null` holds none.
fn maybe(gpa: Allocator, c: bool) !?[]u8 {
    if (!c) return null;
    return try gpa.alloc(u8, 4);
}

fn useMaybe(gpa: Allocator, c: bool) !usize {
    const buf = try maybe(gpa, c) orelse return 0;
    defer gpa.free(buf);
    return if (buf.len == 0) 0 else buf[0];
}

fn lateOptional(gpa: Allocator, c: bool) !void {
    var buf: ?[]u8 = null;
    defer if (buf) |b| gpa.free(b);
    if (c) buf = try gpa.alloc(u8, 4);
}

/// The caller owns each field of a result that is one.
const Pair = struct { a: []u8, b: []u8 };

fn pair(gpa: Allocator) !Pair {
    const a = try gpa.alloc(u8, 1);
    errdefer gpa.free(a);
    const b = try gpa.alloc(u8, 2);
    return .{ .a = a, .b = b };
}

fn usePair(gpa: Allocator) !usize {
    const p = try pair(gpa);
    defer gpa.free(p.a);
    defer gpa.free(p.b);
    return p.a.len;
}

fn halfPair(gpa: Allocator) !usize {
    // expect: 296:5: error: leak: 'p.b' is not freed before this return
    // expect: 294:19: note: 'p.b' is allocated here
    const p = try pair(gpa);
    defer gpa.free(p.a);
    return p.b.len;
}

/// What a list holds is the list's to free, once `append` succeeded.
fn lines(gpa: Allocator, n: usize) ![]const []const u8 {
    var out: ArrayList([]const u8) = .empty;
    errdefer {
        for (out.items) |line| gpa.free(line);
        out.deinit(gpa);
    }
    for (0..n) |_| {
        const line = try gpa.dupe(u8, "abc");
        errdefer gpa.free(line);
        try out.append(gpa, line);
    }
    return out.toOwnedSlice(gpa);
}

fn useLines(gpa: Allocator) !usize {
    const all = try lines(gpa, 3);
    defer {
        for (all) |line| gpa.free(line);
        gpa.free(all);
    }
    return if (all.len == 0) 0 else all[0].len;
}

fn lostLine(gpa: Allocator, out: *ArrayList([]const u8)) !void {
    // expect: 327:5: error: leak: 'line' is not freed if this fails
    // expect: 326:22: note: 'line' is allocated here
    const line = try gpa.dupe(u8, "abc");
    try out.append(gpa, line);
}

test "ownership" {
    const gpa = std.testing.allocator;
    gpa.free(try covered(gpa, 2));
    try std.testing.expectError(error.Empty, covered(gpa, 0));
    try deferred(gpa, 1);
    try unused(gpa, false);
    try unused(gpa, true);
    _ = try parserRight(gpa);
    gpa.free(try sized(gpa, 2));
    try eachRound(gpa, 9);
    try swapped(gpa);
    _ = try grown(gpa);
    _ = try useMaybe(gpa, false);
    _ = try useMaybe(gpa, true);
    try lateOptional(gpa, false);
    try lateOptional(gpa, true);
    _ = try usePair(gpa);
    _ = try useLines(gpa);

    // The others leak or free twice.
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const arena = state.allocator();
    _ = try missing(arena, 1);
    _ = try onError(arena, 1);
    try noDeinit(arena);
    _ = try parserLeak(arena);
    _ = try sizedLeak(arena);
    try sometimes(arena, false);
    try inLoop(arena, 0);
    try skipped(arena, 5);
    try overwritten(arena);
    try nulled(arena);
    _ = try unnamed(arena);
    _ = try arguments(arena);
    _ = try halfPair(arena);
    var list: ArrayList([]const u8) = .empty;
    try lostLine(arena, &list);
    _ = &.{ &twice, &deferredTwice, &returnedAndFreed, &deinitTwice, &after, &copyBoth };
}
