//! An error named through its set leaves the function as `error.Name` does
//! (ownership spec, "Errors named through their set").

//@ check

const std = @import("std");
const Allocator = std.mem.Allocator;

const Image = struct {
    pub const ReadError = error{InvalidData} || Allocator.Error;
};
const Alias = Image.ReadError;

fn named(gpa: Allocator, bad: bool) Image.ReadError![]u8 {
    const b = try gpa.alloc(u8, 4);
    errdefer gpa.free(b);
    if (bad) return Image.ReadError.InvalidData;
    return b;
}

fn alias(gpa: Allocator, bad: bool) Alias![]u8 {
    const b = try gpa.alloc(u8, 4);
    errdefer gpa.free(b);
    if (bad) return Alias.InvalidData;
    return b;
}

fn local(gpa: Allocator, bad: bool) ![]u8 {
    const Bad = error{Asked};
    const b = try gpa.alloc(u8, 4);
    errdefer gpa.free(b);
    if (bad) return Bad.Asked;
    return b;
}

fn library(gpa: Allocator, bad: bool) ![]u8 {
    const b = try gpa.alloc(u8, 4);
    errdefer gpa.free(b);
    if (bad) return Allocator.Error.OutOfMemory;
    if (b.len > 8) return std.fmt.BufPrintError.NoSpaceLeft;
    return b;
}

fn noErrdefer(gpa: Allocator, bad: bool) Image.ReadError![]u8 {
    // expect: 48:14: error: leak: 'b' is not freed if this fails
    // expect: 47:19: note: 'b' is allocated here
    const b = try gpa.alloc(u8, 4);
    if (bad) return Image.ReadError.InvalidData;
    return b;
}

fn compared(e: anyerror) bool {
    return e == Image.ReadError.InvalidData;
}

test "errors named through their set" {
    const gpa = std.testing.allocator;
    inline for (.{ named, alias, local, library, noErrdefer }) |f| gpa.free(try f(gpa, false));
    inline for (.{ named, alias, local, library }) |f| try std.testing.expect(std.meta.isError(f(gpa, true)));
    try std.testing.expect(compared(error.InvalidData));
}
