//@ check
//! What zct does not track (ownership spec, "Shapes outside the
//! discipline"): parent pointers, cycles, `@ptrCast` and `[*]T`. Only a
//! `trusted` function may make or use them.
const std = @import("std");
const Allocator = std.mem.Allocator;

const Node = struct { left: ?*Node = null, parent: ?*Node = null, first: *Node, kids: []Node = &.{} };
/// Spec scenario "Parent pointer", ...
fn direct(node: *Node) void {
    // expect: 12:5: error: 'node' leads back to 'node.first.parent', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them
    node.first.parent = node;
}

/// ... through a capture, ...
fn viaCapture(node: *Node) void {
    // expect: 18:24: error: 'node' leads back to 'l.parent', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them
    if (node.left) |l| l.parent = node;
}

/// ... through another name, ...
fn viaLocal(node: *Node) void {
    // expect: 25:5: error: 'node' leads back to 'l.parent', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them
    const l = node.first;
    l.parent = node;
}

/// ... for each element, ...
fn eachKid(node: *Node) void {
    // expect: 31:26: error: 'node' leads back to 'k.parent', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them
    for (node.kids) |*k| k.parent = node;
}

/// ... and from either end.
fn fresh(gpa: Allocator, node: *Node) !void {
    // expect: 39:5: error: 'c' leads back to 'node.left', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them
    const c = try gpa.create(Node);
    c.* = .{ .first = node };
    node.left = c;
}

fn freshAfter(gpa: Allocator, node: *Node) !void {
    // expect: 48:5: error: 'c' changes through 'c.parent' while 'node.left' still borrows from it
    // expect: 47:5: note: borrowed here
    // expect: 48:5: error: 'node' leads back to 'c.parent', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them
    const c = try gpa.create(Node);
    node.left = c;
    c.parent = node;
}

fn toItself(node: *Node) void {
    // expect: 53:5: error: 'node' leads back to 'node.first', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them
    node.first = node;
}

fn noCycle(node: *Node, other: *Node) void {
    other.kids = &.{};
    node.first = other;
}

fn rest(node: *Node) void {
    if (node.left) |l| node.left = l.left;
}

/// The same code in a `trusted` function is not checked.
//@ trusted
fn directTrusted(node: *Node) void {
    node.first.parent = node;
}

fn casts(p: *u32) u32 {
    // expect: 73:21: error: unsupported construct: '@ptrCast'
    const q: *i32 = @ptrCast(p);
    q.* = 1;
    return p.*;
}

fn many(p: [*]u8) u8 {
    // expect: 80:13: error: unsupported construct: indexing
    return p[0];
}

fn manyFrom(xs: []u8) u8 {
    // expect: 85:17: error: unsupported construct: field access
    const p = xs.ptr;
    return p[0];
}

//@ trusted
fn castsTrusted(p: *u32) u32 {
    const q: *i32 = @ptrCast(p);
    q.* = 1;
    return p.*;
}

fn calls(node: *Node, p: *u32) u32 {
    directTrusted(node);
    return castsTrusted(p);
}

test "shapes" {
    const gpa = std.testing.allocator;
    var a: Node = .{ .first = undefined };
    var b: Node = .{ .first = &a };
    direct(&b);
    viaCapture(&b);
    viaLocal(&b);
    eachKid(&b);
    noCycle(&b, &a);
    rest(&b);
    toItself(&b);
    try fresh(gpa, &b);
    gpa.destroy(b.left.?);
    try freshAfter(gpa, &b);
    gpa.destroy(b.left.?);
    var x: u32 = 0;
    _ = casts(&x);
    var bytes = "a".*;
    _ = many(&bytes);
    _ = manyFrom(&bytes);
    b.first = &a;
    _ = calls(&b, &x);
}
// expect: 67:1: note: 'directTrusted' is trusted: zct does not check its body
// expect: 90:1: note: 'castsTrusted' is trusted: zct does not check its body
// expect: 97:5: note: 'directTrusted' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 98:12: note: 'castsTrusted' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
