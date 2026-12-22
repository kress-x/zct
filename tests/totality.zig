//! Which functions zct proves total: those without an unmeasured loop
//! whose recursion, if any, goes through measured checked functions only.

const std = @import("std");
const zct = @import("zct");
const totality = zct.totality;

const Kind = struct { total: bool, recursive: bool };

/// Classifies `source` and checks each named function's kind.
fn expectKinds(source: [:0]const u8, expected: []const struct { []const u8, Kind }) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree = try std.zig.Ast.parse(a, source, .{});
    var messages: std.ArrayList(zct.source.Message) = .empty;
    const blocks = try zct.annotations.scan(a, tree, &messages);
    try std.testing.expectEqual(0, messages.items.len);
    const classification = try totality.classify(a, tree, blocks);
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

test "calls only count as recursive within one cycle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree = try std.zig.Ast.parse(a,
        \\//@ check
        \\//@ decreases n
        \\fn down(n: u32) u32 {
        \\    if (n == 0) return 0;
        \\    return down(n - 1) +% leaf();
        \\}
        \\fn leaf() u32 {
        \\    return 1;
        \\}
    , .{});
    var messages: std.ArrayList(zct.source.Message) = .empty;
    const blocks = try zct.annotations.scan(a, tree, &messages);
    const classification = try totality.classify(a, tree, blocks);
    try std.testing.expectEqual(1, classification.recursive_calls.len);
    const call = classification.recursive_calls[0];
    try std.testing.expectEqualStrings("down", classification.functions[call.caller].name);
    try std.testing.expectEqualStrings("down", classification.functions[call.callee].name);
}
