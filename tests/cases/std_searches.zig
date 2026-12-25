//! What zct knows of an index that `std.mem` finds, of a prefix or suffix
//! that a slice has, and of a trimmed slice (zig-subset spec, "Results of
//! searches" and "Results of prefixes and trims").

//@ check

const std = @import("std");
const mem = std.mem;

/// The rest after a separator.
fn afterColon(s: []const u8) []const u8 {
    if (std.mem.findScalar(u8, s, ':')) |i| return s[i + 1 ..];
    return s;
}

/// There may be nothing after it.
fn nextToColon(s: []const u8) u8 {
    // expect: 22:53: error: cannot prove i + 1 < s.len (index out of bounds)
    // expect: 22:53: note: known facts: s.len >= 0, s.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615, i < s.len, i + 1 <= 18446744073709551615
    // expect: 22:53: note: the facts allow s.len = 1, i = 0
    // expect: 22:53: note: to fix: test 'if (i + 1 < s.len)' first, or assert it at the start of the function
    if (std.mem.findScalar(u8, s, ':')) |i| return s[i + 1];
    return 0;
}

fn extension(s: []const u8) []const u8 {
    const dot = mem.findScalarLast(u8, s, '.') orelse return "";
    return s[dot + 1 ..];
}

/// The fields of `s`, each found after the one before.
fn commas(s: []const u8) usize {
    var n: usize = 0;
    var start: usize = 0;
    while (mem.findScalarPos(u8, s, start, ',')) |end| {
        n +|= s[start..end].len;
        start = end + 1;
    }
    return n;
}

fn body(s: []const u8) []const u8 {
    const end = mem.find(u8, s, "\r\n\r\n") orelse return s;
    return s[end + 4 ..];
}

fn pastBody(s: []const u8) []const u8 {
    // expect: 57:13: error: cannot prove end + 5 <= s.len (index out of bounds)
    // expect: 57:13: note: known facts: s.len >= 0, s.len <= 18446744073709551615, "\r\n\r\n".len >= 0, "\r\n\r\n".len <= 18446744073709551615, "\r\n\r\n".len == 4, end >= 0, end <= 18446744073709551615, end + "\r\n\r\n".len <= s.len, end + 5 <= 18446744073709551615
    // expect: 57:13: note: the facts allow s.len = 4, end = 0, "\r\n\r\n".len = 4
    // expect: 57:13: note: to fix: test 'if (end + 5 <= s.len)' first, or assert it at the start of the function
    // expect: 57:18: error: cannot prove end + 5 <= 18446744073709551615 (usize overflow)
    // expect: 57:18: note: known facts: s.len >= 0, s.len <= 18446744073709551615, "\r\n\r\n".len >= 0, "\r\n\r\n".len <= 18446744073709551615, "\r\n\r\n".len == 4, end >= 0, end <= 18446744073709551615, end + "\r\n\r\n".len <= s.len
    // expect: 57:18: note: the facts allow end = 18446744073709551611, "\r\n\r\n".len = 4, s.len = 18446744073709551615
    // expect: 57:18: note: to fix: assert a bound at the start of the function, or use '+%'
    const end = mem.find(u8, s, "\r\n\r\n") orelse return s;
    return s[end + 5 ..];
}

fn between(s: []const u8, from: usize) []const u8 {
    const end = mem.findPos(u8, s, from, "--") orelse return "";
    return s[from..end];
}

/// An empty needle is found at `from`, which may be past the end.
fn anyNeedle(s: []const u8, from: usize, needle: []const u8) []const u8 {
    // expect: 72:13: error: cannot prove at <= s.len (index out of bounds)
    // expect: 72:13: note: known facts: s.len >= 0, s.len <= 18446744073709551615, from >= 0, from <= 18446744073709551615, needle.len >= 0, needle.len <= 18446744073709551615, at >= 0, at <= 18446744073709551615, from <= at, needle.len == 0 or at + needle.len <= s.len
    // expect: 72:13: note: the facts allow s.len = 0, at = 1, from = 0, needle.len = 0
    // expect: 72:13: note: to fix: test 'if (at <= s.len)' first, or assert it at the start of the function
    const at = mem.findPos(u8, s, from, needle) orelse return "";
    return s[at..];
}

fn value(s: []const u8) []const u8 {
    if (std.mem.startsWith(u8, s, "name=")) return s[5..];
    return s;
}

fn valueCutTooFar(s: []const u8) []const u8 {
    // expect: 85:53: error: cannot prove 6 <= s.len (index out of bounds)
    // expect: 85:53: note: known facts: s.len >= 0, s.len <= 18446744073709551615, "name=".len >= 0, "name=".len <= 18446744073709551615, "name=".len == 5, "name=".len <= s.len
    // expect: 85:53: note: the facts allow s.len = 5, "name=".len = 5
    // expect: 85:53: note: to fix: test 'if (6 <= s.len)' first, or assert it at the start of the function
    if (std.mem.startsWith(u8, s, "name=")) return s[6..];
    return s;
}

/// Without the prefix, nothing is known.
fn noPrefix(s: []const u8) []const u8 {
    // expect: 95:50: error: cannot prove 5 <= s.len (index out of bounds)
    // expect: 95:50: note: known facts: s.len >= 0, s.len <= 18446744073709551615
    // expect: 95:50: note: the facts allow s.len = 0
    // expect: 95:50: note: to fix: test 'if (5 <= s.len)' first, or assert it at the start of the function
    if (!mem.startsWith(u8, s, "name=")) return s[5..];
    return s;
}

fn stem(s: []const u8) []const u8 {
    if (!mem.endsWith(u8, s, ".zig")) return s;
    return s[0 .. s.len - 4];
}

fn trimmed(s: []const u8, buf: []u8) []const u8 {
    if (s.len > buf.len) return "";
    const x = mem.trim(u8, s, " ");
    const y = mem.trimStart(u8, x, "\t");
    const z = mem.trimEnd(u8, y, "\n");
    return buf[0..z.len];
}

/// The older names say the same.
fn oldNames(s: []const u8) usize {
    const a = mem.indexOfScalar(u8, s, 'a') orelse return 0;
    const b = mem.indexOfScalarPos(u8, s, a, 'b') orelse return 0;
    const c = mem.lastIndexOfScalar(u8, s, 'c') orelse return 0;
    const d = mem.indexOf(u8, s, "dd") orelse return 0;
    const e = mem.indexOfPos(u8, s, d, "ee") orelse return 0;
    return s[a..b].len +| s[c] +| s[d..e].len +| s[e + 1];
}

/// What is left after trimming is still a part of `buf`.
fn trimmedAfterFree(gpa: mem.Allocator) !usize {
    // expect: 129:5: error: 'buf' is freed while 'x' still borrows from it
    // expect: 128:15: note: borrowed here
    // expect: 130:35: note: 'x' is used later here
    const buf = try gpa.dupe(u8, " a ");
    const x = mem.trim(u8, buf, " ");
    gpa.free(buf);
    return if (x.len == 0) 0 else x[0];
}

fn trimmedThenFree(gpa: mem.Allocator) !usize {
    const buf = try gpa.dupe(u8, " a ");
    defer gpa.free(buf);
    const x = mem.trim(u8, buf, " ");
    return if (x.len == 0) 0 else x[0];
}

test "each function runs on values that do not trap" {
    const expectEqualStrings = std.testing.expectEqualStrings;
    try expectEqualStrings("b", afterColon("a:b"));
    try std.testing.expectEqual('b', nextToColon("a:b"));
    try expectEqualStrings("zig", extension("a.b.zig"));
    try std.testing.expectEqual(2, commas("a,b,c"));
    try expectEqualStrings("body", body("head\r\n\r\nbody"));
    try expectEqualStrings("ody", pastBody("head\r\n\r\nbody"));
    try expectEqualStrings("b", between("a b--c", 2));
    try expectEqualStrings("b", anyNeedle("ab", 1, ""));
    try expectEqualStrings("x", value("name=x"));
    try expectEqualStrings("", valueCutTooFar("name=x"));
    try expectEqualStrings("name=x", noPrefix("name=x"));
    try expectEqualStrings("a", stem("a.zig"));
    var buf: [4]u8 = "wxyz".*;
    try expectEqualStrings("w", trimmed(" \tm\n", buf[0..]));
    try std.testing.expectEqual(0, oldNames("abc"));
    try std.testing.expectEqual('a', try trimmedThenFree(std.testing.allocator));
    // It reads memory that is gone.
    _ = &trimmedAfterFree;
}
