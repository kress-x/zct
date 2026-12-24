//! Arrays whose length is a constant of the standard library. zct works out
//! one such as `digest_length`. `max_path_bytes` depends on the system, so
//! it is one unknown number, the same wherever code names it.

const std = @import("std");

const max_path = std.Io.Dir.max_path_bytes;

/// The test lets `n == buf.len` through.
//@ check
fn onePast(n: usize) !void {
    // expect: 15:8: error: cannot prove n < buf.len (index out of bounds)
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    if (buf.len < n) return error.TooLong;
    buf[n] = 0;
}

//@ check
fn roomForOne(n: usize) !void {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    if (buf.len <= n) return error.TooLong;
    buf[n] = 0;
}

/// The test names the constant, here through another one.
//@ check
fn testedByName(path: []const u8) !void {
    if (path.len >= max_path) return error.TooLong;
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
}

/// Another constant is another number.
//@ check
fn testedByOther(path: []const u8) !void {
    // expect: 40:8: error: cannot prove path.len < buf.len (index out of bounds)
    if (path.len >= std.Io.Dir.max_name_bytes) return error.TooLong;
    var buf: [max_path]u8 = undefined;
    buf[path.len] = 0;
}

//@ check
fn zeroed() void {
    var buf: [max_path]u8 = undefined;
    zero(&buf);
}

//@ check
fn zero(buf: *[std.Io.Dir.max_path_bytes]u8) void {
    for (buf) |*x| x.* = 0;
    for (0..buf.len) |i| buf[i] = 0;
}

//@ check
fn pastDigest(digest: [std.crypto.hash.Md5.digest_length]u8, i: usize) u8 {
    // expect: 59:18: error: cannot prove i < 16 (index out of bounds)
    if (i > 16) return digest[15];
    return digest[i];
}
