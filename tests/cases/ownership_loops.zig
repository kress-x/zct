//@ check
//! Resources that code uses up and makes again, and resources with parts.
const std = @import("std");
const Allocator = std.mem.Allocator;

const Builder = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(u8) = .empty,

    fn deinit(b: *Builder) void {
        b.arena.deinit();
        b.list.deinit(b.gpa);
    }
};
const Gen = struct { builder: Builder, n: u32 = 0 };

/// Another value takes the place of the freed one in each round.
fn inVariable(gpa: Allocator, n: usize) !void {
    var buf = try gpa.alloc(u8, 1);
    defer gpa.free(buf);
    for (0..n) |i| {
        gpa.free(buf);
        buf = &.{};
        buf = try gpa.alloc(u8, i);
    }
}

fn arenaVariable(gpa: Allocator, n: usize) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (0..n) |_| {
        arena.deinit();
        arena = std.heap.ArenaAllocator.init(gpa);
    }
}

/// The second round frees what the first one freed.
fn notAgain(gpa: Allocator, n: usize) !void {
    // expect: 43:20: error: double free: 'buf' is already freed
    // expect: 44:1: error: leak: 'buf' is not freed before it goes out of scope
    const buf = try gpa.alloc(u8, 1);
    for (0..n) |_| gpa.free(buf);
}

fn inField(gpa: Allocator, n: usize) void {
    var b: Builder = .{ .gpa = gpa, .arena = .init(gpa) };
    defer b.deinit();
    for (0..n) |_| {
        b.arena.deinit();
        b.arena = std.heap.ArenaAllocator.init(gpa);
    }
}

fn deeper(gpa: Allocator, n: usize) void {
    var c: Gen = .{ .builder = .{ .gpa = gpa, .arena = .init(gpa) } };
    defer c.builder.deinit();
    for (0..n) |_| {
        c.builder.arena.deinit();
        c.builder.arena = std.heap.ArenaAllocator.init(gpa);
    }
}

const Process = struct {
    name: []u8,

    fn deinit(z: *Process, gpa: Allocator) void {
        gpa.free(z.name);
    }

    fn destroy(z: *Process, gpa: Allocator) void {
        z.deinit(gpa);
        gpa.destroy(z);
    }
};

const Step = struct {
    process: ?*Process = null,

    fn deinit(s: *Step, gpa: Allocator) void {
        if (s.process) |z| {
            z.destroy(gpa);
            s.process = null;
        }
    }
};

/// `destroy` uses up the parts first, and they are gone here.
fn twice(gpa: Allocator, z: *Process) void {
    // expect: 92:5: error: double free: 'z' is already deinitialized
    z.deinit(gpa);
    z.destroy(gpa);
}

test "loops" {
    const gpa = std.testing.allocator;
    try inVariable(gpa, 3);
    arenaVariable(gpa, 3);
    inField(gpa, 3);
    deeper(gpa, 3);
    try notAgain(gpa, 1);
    const z = try gpa.create(Process);
    z.name = try gpa.alloc(u8, 2);
    var s: Step = .{ .process = z };
    s.deinit(gpa);
    // It frees `z.name` twice.
    _ = &twice;
}
