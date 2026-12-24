//@ check

//! A literal borrows from what its fields borrow from, at any depth, and so
//! does the memory it is stored in.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Window = struct { id: u32 };
const Tab = struct { windows: []const Window, title: []const u8 = "" };
const Session = struct { tab: Tab, count: usize };
const Target = union(enum) { tab: Tab, none };

fn appended(gpa: Allocator, tabs: *std.ArrayList(Tab)) !void {
    // expect: 17:11: error: 'windows' is deinitialized while 'tabs' still borrows from it
    var windows: std.ArrayList(Window) = .empty;
    defer windows.deinit(gpa);
    try windows.append(gpa, .{ .id = 1 });
    try tabs.append(gpa, .{ .windows = windows.items });
}

fn assigned(gpa: Allocator, out: *Tab) !void {
    // expect: 27:5: error: 'windows' is deinitialized while 'out' still borrows from it
    var windows: std.ArrayList(Window) = .empty;
    try windows.append(gpa, .{ .id = 1 });
    out.* = .{ .windows = windows.items };
    windows.deinit(gpa);
}

fn nested(gpa: Allocator, out: *Session) !void {
    // expect: 33:11: error: 'windows' is deinitialized while 'out' still borrows from it
    var windows: std.ArrayList(Window) = .empty;
    defer windows.deinit(gpa);
    try windows.append(gpa, .{ .id = 1 });
    out.* = .{ .tab = .{ .windows = windows.items }, .count = 1 };
}

fn inUnion(gpa: Allocator, out: *Target) !void {
    // expect: 41:11: error: 'windows' is deinitialized while 'out' still borrows from it
    var windows: std.ArrayList(Window) = .empty;
    defer windows.deinit(gpa);
    try windows.append(gpa, .{ .id = 1 });
    out.* = .{ .tab = .{ .windows = windows.items } };
}

const Screen = struct {
    windows: std.ArrayList(Window),

    fn livesOn(self: *Screen, gpa: Allocator, tabs: *std.ArrayList(Tab)) !void {
        try tabs.append(gpa, .{ .windows = self.windows.items });
    }
};

fn copied(gpa: Allocator, tabs: *std.ArrayList(Tab)) !void {
    var windows: std.ArrayList(Window) = .empty;
    defer windows.deinit(gpa);
    try windows.append(gpa, .{ .id = 1 });
    const own = try gpa.dupe(Window, windows.items);
    errdefer gpa.free(own);
    try tabs.append(gpa, .{ .windows = own });
}

fn onlyNumbers(gpa: Allocator, out: *Session) !void {
    var windows: std.ArrayList(Window) = .empty;
    defer windows.deinit(gpa);
    try windows.append(gpa, .{ .id = 1 });
    out.* = .{ .tab = .{ .windows = &.{} }, .count = windows.items.len };
}

test "the cases compile" {
    const gpa = std.testing.allocator;
    var tabs: std.ArrayList(Tab) = .empty;
    defer tabs.deinit(gpa);
    try appended(gpa, &tabs);
    var tab: Tab = undefined;
    try assigned(gpa, &tab);
    var session: Session = undefined;
    try nested(gpa, &session);
    var target: Target = undefined;
    try inUnion(gpa, &target);
    var screen: Screen = .{ .windows = .empty };
    try screen.livesOn(gpa, &tabs);
    try copied(gpa, &tabs);
    gpa.free(tabs.getLast().windows);
    try onlyNumbers(gpa, &session);
}
