//! Bug: `pagesFor` rounds down, so the last bytes of a file have no page.
//! The law states what the function is for, and has no proof here.
//! `pages_fixed.zig` is the fix.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// How many pages of 4096 bytes hold `size` bytes.
fn pagesFor(size: u32) u64 {
    return size / 4096;
}

/// The pages have room for every byte.
//@ law
fn pagesHoldAll(size: u32) void {
    // expect: 17:5: error: cannot prove pagesFor(size) * 4096 >= size (assert)
    assert(pagesFor(size) * 4096 >= size);
}

test "pages of a size that fills them" {
    try std.testing.expectEqual(@as(u64, 2), pagesFor(8192));
    pagesHoldAll(8192);
}
