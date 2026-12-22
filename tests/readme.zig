//! The README's example is tests/cases/readme.zig, which the case runner
//! checks, so the README must show that file as it is.
const std = @import("std");

test "the README shows tests/cases/readme.zig as it is" {
    const readme = @embedFile("readme");
    const case = @embedFile("cases/readme.zig");
    try std.testing.expect(std.mem.indexOf(u8, readme, case) != null);
}
