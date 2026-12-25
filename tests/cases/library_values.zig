// options: --doubts error
//@ check
//! What the names and types of the standard library say about its values
//! (ownership spec, "Values of the library").

const std = @import("std");
const Allocator = std.mem.Allocator;
const Text = std.Io.Writer.Allocating;

const Paths = struct {
    gpa: Allocator,
    list: std.ArrayList([]const u8) = .empty,

    fn init(gpa: Allocator) Paths {
        return .{ .gpa = gpa };
    }

    fn deinit(p: *Paths) void {
        p.list.deinit(p.gpa);
    }
};

/// Spec scenario "Allocator with a state": what the allocator made goes, and
/// its state stays.
fn stated(io: std.Io) !void {
    var debug: std.heap.DebugAllocator(.{}) = .init;
    defer _ = debug.deinit();
    const gpa = debug.allocator();
    var paths = Paths.init(gpa);
    defer paths.deinit();
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        try paths.list.append(gpa, "a");
    }
    const all = try std.Io.Dir.cwd().readFileAlloc(io, "a", gpa, .unlimited);
    defer gpa.free(all);
}

/// Spec scenario "First call that fails": until it has room, it owns nothing.
fn first(gpa: Allocator, n: usize) ![]u8 {
    var text: Text = .init(gpa);
    try text.ensureTotalCapacity(n);
    defer text.deinit();
    try text.writer.writeByte('a');
    return text.toOwnedSlice();
}

fn second(gpa: Allocator, n: usize) ![]u8 {
    // expect: 54:5: error: leak: 'text' is not deinitialized if this fails
    // expect: 52:22: note: 'text' is made here
    var text: Text = .init(gpa);
    try text.ensureTotalCapacity(n);
    try text.ensureTotalCapacity(n +| 1);
    defer text.deinit();
    return text.toOwnedSlice();
}

fn throughItsWriter(gpa: Allocator, n: usize) ![]u8 {
    // expect: 64:28: error: leak: 'text' is not deinitialized if this fails
    // expect: 62:22: note: 'text' is made here
    var text: Text = .init(gpa);
    const w = &text.writer;
    w.writeByte('a') catch return error.OutOfMemory;
    try text.ensureTotalCapacity(n);
    defer text.deinit();
    return text.toOwnedSlice();
}

/// Spec scenario "Value that a `toOwned` empties".
fn bundled(gpa: Allocator, message: []const u8) !std.zig.ErrorBundle {
    var bundle: std.zig.ErrorBundle.Wip = try .init(gpa);
    errdefer bundle.deinit();
    try bundle.addRootErrorMessage(.{ .msg = try bundle.addString(message) });
    return try bundle.toOwnedBundle("");
}

const Names = std.array_hash_map.String(void);

/// Spec scenario "Items that a sort moves": the slice of them stays good.
fn sorted(names: *Names) usize {
    const keys = names.keys();
    names.sortUnstable(@as(struct {
        keys: []const []const u8,
        pub fn lessThan(c: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, c.keys[a], c.keys[b]);
        }
    }, .{ .keys = keys }));
    var total: usize = 0;
    for (keys) |key| total +|= key.len;
    return total;
}

fn grown(names: *Names, gpa: Allocator) !usize {
    // expect: 99:9: error: 'names' changes while 'keys' still borrows from it
    // expect: 98:18: note: borrowed here
    // expect: 100:38: note: 'keys' is used later here
    const keys = names.keys();
    try names.put(gpa, "a", {});
    return if (keys.len == 0) 0 else keys[0].len;
}

/// Spec scenario "What an item points at": a map that grows moves its items,
/// and not what they point at.
const Table = struct {
    names: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    gpa: Allocator,

    fn add(t: *Table, id: u32) !void {
        try t.names.put(t.gpa, id, "a");
    }

    fn lengthOf(t: *Table, id: u32) !usize {
        const name = t.names.get(id) orelse return 0;
        try t.add(id +| 1);
        return if (name.len == 0) 0 else name[0];
    }

    fn itemOf(t: *Table, id: u32) !usize {
        // expect: 124:13: error: 't' changes while 'name' still borrows from it
        // expect: 123:22: note: borrowed here
        // expect: 125:16: note: 'name' is used later here
        const name = t.names.getPtr(id) orelse return 0;
        try t.add(id +| 1);
        return name.len;
    }
};
// expect: 27:15: note: 'debug.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 28:17: note: 'debug.allocator' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 36:21: note: 'std.Io.Dir.cwd' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 36:21: note: 'std.Io.Dir.cwd().readFileAlloc' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 42:22: note: '.init' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 43:9: note: 'text.ensureTotalCapacity' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 44:11: note: 'text.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 45:9: note: 'text.writer.writeByte' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 46:12: note: 'text.toOwnedSlice' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 64:5: note: 'w.writeByte' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 73:14: note: 'bundle.deinit' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 74:9: note: 'bundle.addRootErrorMessage' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 74:50: note: 'bundle.addString' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 75:16: note: 'bundle.toOwnedBundle' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 82:18: note: 'names.keys' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 83:5: note: 'names.sortUnstable' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 85:13: note: 'lessThan' is unchecked: zct does not check a function declared in the body of another
// expect: 99:9: note: 'names.put' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 110:13: note: 't.names.put' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 114:22: note: 't.names.get' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 123:22: note: 't.names.getPtr' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
// expect: 28:17: note: 'debug.allocator' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 36:21: note: 'std.Io.Dir.cwd().readFileAlloc' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 42:22: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 46:12: note: 'text.toOwnedSlice' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 72:47: note: '.init' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 75:16: note: 'bundle.toOwnedBundle' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 82:18: note: 'names.keys' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 99:9: note: 'names.put' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 110:13: note: 't.names.put' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 114:22: note: 't.names.get' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 123:22: note: 't.names.getPtr' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
