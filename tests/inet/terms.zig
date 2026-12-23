//! When two core terms are the same normal form.

const std = @import("std");
const zct = @import("zct");

fn same(a: []const u8, b: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: zct.core.Core = .init(arena.allocator());
    return zct.inet.terms.same(&c, try zct.syntax.parse(&c, a), try zct.syntax.parse(&c, b));
}

test "terms that differ in the names of binders are the same" {
    try std.testing.expect(try same("|x| x", "|y| y"));
    try std.testing.expect(try same("(x: Int) -> le(x, 1)", "(y: Int) -> le(y, 1)"));
    try std.testing.expect(try same("switch (.a(1), |x| Int) { .a => |y| y }", "switch (.a(1), |z| Int) { .a => |w| w }"));
}

test "terms that differ in anything else are not" {
    for ([_][2][]const u8{
        .{ "Type", "Type1" },
        .{ "1", "2" },
        .{ "add", "sub" },
        .{ "|x| |y| x", "|x| |y| y" },
        .{ "Int -> Int", "Int -> Type" },
        .{ "(1 x: Int) -> Int", "(0 x: Int) -> Int" },
        .{ "le(1, 2)", "le(1, 3)" },
        .{ "le(1, 2)", "lt(1, 2)" },
        .{ "let x = 1; x", "let x = 2; x" },
        .{ ".{ .a = 1 }", ".{ .b = 1 }" },
        .{ ".{ .a = 1 }", ".{ .a = 1, .b = 1 }" },
        .{ "struct { a: Int }", "union(enum) { a: Int }" },
        .{ ".a(1)", ".b(1)" },
        .{ ".a(1)", ".a(2)" },
        .{ "|r| r.a", "|r| r.b" },
        .{ "rec f: Int -> Int = |n| f(n)", "rec f: Int -> Int decreases |n| n = |n| f(n)" },
        .{ "|s| switch (s, |x| Int) { .a => 1 }", "|s| switch (s, |x| Int) { .a => 2 }" },
        .{ "|s| switch (s, |x| Int) { .a => 1 }", "|s| switch (s, |x| Type) { .a => 1 }" },
        .{ "|s| switch (s, |x| Int) { .a => 1 }", "|s| switch (0 s, |x| Int) { .a => 1 }" },
    }) |pair| {
        try std.testing.expect(!try same(pair[0], pair[1]));
    }
}
