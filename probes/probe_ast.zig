const std = @import("std");

/// get : (xs: Slice(u8)) -> (i: Usize) -> (i < len(xs)) -> u8
fn get(xs: []const u8, i: usize) u8 {
    return xs[i];
}

/// double : (n: U32) -> U32
fn double(n: u32) u32 {
    return n * 2;
}

test "runtime: std.zig.Ast gives doc comments per fn decl" {
    const gpa = std.testing.allocator;
    const src: [:0]const u8 = @embedFile("probe_ast.zig");
    var tree = try std.zig.Ast.parse(gpa, src, .{});
    defer tree.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 0), tree.errors.len);
    var found: usize = 0;
    for (tree.rootDecls()) |decl| {
        if (tree.nodeTag(decl) != .fn_decl) continue;
        const first = tree.firstToken(decl);
        var t = first;
        while (t > 0 and tree.tokenTag(t - 1) == .doc_comment) t -= 1;
        while (t < first) : (t += 1) {
            std.debug.print("fn doc: {s}\n", .{tree.tokenSlice(t)});
            found += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), found);
}

fn countDocComments(comptime src: [:0]const u8) usize {
    @setEvalBranchQuota(1_000_000);
    var tok = std.zig.Tokenizer.init(src);
    var n: usize = 0;
    while (true) {
        const t = tok.next();
        if (t.tag == .eof) break;
        if (t.tag == .doc_comment) n += 1;
    }
    return n;
}

test "comptime: embed own source and tokenize it" {
    const n = comptime countDocComments(@embedFile("probe_ast.zig"));
    std.debug.print("comptime doc comments: {d}\n", .{n});
    try std.testing.expect(n >= 2);
}

test "comptime: @typeInfo of a fn has no body" {
    const info = @typeInfo(@TypeOf(get));
    std.debug.print("fn info fields: ", .{});
    inline for (@typeInfo(@TypeOf(info.@"fn")).@"struct".field_names) |f| std.debug.print("{s} ", .{f});
    std.debug.print("\n", .{});
}
