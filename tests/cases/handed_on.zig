// options: --doubts error
//@ check
//! Values that a callee puts into its result (ownership spec, "Values handed
//! on to a result"). Doubts are errors that say `may` or `possible` here, so
//! that each has its place.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Own = struct {
    buf: []u8,

    fn init(gpa: Allocator) !Own {
        return .{ .buf = try gpa.alloc(u8, 3) };
    }

    fn wrap(buf: []u8) Own {
        return .{ .buf = buf };
    }

    fn deinit(o: *Own, gpa: Allocator) void {
        gpa.free(o.buf);
    }
};

const Outer = struct {
    own: Own,
    n: usize = 0,

    fn init(own: Own) Outer {
        return .{ .own = own };
    }

    fn tryInit(gpa: Allocator, own: Own) !Outer {
        var o: Outer = .{ .own = own };
        o.n = 5;
        const x = try gpa.alloc(u8, 3);
        gpa.free(x);
        return o;
    }

    fn deinit(o: *Outer, gpa: Allocator) void {
        o.own.deinit(gpa);
    }
};

/// Spec scenario "Part of a result that its `deinit` frees": the caller of
/// `handedOn` has it.
fn handedOn(gpa: Allocator) !Outer {
    var own = try Own.init(gpa);
    errdefer own.deinit(gpa);
    return Outer.init(own);
}

fn handedTwice(gpa: Allocator) !void {
    var o: Outer = .init(.wrap(try gpa.alloc(u8, 3)));
    o.deinit(gpa);
}

fn handedOnAndLost(gpa: Allocator) !usize {
    // expect: 65:5: error: leak: 'o.own' is not deinitialized before this return
    // expect: 63:30: note: 'o.own' is made here
    var o: Outer = .init(try Own.init(gpa));
    o.n = 1;
    return o.n;
}

/// Spec scenario "Call that fails first": what it did not get stays here.
fn failsFirst(gpa: Allocator) !Outer {
    // expect: 73:12: error: leak: 'own' is not deinitialized if this fails
    // expect: 72:21: note: 'own' is made here
    const own = try Own.init(gpa);
    return try Outer.tryInit(gpa, own);
}

const Term = struct { n: usize };
const Wrapper = struct { term: *Term, k: usize };

fn wrap(gpa: Allocator, term: *Term) !*Wrapper {
    const w = try gpa.create(Wrapper);
    w.* = .{ .term = term, .k = 3 };
    return w;
}

fn free(gpa: Allocator, w: *Wrapper) void {
    const term = w.term;
    gpa.destroy(term);
    gpa.destroy(w);
}

fn freeAny(gpa: Allocator, maybe: ?*Wrapper) void {
    const w = maybe orelse return;
    gpa.destroy(w.term);
    gpa.destroy(w);
}

/// Spec scenario "Memory that a callee made": it leads to `term` too.
fn inMemory(gpa: Allocator) !*Wrapper {
    const term = try gpa.create(Term);
    errdefer gpa.destroy(term);
    term.* = .{ .n = 3 };
    return wrap(gpa, term);
}

fn freedWithIt(gpa: Allocator) !void {
    const term = try gpa.create(Term);
    term.* = .{ .n = 3 };
    const w = wrap(gpa, term) catch |err| {
        gpa.destroy(term);
        return err;
    };
    defer free(gpa, w);
    if (w.k > 2) return error.Big;
}

/// `freeAny` names it in a way that zct does not follow.
fn freedPerhaps(gpa: Allocator) !void {
    // expect: 127:1: error: possible leak: 'term' is not destroyed before it goes out of scope
    // expect: 120:22: note: 'term' is allocated here
    const term = try gpa.create(Term);
    term.* = .{ .n = 3 };
    const w = wrap(gpa, term) catch |err| {
        gpa.destroy(term);
        return err;
    };
    freeAny(gpa, w);
}

fn freedWithoutIt(gpa: Allocator) !void {
    // expect: 139:1: error: leak: 'term' is not destroyed before it goes out of scope
    // expect: 132:22: note: 'term' is allocated here
    const term = try gpa.create(Term);
    term.* = .{ .n = 3 };
    const w = wrap(gpa, term) catch |err| {
        gpa.destroy(term);
        return err;
    };
    gpa.destroy(w);
}

const Tree = struct { source: []const u8, n: usize };
const Handle = struct { tree: Tree };

fn parse(text: []const u8) Tree {
    return .{ .source = text, .n = 3 };
}

fn refresh(handle: *Handle, text: []const u8) void {
    handle.tree = parse(text);
}

/// Spec scenario "Memory of the caller that points at it": the handle may own
/// it, or only borrow it.
fn pointedAt(gpa: Allocator, handle: *Handle) !void {
    // expect: 159:1: error: possible leak: 'text' is not freed before it goes out of scope
    // expect: 157:22: note: 'text' is allocated here
    const text = try gpa.dupe(u8, "abc");
    refresh(handle, text);
}

const Event = struct { clipboard: ?[]u8 };
const Parsed = struct { event: Event, n: usize };

fn parsed(gpa: Allocator, n: usize) !Parsed {
    if (n == 0) return .{ .event = .{ .clipboard = null }, .n = 0 };
    return .{ .event = .{ .clipboard = try gpa.alloc(u8, n) }, .n = n };
}

/// Spec scenario "Result that a part speaks for": `n` says whether there is
/// a clipboard.
fn speaksForItself(gpa: Allocator, n: usize) !Parsed {
    // expect: 178:16: error: possible leak: 'result.event.clipboard' is not freed if this fails
    // expect: 176:24: note: 'result.event.clipboard' is allocated here
    // expect: 179:5: error: possible leak: 'result.event.clipboard' is not freed before this return
    // expect: 176:24: note: 'result.event.clipboard' is allocated here
    const result = try parsed(gpa, n);
    if (result.n != 0) return result;
    if (n > 4) return error.TooLong;
    return .{ .event = .{ .clipboard = null }, .n = n };
}

/// Spec scenario "Arms that are all errors": the `errdefer` runs.
fn allErrors(gpa: Allocator, n: usize) ![]u8 {
    const buf = try gpa.alloc(u8, 3);
    errdefer gpa.free(buf);
    if (n > 3) return switch (n) {
        4 => error.Four,
        else => error.Many,
    };
    return buf;
}

const State = std.heap.ArenaAllocator.State;

fn endArena(gpa: Allocator, state: State) void {
    var arena = state.promote(gpa);
    arena.deinit();
}

/// Spec scenario "State of an arena": who gets it has the arena.
fn givesState(gpa: Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    _ = try arena.allocator().alloc(u8, 3);
    endArena(gpa, arena.state);
}

fn endsTwice(gpa: Allocator) void {
    // expect: 213:5: error: use after free: 'arena' is already used up
    // expect: 212:5: note: 'arena' is used up by this call
    var arena: std.heap.ArenaAllocator = .init(gpa);
    endArena(gpa, arena.state);
    arena.deinit();
}

const Source = union(enum) { text: []u8, none };

/// Spec scenario "Prong that forgets its value".
fn looksFirst(gpa: Allocator, source: Source) void {
    switch (source) {
        .text => {},
        .none => {},
    }
    switch (source) {
        .text => |text| gpa.free(text),
        .none => {},
    }
}

fn freedAfterLook(gpa: Allocator) !void {
    const text = try gpa.dupe(u8, "abc");
    looksFirst(gpa, .{ .text = text });
}
// expect: 196:17: note: 'state.promote' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it
