//! An iterator around one whose type zct cannot read, for
//! `ended_borrows.zig`.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn Arguments(comptime Iterator: type) type {
    return struct {
        iterator: Iterator,

        pub fn deinit(self: *@This()) void {
            if (@hasDecl(Iterator, "deinit")) {
                self.iterator.deinit();
            }
        }
    };
}

pub fn of(gpa: Allocator, args: std.process.Args) !Arguments(std.process.Args.Iterator) {
    var iter: std.process.Args.Iterator = try .initAllocator(args, gpa);
    errdefer iter.deinit();
    _ = iter.next();
    return .{ .iterator = iter };
}
