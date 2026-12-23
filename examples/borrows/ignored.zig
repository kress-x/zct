//! A borrow conflict that is no bug, and the comment that says why. zct
//! lists each such comment, and the laws digest covers it.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

const Table = struct {
    names: std.ArrayList([]const u8) = .empty,
    hits: std.ArrayList(u32) = .empty,

    fn hit(self: *Table, gpa: Allocator, count: u32) !void {
        // Another caller may give a count that needs a new name.
        if (count > 1000) try self.names.append(gpa, "many");
        try self.hits.append(gpa, count);
    }

    /// Counts one hit, and returns the names there were before it.
    fn first(self: *Table, gpa: Allocator) ![]const []const u8 {
        const names = self.names.items;
        //@ ignore borrow "hit() only adds a name for a count over 1000"
        try self.hit(gpa, 1);
        return names;
    }
};

// expect: 20:9: note: ignored borrow conflict: hit() only adds a name for a count over 1000
// expect: zct: 2 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 1 ignored borrow conflict, 0 ownership gaps
test "the names survive a hit" {
    const gpa = std.testing.allocator;
    var table: Table = .{};
    defer table.names.deinit(gpa);
    defer table.hits.deinit(gpa);
    try table.names.append(gpa, "one");
    const names = try table.first(gpa);
    try std.testing.expectEqual(1, names.len);
    try std.testing.expectEqualStrings("one", names[0]);
}
