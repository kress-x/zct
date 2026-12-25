//! A struct that one generic function makes inside another. Calls inside it
//! bind fewer types than its functions see, since no checked code calls
//! `iterator` with a known `T`. A debug build of zct used to stop here.
//@ check
const std = @import("std");

fn List(comptime T: type) type {
    return struct {
        const Self = @This();
        items: []T,

        const Iterator = Cursor(*Self, *T);

        fn Cursor(comptime Of: type, comptime Item: type) type {
            return struct {
                list: Of,
                index: usize,

                fn next(it: *@This()) ?Item {
                    // expect: 22:30: error: cannot prove it.index + 1 <= 18446744073709551615 (usize overflow)
                    if (it.index >= it.list.items.len) return null;
                    it.index += 1;
                    return &it.list.items[it.index - 1];
                }

                fn set(it: *@This(), index: usize) void {
                    it.index = index;
                }
            };
        }

        fn iterator(self: *Self, start: usize) Iterator {
            var it = Iterator{ .list = self, .index = undefined };
            it.set(start);
            return it;
        }
    };
}

test "iterator goes on from its start" {
    var xs = [_]u8{ 1, 2 };
    var list: List(u8) = .{ .items = &xs };
    var it = list.iterator(1);
    try std.testing.expectEqual(&xs[1], it.next().?);
    try std.testing.expectEqual(null, it.next());
}
