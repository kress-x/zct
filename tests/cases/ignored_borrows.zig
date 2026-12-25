//! Ignored borrow conflicts (ownership spec, "Ignoring a borrow conflict"
//! and "Unused ignore comments"; annotations spec, "An ignore comment gives
//! its reason"): a comment with a reason hides those of one statement.
//@ check
const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

const Table = struct {
    names: ArrayList(u8) = .empty,
    counts: ArrayList(u8) = .empty,

    fn add(self: *Table, gpa: Allocator, count: u8) !void {
        try self.counts.append(gpa, count);
        if (count > 200) try self.names.append(gpa, count);
    }

    /// Spec scenario "Ignored conflict".
    fn hidden(self: *Table, gpa: Allocator) !usize {
        const names = self.names.items;
        //@ ignore borrow "add() never touches names for counts up to 200"
        try self.add(gpa, 1);
        return if (names.len == 0) 0 else names[0];
    }

    /// Spec scenario "Next statement".
    fn next(self: *Table, gpa: Allocator) !usize {
        // expect: 34:13: error: 'self' changes while 'names' still borrows from it
        // expect: 31:23: note: borrowed here
        // expect: 35:43: note: 'names' is used later here
        const names = self.names.items;
        //@ ignore borrow "only one"
        try self.add(gpa, 1);
        try self.add(gpa, 2);
        return if (names.len == 0) 0 else names[0];
    }
};

/// Spec scenario "Body of a loop": the comment covers the part before it.
fn body(gpa: Allocator, list: *ArrayList(u8), n: u8) !usize {
    // expect: 47:5: warning: this 'ignore' hides no borrow conflict: remove it
    // expect: 49:13: error: 'list' changes while 'old' still borrows from it
    // expect: 45:17: note: borrowed here
    // expect: 51:37: note: 'old' is used later here
    const old = list.items;
    var i: u8 = 0;
    //@ ignore borrow "the body is not covered"
    while (i < n) : (i += 1) {
        try list.append(gpa, i);
    }
    return if (old.len == 0) 0 else old[0];
}

fn push(gpa: Allocator, list: *ArrayList(u8)) bool {
    list.append(gpa, 1) catch return false;
    return true;
}

/// A condition is before the block, and so covered.
fn condition(gpa: Allocator, list: *ArrayList(u8)) usize {
    const old = list.items;
    //@ ignore borrow "the condition is covered"
    if (push(gpa, list)) {
        return if (old.len == 0) 0 else old[0];
    }
    return 0;
}

/// A prong is code of its own.
fn prong(gpa: Allocator, list: *ArrayList(u8), n: u8) !usize {
    // expect: 76:5: warning: this 'ignore' hides no borrow conflict: remove it
    // expect: 78:18: error: 'list' changes while 'old' still borrows from it
    // expect: 75:17: note: borrowed here
    // expect: 81:37: note: 'old' is used later here
    const old = list.items;
    //@ ignore borrow "the prongs are not covered"
    switch (n) {
        0 => try list.append(gpa, 1),
        else => {},
    }
    return if (old.len == 0) 0 else old[0];
}

/// Spec scenario "Use after free".
fn freed(gpa: Allocator) !usize {
    // expect: 92:5: warning: this 'ignore' hides no borrow conflict: remove it
    // expect: 93:5: error: 'buf' is freed while 'part' still borrows from it
    // expect: 91:18: note: borrowed here
    // expect: 94:12: note: 'part' is used later here
    const buf = try gpa.alloc(u8, 4);
    const part = buf[0..2];
    //@ ignore borrow "a free is no conflict that can be ignored"
    gpa.free(buf);
    return part[0];
}

/// A deferred change is one of the `defer` statement.
fn deferred(list: *ArrayList(u8)) []const u8 {
    //@ ignore borrow "the caller only reads the length"
    defer list.clearRetainingCapacity();
    return list.items;
}

/// Each instance has the conflict, which counts once.
fn generic(comptime T: type, gpa: Allocator, list: *ArrayList(T), x: T) !usize {
    const old = list.items;
    //@ ignore borrow "it has room for one more"
    try list.append(gpa, x);
    return if (old.len == 0) 0 else old[0];
}

fn instances(gpa: Allocator, a: *ArrayList(u8), b: *ArrayList(u16)) !void {
    _ = try generic(u8, gpa, a, 1);
    _ = try generic(u16, gpa, b, 1);
}

/// Spec scenario "Conflict fixed since", and a comment before no statement.
fn fixed(gpa: Allocator, list: *ArrayList(u8)) !void {
    // expect: 121:5: warning: this 'ignore' hides no borrow conflict: remove it
    // expect: 123:5: warning: this 'ignore' hides no borrow conflict: remove it
    //@ ignore borrow "there was a conflict here"
    try list.append(gpa, 1);
    //@ ignore borrow "nothing comes after this"
}

/// zct does not know what a function it cannot check borrows.
fn unread(x: f32) f32 {
    // expect: 130:16: error: unsupported construct: number '1.5'
    //@ ignore borrow "zct does not reach this"
    return x + 1.5;
}

/// Spec scenarios "No reason", "Empty reason" and "Unknown rule".
fn badly(gpa: Allocator, list: *ArrayList(u8)) !usize {
    // expect: 154:9: error: 'ignore borrow' needs a reason, as in '//@ ignore borrow "why it is safe"'
    // expect: 155:9: error: 'list' changes while 'old' still borrows from it
    // expect: 153:17: note: borrowed here
    // expect: 165:37: note: 'old' is used later here
    // expect: 156:9: error: 'ignore borrow' needs a reason, as in '//@ ignore borrow "why it is safe"'
    // expect: 157:9: error: 'ignore borrow' needs a reason, as in '//@ ignore borrow "why it is safe"'
    // expect: 158:16: error: cannot ignore 'overflow': 'borrow' is the only rule that can be ignored
    // expect: 159:9: error: 'ignore' needs a rule and a reason, as in '//@ ignore borrow "why it is safe"'
    // expect: 160:9: error: 'ignore' needs a rule and a reason, as in '//@ ignore borrow "why it is safe"'
    // expect: 161:9: error: 'ignore borrow' needs a reason, as in '//@ ignore borrow "why it is safe"'
    // expect: 162:23: error: the reason must be a Zig string, as in '//@ ignore borrow "why it is safe"'
    // expect: 163:23: error: the reason must be a Zig string, as in '//@ ignore borrow "why it is safe"'
    // expect: 164:29: error: 'ignore' takes nothing after the reason
    // expect: 21:9: note: ignored borrow conflict: add() never touches names for counts up to 200
    // expect: 32:9: note: ignored borrow conflict: only one
    // expect: 62:5: note: ignored borrow conflict: the condition is covered
    // expect: 99:5: note: ignored borrow conflict: the caller only reads the length
    // expect: 107:5: note: ignored borrow conflict: it has room for one more
    const old = list.items;
    //@ ignore borrow
    try list.append(gpa, 1);
    //@ ignore borrow ""
    //@ ignore borrow " \t\x20"
    //@ ignore overflow "it fits"
    //@ ignore
    //@ ignore "no rule"
    //@ ignore borrow because
    //@ ignore borrow "not closed
    //@ ignore borrow "bad \q escape"
    //@ ignore borrow "one" "two"
    return if (old.len == 0) 0 else old[0];
}

test "what the comments say holds" {
    const gpa = std.testing.allocator;
    var table: Table = .{};
    defer table.names.deinit(gpa);
    defer table.counts.deinit(gpa);
    try std.testing.expectEqual(0, try table.hidden(gpa));
    try std.testing.expectEqual(0, try table.next(gpa));
}
// expect: zct: 14 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 5 ignored borrow conflicts, 0 ownership gaps
