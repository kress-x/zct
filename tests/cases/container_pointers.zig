//! Pointers into what a container of the standard library holds, which end
//! when it changes: the type of a method's result says whether it is one.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const Map = std.AutoHashMapUnmanaged(u32, u32);

fn addOne(gpa: Allocator) !u32 {
    // expect: 15:9: error: 'list' changes while 'p' still borrows from it
    // expect: 14:19: note: borrowed here
    // expect: 16:5: note: 'p' is used later here
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    const p = try list.addOne(gpa);
    try list.append(gpa, 2);
    p.* = 1;
    return p.*;
}

fn getOrPut(gpa: Allocator) !void {
    // expect: 27:9: error: 'map' changes while 'e' still borrows from it
    // expect: 26:19: note: borrowed here
    // expect: 28:5: note: 'e' is used later here
    var map: Map = .empty;
    defer map.deinit(gpa);
    const e = try map.getOrPut(gpa, 1);
    try map.put(gpa, 2, 2);
    e.value_ptr.* = 3;
}

fn getPtr(gpa: Allocator) !void {
    // expect: 38:9: error: 'map' changes while 'e' still borrows from it
    // expect: 37:15: note: borrowed here
    // expect: 39:5: note: 'e' is used later here
    var map: Map = .empty;
    defer map.deinit(gpa);
    const e = map.getPtr(1) orelse return;
    try map.put(gpa, 2, 2);
    e.* = 3;
}

fn noDeinit(gpa: Allocator) !void {
    // expect: 48:5: error: leak: 'map' is not deinitialized if this fails
    // expect: 47:39: note: 'map' is made here
    // expect: 49:1: error: leak: 'map' is not deinitialized before it goes out of scope
    // expect: 47:39: note: 'map' is made here
    var map: std.StringHashMap(u32) = .init(gpa);
    try map.put("a", 2);
}

fn getCopy(gpa: Allocator) !void {
    var map: std.StringHashMap([]const u8) = .init(gpa);
    defer map.deinit();
    const v = map.get("a") orelse return;
    try map.put("a", "b");
    if (v.len > 0) return;
}

fn popCopy(gpa: Allocator) !void {
    var list: std.ArrayList([]const u8) = .empty;
    defer list.deinit(gpa);
    const v = list.pop() orelse return;
    try list.append(gpa, "a");
    if (v.len > 0) return;
}

fn keys(gpa: Allocator) !void {
    // expect: 74:9: error: 'map' changes while 'e' still borrows from it
    // expect: 73:15: note: borrowed here
    // expect: 75:9: note: 'e' is used later here
    var map: std.AutoArrayHashMapUnmanaged(u32, u32) = .empty;
    defer map.deinit(gpa);
    const e = map.keys();
    try map.put(gpa, 2, 2);
    if (e.len > 0) return;
}

fn whileIterating(gpa: Allocator) !void {
    // expect: 86:13: error: 'map' changes while 'it' still borrows from it
    // expect: 84:14: note: borrowed here
    // expect: 85:12: note: 'it' is used later here
    var map: Map = .empty;
    defer map.deinit(gpa);
    var it = map.iterator();
    while (it.next()) |e| {
        try map.put(gpa, 2, e.value_ptr.*);
    }
}

fn fetchRemoveCopy(gpa: Allocator) !void {
    var map: Map = .empty;
    defer map.deinit(gpa);
    const e = map.fetchRemove(3) orelse return;
    try map.put(gpa, 2, 2);
    if (e.value > 0) return;
}

/// The entry is written before the map changes.
fn inOrder(gpa: Allocator) !void {
    var map: Map = .empty;
    defer map.deinit(gpa);
    const e = try map.getOrPut(gpa, 1);
    e.value_ptr.* = 3;
    try map.put(gpa, 2, 2);
}

test "container pointers" {
    const gpa = std.testing.allocator;
    try getCopy(gpa);
    try popCopy(gpa);
    try fetchRemoveCopy(gpa);
    try inOrder(gpa);
    // They use pointers into a buffer that may be freed, or leak.
    _ = .{ &addOne, &getOrPut, &getPtr, &keys, &whileIterating, &noDeinit };
}
// expect: 25:11: note: 'map.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 26:19: note: 'map.getOrPut' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 27:9: note: 'map.put' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 37:15: note: 'map.getPtr' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 47:39: note: '.init' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 54:15: note: 'map.get' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 73:15: note: 'map.keys' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 84:14: note: 'map.iterator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 85:12: note: 'it.next' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 93:15: note: 'map.fetchRemove' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 26:19: note: 'map.getOrPut' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 27:9: note: 'map.put' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 37:15: note: 'map.getPtr' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 47:39: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 54:15: note: 'map.get' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 73:15: note: 'map.keys' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 74:9: note: 'map.put' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 84:14: note: 'map.iterator' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 85:12: note: 'it.next' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
