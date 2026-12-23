//! The README's examples are files in tests/cases/, which the case runner
//! checks, so the README must show those files as they are.
const std = @import("std");

test "the README shows its cases as they are" {
    const readme = @embedFile("readme");
    for ([_][]const u8{ @embedFile("cases/readme.zig"), @embedFile("cases/readme_log.zig"), @embedFile("cases/readme_rule.zig") }) |case| {
        try std.testing.expect(std.mem.indexOf(u8, readme, case) != null);
    }
}
