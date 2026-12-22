//! Code whose check must not take time that doubles at each step: this case
//! hangs if it does.
//@ check
const std = @import("std");

/// Each step uses the last one's value twice, so the last value is billions
/// of parts long when written out, in the claim's facts too.
fn wrapped(a0: u64, y: u64) u64 {
    const a1 = a0 -% y;
    const a2 = a1 -% y;
    const a3 = a2 -% y;
    const a4 = a3 -% y;
    const a5 = a4 -% y;
    const a6 = a5 -% y;
    const a7 = a6 -% y;
    const a8 = a7 -% y;
    const a9 = a8 -% y;
    const a10 = a9 -% y;
    const a11 = a10 -% y;
    const a12 = a11 -% y;
    const a13 = a12 -% y;
    const a14 = a13 -% y;
    const a15 = a14 -% y;
    const a16 = a15 -% y;
    const a17 = a16 -% y;
    const a18 = a17 -% y;
    const a19 = a18 -% y;
    const a20 = a19 -% y;
    const a21 = a20 -% y;
    const a22 = a21 -% y;
    const a23 = a22 -% y;
    const a24 = a23 -% y;
    const a25 = a24 -% y;
    const a26 = a25 -% y;
    const a27 = a26 -% y;
    const a28 = a27 -% y;
    const a29 = a28 -% y;
    const a30 = a29 -% y;
    const a31 = a30 -% y;
    const a32 = a31 -% y;
    // expect: 42:16: error: cannot prove a32 + 1 <= 18446744073709551615 (u64 overflow)
    return a32 + 1;
}

fn wrappedSafe(a0: u64, y: u64) u64 {
    const a1 = a0 -% y;
    const a2 = a1 -% y;
    const a3 = a2 -% y;
    const a4 = a3 -% y;
    const a5 = a4 -% y;
    const a6 = a5 -% y;
    const a7 = a6 -% y;
    const a8 = a7 -% y;
    const a9 = a8 -% y;
    const a10 = a9 -% y;
    const a11 = a10 -% y;
    const a12 = a11 -% y;
    const a13 = a12 -% y;
    const a14 = a13 -% y;
    const a15 = a14 -% y;
    const a16 = a15 -% y;
    const a17 = a16 -% y;
    const a18 = a17 -% y;
    const a19 = a18 -% y;
    const a20 = a19 -% y;
    const a21 = a20 -% y;
    const a22 = a21 -% y;
    const a23 = a22 -% y;
    const a24 = a23 -% y;
    const a25 = a24 -% y;
    const a26 = a25 -% y;
    const a27 = a26 -% y;
    const a28 = a27 -% y;
    const a29 = a28 -% y;
    const a30 = a29 -% y;
    const a31 = a30 -% y;
    const a32 = a31 -% y;
    if (a32 > 9) return 0;
    return a32 + 1;
}

const Parser = struct {
    at: usize,
    source: []const u8,

    fn eat(p: *Parser, c: u8) error{End}!bool {
        if (p.at >= p.source.len) return error.End;
        if (p.source[p.at] != c) return false;
        p.at += 1;
        return true;
    }
};

/// Each test fails in four ways, and each goes on with the next one.
fn keyword(p: *Parser) error{End}!u8 {
    const start = p.at;
    if (try p.eat('c') and try p.eat('a') and try p.eat('s') and try p.eat('e')) return 0;
    p.at = start;
    if (try p.eat('c') and try p.eat('a') and try p.eat('s') and try p.eat('t')) return 1;
    p.at = start;
    if (try p.eat('c') and try p.eat('h') and try p.eat('a') and try p.eat('r')) return 2;
    p.at = start;
    if (try p.eat('c') and try p.eat('o') and try p.eat('d') and try p.eat('e')) return 3;
    p.at = start;
    if (try p.eat('c') and try p.eat('o') and try p.eat('p') and try p.eat('y')) return 4;
    p.at = start;
    if (try p.eat('c') and try p.eat('o') and try p.eat('r') and try p.eat('e')) return 5;
    p.at = start;
    if (try p.eat('c') and try p.eat('o') and try p.eat('s') and try p.eat('t')) return 6;
    p.at = start;
    if (try p.eat('c') and try p.eat('r') and try p.eat('o') and try p.eat('p')) return 7;
    p.at = start;
    if (try p.eat('c') and try p.eat('u') and try p.eat('b') and try p.eat('e')) return 8;
    p.at = start;
    if (try p.eat('c') and try p.eat('u') and try p.eat('t') and try p.eat('e')) return 9;
    p.at = start;
    // expect: 118:20: error: cannot prove p.at < p.source.len (index out of bounds)
    return p.source[p.at];
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(9, wrapped(32 + 8, 1));
    try std.testing.expectEqual(9, wrappedSafe(32 + 8, 1));
    var p: Parser = .{ .at = 0, .source = "cute;" };
    try std.testing.expectEqual(9, try keyword(&p));
    p = .{ .at = 0, .source = "xylem" };
    try std.testing.expectEqual('x', try keyword(&p));
}
