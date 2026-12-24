//! Code zct cannot read ends only the paths that reach it. The rest of the
//! function is checked, but for ownership.

const std = @import("std");

/// The index comes before the assembly.
//@ check
fn before(xs: []const u8) u8 {
    // expect: 11:17: error: cannot prove 3 < xs.len (index out of bounds)
    // expect: 12:5: error: unsupported construct: 'asm'
    const x = xs[3];
    asm volatile ("");
    return x;
}

/// The index is on a path without it.
//@ check
fn beside(xs: []const u8, stop: bool) u8 {
    // expect: 22:9: error: unsupported construct: 'asm'
    // expect: 25:14: error: cannot prove 3 < xs.len (index out of bounds)
    if (stop) {
        asm volatile ("");
        return 0;
    }
    return xs[3];
}

/// zct knows nothing of what the assembly did, so it is silent on what comes
/// after.
//@ check
fn after(xs: []const u8) u8 {
    // expect: 33:5: error: unsupported construct: 'asm'
    asm volatile ("");
    return xs[3];
}

/// Two paths reach the same assembly, and one error is enough. Each other
/// construct has its own.
//@ check
fn twice(a: bool, b: bool) u8 {
    // expect: 45:12: error: unsupported construct: 'asm'
    // expect: 46:5: error: unsupported construct: 'asm'
    var x: u8 = 1;
    if (a) x = 2;
    if (b) asm volatile ("nop");
    asm volatile ("");
    return x;
}

/// In a loop too.
//@ check
fn looped(xs: []const u8) void {
    // expect: 56:15: error: cannot prove i + 1 < xs.len (index out of bounds)
    // expect: 57:9: error: unsupported construct: 'asm'
    for (0..xs.len) |i| {
        _ = xs[i + 1];
        asm volatile ("");
    }
}

/// What is right stays right.
//@ check
fn fine(xs: []const u8, stop: bool) u8 {
    // expect: 66:15: error: unsupported construct: 'asm'
    if (xs.len < 4) return 0;
    if (stop) asm volatile ("");
    return xs[3];
}

/// `kept` leaks, but zct says nothing about ownership here.
//@ check
fn leaks(gpa: std.mem.Allocator) !void {
    // expect: 76:5: error: unsupported construct: 'asm'
    const kept = try gpa.alloc(u8, 4);
    _ = kept;
    asm volatile ("");
}
