//@ check
//! What a function may do with its arguments that zct can read only in part
//! (ownership spec, "Functions zct reads in part").

const std = @import("std");
const Allocator = std.mem.Allocator;

const Message = union(enum) {
    resize: u32,
    write: struct { gpa: Allocator, data: []const u8 },

    fn deinit(m: Message) void {
        switch (m) {
            .write => |w| w.gpa.free(w.data),
            .resize => {},
        }
    }
};

const Queue = struct {
    items: [4]Message = undefined,
    len: usize = 0,

    /// zct does not know what comes after the number.
    fn push(q: *Queue, message: Message, full: bool) void {
        // expect: 27:22: error: unsupported construct: number '0.5'
        const load = 0.5;
        if (full and load < 1) return end(message);
        keep(q, message);
    }

    fn end(message: Message) void {
        message.deinit();
    }

    fn keep(q: anytype, message: Message) void {
        q.items[q.len] = message;
        q.len += 1;
    }

    fn send(q: *Queue, message: Message) void {
        q.push(message, false);
    }

    /// Only the other part of the function, which zct can read, has it.
    fn count(q: *Queue, text: []const u8) usize {
        // expect: 49:22: error: unsupported construct: number '0.5'
        const n = @max(q.len, text.len);
        const load = 0.5;
        return if (load > 1) 0 else n;
    }
};

/// Spec scenario "Argument that unread code gets".
fn queued(gpa: Allocator, q: *Queue) !void {
    const data = try gpa.dupe(u8, "x");
    q.push(.{ .write = .{ .gpa = gpa, .data = data } }, false);
}

/// Through a callee that zct can read.
fn sent(gpa: Allocator, q: *Queue) !void {
    const message: Message = .{ .write = .{ .gpa = gpa, .data = try gpa.dupe(u8, "x") } };
    q.send(message);
}

/// The readable paths free it and the others may keep it, which is no "on
/// some paths only".
fn sentOrFreed(q: *Queue, message: Message, closed: bool) void {
    if (closed) return message.deinit();
    q.send(message);
}

/// Spec scenario "Argument that only read code gets".
fn counted(gpa: Allocator, q: *Queue) !usize {
    // expect: 78:5: error: leak: 'text' is not freed before this return
    // expect: 77:22: note: 'text' is allocated here
    const text = try gpa.dupe(u8, "x");
    return q.count(text);
}

/// Spec scenario "Result of a function read in part".
const Buffer = struct {
    data: []u8,

    fn init(gpa: Allocator) !Buffer {
        // expect: 87:22: error: unsupported construct: number '0.5'
        const load = 0.5;
        const n: usize = if (load < 1) 2 else 1;
        return .{ .data = try gpa.alloc(u8, n) };
    }

    fn deinit(b: Buffer, gpa: Allocator) void {
        gpa.free(b.data);
    }
};

fn dropped(gpa: Allocator) !usize {
    // expect: 101:5: error: leak: 'b' is not deinitialized before this return
    // expect: 100:27: note: 'b' is made here
    const b: Buffer = try .init(gpa);
    return b.data.len;
}

test "functions read in part" {
    const gpa = std.testing.allocator;
    var q: Queue = .{};
    try queued(gpa, &q);
    try sent(gpa, &q);
    sentOrFreed(&q, .{ .resize = 1 }, true);
    for (q.items[0..q.len]) |m| m.deinit();
    _ = &.{ &counted, &dropped };
}
// expect: 37:11: note: 'q' is a type zct cannot read, so it assumes that operations on its values do not trap
