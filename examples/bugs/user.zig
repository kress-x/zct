//! Bug: once `user` owns the copy, both `errdefer` lines free it when the
//! check fails. `user_fixed.zig` is the fix.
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
    // expect: 23:14: error: double free: 'copy' is already deinitialized
    // expect: 25:14: note: 'copy' is deinitialized here
    const copy = try gpa.dupe(u8, name);
    errdefer gpa.free(copy);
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
