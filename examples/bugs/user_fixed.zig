//! The fix for `user.zig`: only `user`, which owns the copy, frees it.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

const User = struct {
    name: []u8,

    fn deinit(user: *User, gpa: Allocator) void {
        gpa.free(user.name);
    }

    fn check(user: *const User) !void {
        if (user.name.len == 0) return error.NoName;
    }
};

fn create(gpa: Allocator, name: []const u8) !User {
    const copy = try gpa.dupe(u8, name);
    var user: User = .{ .name = copy };
    errdefer user.deinit(gpa);
    try user.check();
    return user;
}

test "a user with a name" {
    const gpa = std.testing.allocator;
    var user = try create(gpa, "ann");
    defer user.deinit(gpa);
    try std.testing.expectEqualStrings("ann", user.name);
}

test "a user without a name" {
    try std.testing.expectError(error.NoName, create(std.testing.allocator, ""));
}
