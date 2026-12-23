//! Bug: when the second `dupe` fails, `parse` returns without freeing the
//! first copy. `header_fixed.zig` is the fix.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

/// A header with its own copies of the name and the value.
const Header = struct {
    name: []u8,
    value: []u8,

    fn parse(gpa: Allocator, name: []const u8, value: []const u8) !Header {
        // expect: 16:27: error: leak: 'own_name' is not freed if this fails
        // expect: 15:30: note: 'own_name' is allocated here
        const own_name = try gpa.dupe(u8, name);
        const own_value = try gpa.dupe(u8, value);
        return .{ .name = own_name, .value = own_value };
    }

    fn deinit(header: *Header, gpa: Allocator) void {
        gpa.free(header.name);
        gpa.free(header.value);
    }
};

test "a header when memory is not short" {
    const gpa = std.testing.allocator;
    var header: Header = try .parse(gpa, "host", "a");
    defer header.deinit(gpa);
    try std.testing.expectEqualStrings("host", header.name);
}
