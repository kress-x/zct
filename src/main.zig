const std = @import("std");

pub fn main() u8 {
    std.debug.print("usage: zct check <paths...>\n", .{});
    return 2;
}
