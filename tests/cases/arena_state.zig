//! Fields of standard library types that zct's table leaves out. Any is an
//! unknown value, but the `state` of an arena is the arena: who has it can
//! `promote` it back.

const std = @import("std");
const ArenaAllocator = std.heap.ArenaAllocator;

const Document = struct { arena: ArenaAllocator.State, text: []const u8 };

//@ check
fn outside(arena: *ArenaAllocator, xs: []const u8) u8 {
    // expect: 14:14: error: cannot prove 3 < xs.len (index out of bounds)
    _ = arena.child_allocator;
    return xs[3];
}

//@ check
fn returned(gpa: std.mem.Allocator) Document {
    const arena: ArenaAllocator = .init(gpa);
    return .{ .arena = arena.state, .text = "" };
}

/// The `try` may leave before the state is stored.
//@ check
fn lostOnError(gpa: std.mem.Allocator) !Document {
    // expect: 28:18: error: leak: 'arena' is not deinitialized if this fails
    var arena: ArenaAllocator = .init(gpa);
    const text = try arena.allocator().dupe(u8, "text");
    return .{ .arena = arena.state, .text = text };
}

//@ check
fn keptOnError(gpa: std.mem.Allocator) !Document {
    var arena: ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const text = try arena.allocator().dupe(u8, "text");
    return .{ .arena = arena.state, .text = text };
}

const Keeper = struct {
    arena: ArenaAllocator.State,

    //@ check
    fn inDefer(self: *Keeper, gpa: std.mem.Allocator) !void {
        var arena = self.arena.promote(gpa);
        defer self.arena = arena.state;
        _ = try arena.allocator().alloc(u8, 3);
    }

    //@ check
    fn throughName(self: *Keeper, gpa: std.mem.Allocator) void {
        const arena: ArenaAllocator = .init(gpa);
        const state = arena.state;
        self.arena = state;
    }
};

/// Reading the state gives it to no one.
//@ check
fn onlyRead(gpa: std.mem.Allocator) void {
    // expect: 65:1: error: leak: 'arena' is not deinitialized before it goes out of scope
    var arena: ArenaAllocator = .init(gpa);
    _ = arena.allocator();
    _ = arena.state;
}

/// The arena is still the function's if a later field fails.
//@ check
fn failsInLiteral(gpa: std.mem.Allocator) !Document {
    var arena: ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    return .{ .arena = arena.state, .text = try gpa.dupe(u8, "text") };
}

/// So it is if the list cannot grow.
//@ check
fn appended(gpa: std.mem.Allocator, out: *std.ArrayList(Document)) !void {
    var arena: ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const text = try arena.allocator().dupe(u8, "text");
    try out.append(gpa, .{ .arena = arena.state, .text = text });
}

//@ check
fn endedAfterStore(gpa: std.mem.Allocator, out: *Document) void {
    // expect: 89:5: error: 'arena' is deinitialized while 'out' still borrows from it
    var arena: ArenaAllocator = .init(gpa);
    out.* = .{ .arena = arena.state, .text = "" };
    arena.deinit();
}

/// Spec scenario "Promoted arena that grows": what it made is lost where the
/// state never gets back.
//@ check
fn promotedFrom(keeper: *Keeper, gpa: std.mem.Allocator) !void {
    // expect: 98:9: error: leak: 'arena' is not deinitialized if this fails
    var arena = keeper.arena.promote(gpa);
    _ = try arena.allocator().alloc(u8, 3);
    keeper.arena = arena.state;
}

/// A state of its own may be where the arena starts.
//@ check
fn fromNothing(gpa: std.mem.Allocator) !Document {
    // expect: 108:18: error: leak: 'arena' is not deinitialized if this fails
    const state: ArenaAllocator.State = .{};
    var arena = state.promote(gpa);
    const text = try arena.allocator().dupe(u8, "text");
    return .{ .arena = arena.state, .text = text };
}
