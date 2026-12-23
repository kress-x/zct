//! The README's example is tests/cases/readme.zig, which the case runner
//! checks, so the README must show that file as it is.
const std = @import("std");

test "the README shows its cases as they are" {
    const readme = @embedFile("readme");
    for ([_][]const u8{ @embedFile("cases/readme.zig"), @embedFile("cases/readme_log.zig") }) |case| {
        try std.testing.expect(std.mem.indexOf(u8, readme, case) != null);
    }
}
