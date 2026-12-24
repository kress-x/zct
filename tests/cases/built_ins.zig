//! Built-ins that do nothing at run time or only give a value, and
//! `comptime` blocks. zct reads them; the casts of pointers it does not.

const std = @import("std");

const Point = struct { x: u8, y: u8, coords: [4]u8 };

fn trace(at: std.builtin.SourceLocation) u32 {
    return at.line;
}

//@ check
fn traced(gpa: std.mem.Allocator) !void {
    // expect: 19:1: error: leak: 'kept' is not freed before it goes out of scope
    const zone = trace(@src());
    _ = zone;
    const kept = try gpa.alloc(u8, 4);
    _ = kept;
}

//@ check
fn bits(xs: []const u8, n: usize) u8 {
    // expect: 25:14: error: cannot prove n < xs.len (index out of bounds)
    if (n <= @bitSizeOf(u64)) return 0;
    return xs[n];
}

//@ check
fn bytes(xs: []const u8) u8 {
    if (xs.len < @sizeOf(u32)) return 0;
    return xs[3];
}

/// The size of another type is some number.
//@ check
fn header(xs: []const u8) u8 {
    // expect: 39:14: error: cannot prove 1 < xs.len (index out of bounds)
    if (xs.len < @sizeOf(Point)) return 0;
    return xs[1];
}

//@ check
fn hints(xs: []const u8) u8 {
    // expect: 55:14: error: cannot prove 1 < xs.len (index out of bounds)
    @setRuntimeSafety(true);
    @setFloatMode(.optimized);
    if (xs.len == 0) {
        @branchHint(.cold);
        return 0;
    }
    comptime {
        @setEvalBranchQuota(2000);
        if (@offsetOf(Point, "x") > 100) @compileError("too far");
    }
    return xs[1];
}

/// Either answer is possible.
//@ check
fn asked(xs: []const u8) u8 {
    // expect: 63:68: error: cannot prove 0 < xs.len (index out of bounds)
    // expect: 64:33: error: cannot prove 1 < xs.len (index out of bounds)
    if (@hasField(Point, "z") or @hasDecl(Point, "init")) return xs[0];
    if (@inComptime()) return xs[1];
    return 0;
}

fn set(x: *u8) void {
    x.* = 4;
}

/// Code may write a field through `@field`, so zct forgets what the struct
/// held.
//@ check
fn throughField(xs: []const u8) u8 {
    // expect: 79:28: error: cannot prove 0 < xs.len (index out of bounds)
    var p: Point = .{ .x = 1, .y = 1, .coords = undefined };
    set(&@field(p, "x"));
    if (p.x != 1) return xs[0];
    return 0;
}

//@ check
fn throughFieldInLoop(xs: []const u8) u8 {
    // expect: 89:32: error: cannot prove 0 < xs.len (index out of bounds)
    var p: Point = .{ .x = 1, .y = 1, .coords = undefined };
    var i: usize = 0;
    while (i < 3) : (i += 1) {
        if (p.x != 1) return xs[0];
        @field(p, "coords")[0] = 4;
    }
    return 0;
}

/// Zig knows which field this writes, and zct does not.
//@ check
fn toField(p: *Point) void {
    // expect: 99:5: error: unsupported construct: '@field'
    @field(p, "x") = 3;
}

//@ check
fn put(comptime T: type, x: T, out: *T) void {
    out.* = x;
}

/// A local that holds a type is no argument of its own.
//@ check
fn typeInLocal(x: *u8) void {
    const info = @typeInfo(*u8);
    const Child = info.pointer.child;
    var y: u8 = 0;
    put(Child, x.*, &y);
}

//@ check
fn cast(x: *u8) *i8 {
    // expect: 119:12: error: unsupported construct: '@ptrCast'
    return @ptrCast(x);
}
