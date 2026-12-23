//! The fix for `pages.zig`: a page that is only partly used counts too.
//@ check
const std = @import("std");
const assert = std.debug.assert;

/// How many pages of 4096 bytes hold `size` bytes.
fn pagesFor(size: u32) u64 {
    const full = size / 4096;
    return if (size % 4096 == 0) full else full + 1;
}

/// The pages have room for every byte.
//@ law
fn pagesHoldAll(size: u32) void {
    assert(pagesFor(size) * 4096 >= size);
}

test "pages of a size that fills them and of one that does not" {
    try std.testing.expectEqual(@as(u64, 2), pagesFor(8192));
    try std.testing.expectEqual(@as(u64, 3), pagesFor(8193));
    pagesHoldAll(8193);
}
