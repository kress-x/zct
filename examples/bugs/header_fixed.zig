//! The fix for `header.zig`: `errdefer` frees the first copy when the
//! second one fails.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

/// A header with its own copies of the name and the value.
const Header = struct {
    name: []u8,
    value: []u8,

    fn parse(gpa: Allocator, name: []const u8, value: []const u8) !Header {
        const own_name = try gpa.dupe(u8, name);
        errdefer gpa.free(own_name);
        const own_value = try gpa.dupe(u8, value);
        return .{ .name = own_name, .value = own_value };
    }

    fn deinit(header: *Header, gpa: Allocator) void {
        gpa.free(header.name);
        gpa.free(header.value);
    }
};

fn parseOnce(gpa: Allocator) !void {
    var header: Header = try .parse(gpa, "host", "a");
    defer header.deinit(gpa);
    try std.testing.expectEqualStrings("host", header.name);
}

test "a header when any allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseOnce, .{});
}
