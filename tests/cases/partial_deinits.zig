// options: --doubts error
//@ check
//! What a `deinit` frees and what it leaves, also through a pointer to the
//! value (ownership spec, "What a `deinit` leaves"). Doubts are errors that
//! say `may` or `possible` here, so that each has its place.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Reader = struct {
    gpa: Allocator,
    /// Not its own.
    static: []u8,
    extra: []u8,

    fn deinit(r: *Reader) void {
        r.gpa.free(r.extra);
    }
};

const Conn = struct { gpa: Allocator, reader: ?Reader };

/// Spec scenario "Part that the `deinit` leaves": who made the reader still
/// frees its buffer.
fn freesRest(conn: *Conn) void {
    if (conn.reader) |*reader| {
        reader.deinit();
        conn.gpa.free(reader.static);
        conn.reader = null;
    }
}

fn freesPartTwice(conn: *Conn) void {
    // expect: 38:9: error: double free: 'reader.extra' is already deinitialized
    // expect: 37:9: note: 'reader' is deinitialized here
    if (conn.reader) |*reader| {
        reader.deinit();
        conn.gpa.free(reader.extra);
        conn.reader = null;
    }
}

/// Spec scenario "Value that a capture points at": `reader` is another name
/// of `conn.reader`.
fn endsTwice(conn: *Conn) void {
    // expect: 50:9: error: double free: 'conn.reader' is already deinitialized
    // expect: 49:9: note: 'conn.reader' is deinitialized here
    if (conn.reader) |*reader| {
        reader.deinit();
        reader.deinit();
    }
}

const Pair = struct {
    a: Reader,
    b: ?Reader,

    fn init(gpa: Allocator, both: bool) !Pair {
        var a = try make(gpa);
        errdefer a.deinit();
        var b: ?Reader = null;
        if (both) b = try make(gpa);
        return .{ .a = a, .b = b };
    }

    fn deinit(p: *Pair) void {
        p.a.deinit();
        if (p.b) |*b| b.deinit();
    }
};

fn make(gpa: Allocator) !Reader {
    return .{ .gpa = gpa, .static = &.{}, .extra = try gpa.alloc(u8, 4) };
}

/// The `deinit` of `Pair` frees `b` where there is one.
fn failsAfter(gpa: Allocator) !Pair {
    var pair = try Pair.init(gpa, true);
    errdefer pair.deinit();
    gpa.free(try gpa.alloc(u8, 4));
    return pair;
}

/// Spec scenario "`deinit` that frees its own memory".
const Node = struct {
    gpa: Allocator,
    text: []u8,

    fn init(gpa: Allocator) !*Node {
        const node = try gpa.create(Node);
        errdefer gpa.destroy(node);
        node.* = .{ .gpa = gpa, .text = try gpa.alloc(u8, 4) };
        return node;
    }

    fn deinit(node: *Node) void {
        const gpa = node.gpa;
        gpa.free(node.text);
        gpa.destroy(node);
    }
};

fn usesNode(gpa: Allocator) !usize {
    const made = try Node.init(gpa);
    defer made.deinit();
    return made.text.len;
}

fn endsNodeTwice(gpa: Allocator) !void {
    // expect: 114:5: error: double free: 'made' is already used up
    // expect: 113:5: note: 'made' is used up by this call
    const made = try Node.init(gpa);
    made.deinit();
    gpa.destroy(made);
}

/// A `deinit` by value frees the same fields.
const Copied = struct {
    gpa: Allocator,
    text: []u8,

    fn deinit(c: Copied) void {
        c.gpa.free(c.text);
    }
};

fn copiedText(c: Copied) u8 {
    // expect: 132:5: error: 'c' is deinitialized while 'text' still borrows from it
    // expect: 131:18: note: borrowed here
    // expect: 134:12: note: 'text' is used later here
    const text = c.text;
    c.deinit();
    if (text.len == 0) return 0;
    return text[0];
}

/// Spec scenario "`deinit` that a flag turns off": `finish` hands the memory
/// over, and says so. zct cannot tell which it is at the `defer`.
const Builder = struct {
    gpa: Allocator,
    text: []u8,
    finished: bool = false,

    fn deinit(b: *Builder) void {
        if (b.finished) return;
        b.gpa.free(b.text);
    }

    fn finish(b: *Builder) []u8 {
        b.finished = true;
        return b.text;
    }
};

fn builds(gpa: Allocator) ![]u8 {
    // expect: 159:11: error: '.{ .gpa = gpa, .text = try gpa.alloc(u8, 4) }.text' is deinitialized while 'b.finish()' may still borrow from it
    // expect: 160:12: note: borrowed here
    var b: Builder = .{ .gpa = gpa, .text = try gpa.alloc(u8, 4) };
    defer b.deinit();
    return b.finish();
}

const Flat = struct {
    chunks: std.ArrayList(u32),

    const empty: Flat = .{ .chunks = .empty };

    fn deinit(f: *Flat, gpa: Allocator) void {
        f.chunks.deinit(gpa);
    }
};

const Window = struct {
    chunks: std.ArrayList(u32),

    /// zct cannot read an `if (comptime ...)`, so it says nothing about this function,
    /// and cannot tell that the result owns nothing.
    fn view(w: *Window) Flat {
        // expect: 182:13: error: unsupported construct: 'comptime'
        var flat: Flat = .empty;
        flat.chunks = w.chunks;
        if (comptime std.debug.runtime_safety) return flat;
        return flat;
    }

    fn next(w: *Window) Flat {
        return w.view();
    }
};

/// Spec scenario "Result that may own nothing": the doubt about it stays
/// one for the callers of the callers.
fn views(w: *Window) usize {
    // expect: 197:5: error: possible leak: 'flat' is not deinitialized before this return
    // expect: 196:18: note: 'flat' is made here
    const flat = w.next();
    return flat.chunks.items.len;
}
