//@ check
//! A method that gives back the value it gets. Ownership spec, "Copied
//! values".
const std = @import("std");
const Allocator = std.mem.Allocator;

const Log = struct {
    buf: []u8,
    level_: u8,
    alloc: Allocator,

    fn init(gpa: Allocator) !Log {
        return .{ .buf = try gpa.alloc(u8, 4), .level_ = 0, .alloc = gpa };
    }

    fn deinit(l: Log) void {
        l.alloc.free(l.buf);
    }

    fn level(l: Log, c: u8) Log {
        @memset(l.buf, c);
        return l;
    }
};

/// Scenario "Method that gives back its receiver": the result is a copy, so
/// dropping it loses nothing.
fn dropped(gpa: Allocator) !Log {
    var l: Log = try .init(gpa);
    _ = l.level(1);
    @memset(l.buf, 2);
    return l;
}

fn chained(gpa: Allocator) !void {
    const l = (try Log.init(gpa)).level(1).level(2);
    defer l.deinit();
    @memset(l.buf, 1);
}

fn throughCopy(gpa: Allocator) !void {
    const l: Log = try .init(gpa);
    const m = l.level(1);
    m.deinit();
}

fn never(gpa: Allocator) !void {
    // expect: 53:1: error: leak: 'l' is not deinitialized before it goes out of scope
    // expect: 50:24: note: 'l' is made here
    const l: Log = try .init(gpa);
    const m = l.level(1);
    @memset(m.buf, 1);
}

fn twice(gpa: Allocator) !void {
    // expect: 61:5: error: use after free: 'l' is already deinitialized
    // expect: 60:5: note: 'l' is deinitialized here
    const l: Log = try .init(gpa);
    const m = l.level(1);
    m.deinit();
    l.deinit();
}

test "a method that gives back its receiver" {
    const gpa = std.testing.allocator;
    (try dropped(gpa)).deinit();
    try chained(gpa);
    try throughCopy(gpa);
    _ = .{ &never, &twice };
}
