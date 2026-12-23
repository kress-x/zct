//! Correct code that an ownership check could take for a bug: errors that
//! code catches and returns, values that others own, and structs that hold
//! pointers into each other.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
fn fromList(gpa: Allocator, list: *std.ArrayList(u8), n: usize) !void {
    try list.ensureUnusedCapacity(gpa, n);
    var a = std.Io.Writer.Allocating.fromArrayList(gpa, list);
    defer list.* = a.toArrayList();
    a.writer.writeByte(1) catch |err| switch (err) {
        error.WriteFailed => |e| return e,
    };
}

fn fixed(source: [:0]const u8) !bool {
    var fba_buf: [1 << 12]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&fba_buf);
    const ast = try std.zig.Ast.parse(fba.allocator(), source, .{});
    return ast.errors.len == 0;
}

const E = error{ OutOfMemory, Other };
fn may(n: usize) E!usize {
    return if (n > 3) error.Other else n;
}

fn rethrown(gpa: Allocator, n: usize) ![]u8 {
    const buf = try gpa.alloc(u8, 3);
    errdefer gpa.free(buf);
    const m = may(n) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.Other => 0,
    };
    if (m > buf.len) return error.Other;
    return buf;
}

fn rethrownWhole(gpa: Allocator, n: usize) ![]u8 {
    const buf = try gpa.alloc(u8, 3);
    errdefer gpa.free(buf);
    const m = may(n) catch |err| return err;
    if (m > buf.len) return error.Other;
    return buf;
}

fn tableOf(s: []const u8) bool {
    const map = std.StaticStringMap(u8).initComptime(.{.{ "a", 1 }});
    return map.has(s);
}

const Ctx = struct {
    vec: [2][]u8 = undefined,
    r: Inner,
    err: bool = false,
};
const Inner = struct { buffer: []u8, end: usize = 0 };
fn vecs(contexts: []Ctx) void {
    for (contexts) |*context| {
        const r = &context.r;
        context.vec[0] = r.buffer;
        if (r.end <= r.buffer.len) context.vec[0] = r.buffer[r.end..];
    }
}

const Bundle = struct {
    bytes: std.ArrayList(u8) = .empty,
    map: std.HashMapUnmanaged(u32, u32, MapContext, 80) = .empty,
    const MapContext = struct {
        cb: *const Bundle,
        pub fn hash(ctx: MapContext, k: u32) u64 {
            return k +| ctx.cb.bytes.items.len;
        }
        pub fn eql(_: MapContext, a: u32, b: u32) bool {
            return a == b;
        }
    };
    fn add(cb: *Bundle, gpa: Allocator, k: u32) !void {
        const e = try cb.map.getOrPutContext(gpa, k, .{ .cb = cb });
        e.value_ptr.* = 0;
    }
};

test "correct code" {
    const gpa = std.testing.allocator;
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    try fromList(gpa, &list, 4);
    try std.testing.expect(try fixed(""));
    gpa.free(try rethrown(gpa, 4));
    try std.testing.expectError(error.Other, rethrownWhole(gpa, 4));
    gpa.free(try rethrown(gpa, 1));
    try std.testing.expect(tableOf("a"));
    var bytes = [_]u8{ 1, 2 };
    var contexts = [_]Ctx{.{ .r = .{ .buffer = &bytes } }};
    vecs(&contexts);
    var bundle: Bundle = .{};
    defer bundle.map.deinit(gpa);
    try bundle.add(gpa, 3);
}
// expect: 9:13: note: 'std.Io.Writer.Allocating.fromArrayList' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 10:20: note: 'a.toArrayList' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 11:5: note: 'a.writer.writeByte' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 18:46: note: '.init' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 19:21: note: 'std.zig.Ast.parse' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 19:39: note: 'fba.allocator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 48:17: note: 'std.StaticStringMap(u8).initComptime' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 49:12: note: 'map.has' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 79:23: note: 'cb.map.getOrPutContext' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 9:13: note: 'std.Io.Writer.Allocating.fromArrayList' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 10:20: note: 'a.toArrayList' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 18:46: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 19:21: note: 'std.zig.Ast.parse' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 79:23: note: 'cb.map.getOrPutContext' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
