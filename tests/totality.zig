//! Which functions zct proves total: those without an unmeasured loop
//! whose recursion, if any, goes through measured checked functions only.

const std = @import("std");
const zct = @import("zct");
const totality = zct.totality;

const Kind = struct { total: bool, recursive: bool };

fn classify(a: std.mem.Allocator, sources: []const [:0]const u8, imports: []const []const totality.Import) ![]const totality.Classification {
    const inputs = try a.alloc(totality.Input, sources.len);
    var messages: std.ArrayList(zct.source.Message) = .empty;
    for (sources, inputs, 0..) |source, *input, i| {
        const tree = try std.zig.Ast.parse(a, source, .{});
        input.* = .{ .tree = tree, .blocks = try zct.annotations.scan(a, tree, &messages), .imports = if (imports.len > 0) imports[i] else &.{} };
    }
    try std.testing.expectEqual(0, messages.items.len);
    return totality.classifyAll(a, inputs);
}

/// Classifies `source` and checks each named function's kind.
fn expectKinds(source: [:0]const u8, expected: []const struct { []const u8, Kind }) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const classification = (try classify(a, &.{source}, &.{}))[0];
    for (expected) |entry| {
        const name, const kind = entry;
        const function = for (classification.functions) |f| {
            if (std.mem.eql(u8, f.name, name)) break f;
        } else return error.TestUnexpectedResult;
        errdefer std.debug.print("function '{s}'\n", .{name});
        try std.testing.expectEqual(kind, Kind{ .total = function.total, .recursive = function.recursive });
    }
}

test "a function without loops or recursion is total" {
    try expectKinds(
        \\//@ check
        \\fn add(a: u32, b: u32) u32 {
        \\    return a +% b;
        \\}
    , &.{.{ "add", .{ .total = true, .recursive = false } }});
}

test "measured self-recursion is total and unmeasured recursion is not" {
    try expectKinds(
        \\//@ check
        \\//@ decreases n
        \\fn down(n: u32) u32 {
        \\    if (n == 0) return 0;
        \\    return down(n - 1);
        \\}
        \\fn spin(n: u32) u32 {
        \\    return spin(n);
        \\}
    , &.{
        .{ "down", .{ .total = true, .recursive = true } },
        .{ "spin", .{ .total = false, .recursive = true } },
    });
}

test "a while loop needs a measure and a for loop over a slice does not" {
    try expectKinds(
        \\//@ check
        \\fn forever() void {
        \\    while (true) {}
        \\}
        \\fn bounded(n: u32) void {
        \\    var i: u32 = 0;
        \\    //@ decreases n - i
        \\    while (i < n) : (i += 1) {}
        \\}
        \\fn each(xs: []const u8) usize {
        \\    var r: usize = 0;
        \\    for (xs) |_| r += 1;
        \\    return r;
        \\}
        \\fn upTo(n: usize) void {
        \\    for (0..n) |_| {}
        \\}
        \\fn open() void {
        \\    for (0..) |_| {}
        \\}
    , &.{
        .{ "forever", .{ .total = false, .recursive = false } },
        .{ "bounded", .{ .total = true, .recursive = false } },
        .{ "each", .{ .total = true, .recursive = false } },
        .{ "upTo", .{ .total = true, .recursive = false } },
        .{ "open", .{ .total = false, .recursive = false } },
    });
}

test "mutual recursion is total only when every function in the cycle has a measure" {
    try expectKinds(
        \\//@ check
        \\//@ decreases n
        \\fn isEven(n: u32) bool {
        \\    if (n == 0) return true;
        \\    return isOdd(n - 1);
        \\}
        \\//@ decreases n
        \\fn isOdd(n: u32) bool {
        \\    if (n == 0) return false;
        \\    return isEven(n - 1);
        \\}
        \\//@ decreases n
        \\fn ping(n: u32) u32 {
        \\    if (n == 0) return 0;
        \\    return pong(n - 1);
        \\}
        \\fn pong(n: u32) u32 {
        \\    if (n == 0) return 0;
        \\    return ping(n - 1);
        \\}
        \\fn caller(n: u32) bool {
        \\    return isEven(n);
        \\}
    , &.{
        .{ "isEven", .{ .total = true, .recursive = true } },
        .{ "isOdd", .{ .total = true, .recursive = true } },
        .{ "ping", .{ .total = false, .recursive = true } },
        .{ "pong", .{ .total = false, .recursive = true } },
        .{ "caller", .{ .total = true, .recursive = false } },
    });
}

test "a trusted function in a cycle makes the cycle partial" {
    try expectKinds(
        \\//@ check
        \\//@ decreases n
        \\fn outer(n: u32) u32 {
        \\    if (n == 0) return 0;
        \\    return helper(n - 1);
        \\}
        \\//@ trusted
        \\//@ decreases n
        \\fn helper(n: u32) u32 {
        \\    return outer(n);
        \\}
    , &.{
        .{ "outer", .{ .total = false, .recursive = true } },
        .{ "helper", .{ .total = false, .recursive = true } },
    });
}

/// Checks which functions of `sources` are pure, by name, and the names of
/// those that the calls of the first file which may not end lack a measure
/// for.
fn expectCalls(sources: []const [:0]const u8, imports: []const []const totality.Import, pure: []const struct { []const u8, bool }, endless: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const first = (try classify(arena.allocator(), sources, imports))[0];
    for (pure) |entry| {
        for (first.functions) |f| {
            if (!std.mem.eql(u8, f.name, entry[0])) continue;
            errdefer std.debug.print("function '{s}'\n", .{f.name});
            try std.testing.expectEqual(entry[1], f.pure);
            break;
        } else return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(endless.len, first.endless.len);
    for (endless, first.endless) |name, call| try std.testing.expectEqualStrings(name, call.unmeasured.name);
}

test "calls only count as recursive within one cycle, and only a measure or a proof says that they end" {
    try expectCalls(&.{
        \\//@ check
        \\//@ decreases n
        \\fn down(n: u32) u32 {
        \\    if (n == 0) return 0;
        \\    return down(n - 1) +% leaf();
        \\}
        \\fn leaf() u32 {
        \\    return 1;
        \\}
        \\fn spin(n: u32) u32 {
        \\    return spin(n);
        \\}
        \\//@ decreases n
        \\fn ping(n: u32) u32 {
        \\    return pong(n);
        \\}
        \\fn pong(n: u32) u32 {
        \\    return ping(n);
        \\}
        \\//@ law
        \\fn circular(n: u32) void {
        \\    //@ circular(n);
        \\    _ = n;
        \\}
    }, &.{}, &.{ .{ "down", true }, .{ "spin", true } }, &.{ "pong", "circular" });
}

test "a proof that code needs may not need that code, in any file" {
    try expectCalls(&.{
        \\const laws = @import("laws.zig");
        \\//@ check
        \\fn answer(x: u32) u32 {
        \\    //@ laws.positive(x);
        \\    return x;
        \\}
        ,
        \\const code = @import("code.zig");
        \\//@ law
        \\fn positive(x: u32) void {
        \\    assert(code.answer(x) > 0);
        \\}
    }, &.{ &.{.{ .name = "laws.zig", .unit = 1 }}, &.{.{ .name = "code.zig", .unit = 0 }} }, &.{.{ "answer", true }}, &.{"positive"});
}

test "a function is pure when its result depends on its arguments and the memory they reach" {
    try expectCalls(&.{
        \\const std = @import("std");
        \\const mem = std.mem;
        \\const util = @import("util.zig");
        \\var counter: u32 = 0;
        \\const limit: u32 = 9;
        \\const Box = struct {
        \\    x: u32,
        \\    const Self = @This();
        \\    fn get(b: Box) u32 {
        \\        return b.x;
        \\    }
        \\    fn twice(self: *const Self) u32 {
        \\        return self.get() + self.get();
        \\    }
        \\};
        \\fn same(a: []const u8, b: []const u8) bool {
        \\    return mem.eql(u8, a, b) and limit > 3;
        \\}
        \\fn count() u32 {
        \\    counter += 1;
        \\    return counter;
        \\}
        \\fn through() u32 {
        \\    return count();
        \\}
        \\fn garbage() u32 {
        \\    const x: u32 = undefined;
        \\    return x;
        \\}
        \\fn now() i64 {
        \\    return std.time.timestamp();
        \\}
        \\fn called(f: *const fn () u32) u32 {
        \\    return f();
        \\}
        \\fn listed(list: anytype) u32 {
        \\    return list.get();
        \\}
        \\fn frame() usize {
        \\    return @returnAddress();
        \\}
        \\fn outside(x: u32) u32 {
        \\    return util.half(x);
        \\}
        \\fn outsideVariable() u32 {
        \\    return util.total;
        \\}
        ,
        \\pub var total: u32 = 0;
        \\pub fn half(x: u32) u32 {
        \\    return x / 2;
        \\}
    }, &.{ &.{.{ .name = "util.zig", .unit = 1 }}, &.{} }, &.{
        .{ "get", true },      .{ "twice", true },    .{ "same", true },    .{ "count", false },
        .{ "through", false }, .{ "garbage", false }, .{ "now", false },    .{ "called", false },
        .{ "listed", false },  .{ "frame", false },   .{ "outside", true }, .{ "outsideVariable", false },
    }, &.{});
}
