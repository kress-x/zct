// options: --doubts error
//@ check
//! Keys and values that a map may have had before (ownership spec, "Keys a
//! map may already hold").

const std = @import("std");
const Allocator = std.mem.Allocator;
const Names = std.StringHashMapUnmanaged([]u8);

/// Spec scenario "Key that the map had": the map keeps its own, so the new
/// one is still the caller's to free.
fn freesExisting(gpa: Allocator, names: *Names, text: []const u8) !void {
    const key = try gpa.dupe(u8, text);
    const entry = names.getOrPut(gpa, key) catch |err| {
        gpa.free(key);
        return err;
    };
    if (entry.found_existing) {
        gpa.free(key);
        return;
    }
    entry.value_ptr.* = &.{};
}

/// Spec scenario "Key that the map had and nothing frees".
fn forgetsExisting(gpa: Allocator, names: *Names, text: []const u8) !void {
    // expect: 34:31: error: leak: 'key' is not freed before this return
    // expect: 29:21: note: 'key' is allocated here
    const key = try gpa.dupe(u8, text);
    const entry = names.getOrPut(gpa, key) catch |err| {
        gpa.free(key);
        return err;
    };
    if (entry.found_existing) return;
    entry.value_ptr.* = &.{};
}

/// Spec scenario "Item that a container gives up": what `remove` drops is
/// no longer the map's.
fn removes(gpa: Allocator, names: *Names, text: []const u8) !void {
    const key = try gpa.dupe(u8, text);
    defer gpa.free(key);
    try names.put(gpa, key, &.{});
    _ = names.remove(key);
}
// expect: 14:19: note: 'names.getOrPut' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 43:9: note: 'names.put' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 44:9: note: 'names.remove' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 14:19: note: 'names.getOrPut' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 43:9: note: 'names.put' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
