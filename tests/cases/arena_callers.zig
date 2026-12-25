// options: --doubts note
//@ check
//! Which `Allocator` parameters are arenas, the callers say (ownership
//! spec, "Arenas behind parameters").

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Spec scenario "Every caller has an arena".
fn everyCaller(alloc: Allocator) !usize {
    const a = try alloc.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

/// It passes on what it gets.
fn between(alloc: Allocator) !usize {
    const same = alloc;
    return everyCaller(same);
}

/// Spec scenario "One caller without".
fn oneWithout(alloc: Allocator) !usize {
    // expect: 27:5: error: leak: 'a' is not freed before this return
    // expect: 26:19: note: 'a' is allocated here
    // expect: 137:13: note: this call passes 'alloc' a general-purpose allocator
    const a = try alloc.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

/// Spec scenario "Arena in name only".
fn inNameOnly(arena: Allocator) !usize {
    // expect: 39:5: error: leak: 'a' is not freed before this return
    // expect: 38:19: note: 'a' is allocated here
    // expect: 138:13: note: this call passes 'arena' a general-purpose allocator
    // expect: 50:5: note: possible leak: 'a' is not freed before this return
    // expect: 49:19: note: 'a' is allocated here
    // expect: 130:13: note: zct cannot tell whether 'alloc' is an arena's allocator in this call
    const a = try arena.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

fn inName(arena: Allocator) !usize {
    const a = try arena.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

/// One caller has an arena, and zct cannot tell what the other has.
fn unclear(alloc: Allocator) !usize {
    const a = try alloc.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

/// `reflected` calls it in code that zct cannot read, by its name.
const Copied = struct {
    name: []const u8,
    text: []const u8,
    fn copyInto(self: Copied, alloc: Allocator) !Copied {
        return .{ .name = try alloc.dupe(u8, self.name), .text = try alloc.dupe(u8, self.text) };
    }
};

fn reflected(alloc: Allocator, comptime T: type, x: T) !T {
    return if (@hasDecl(T, "copyInto")) x.copyInto(alloc) else x;
}

const Fields = struct {
    one: Copied,

    fn copy(self: *const Fields, gpa: Allocator) !std.heap.ArenaAllocator {
        // expect: 75:9: error: unsupported construct: 'inline' loop
        var state: std.heap.ArenaAllocator = .init(gpa);
        errdefer state.deinit();
        var out = self.*;
        const alloc = state.allocator();
        inline for (@typeInfo(Fields).@"struct".field_names, @typeInfo(Fields).@"struct".field_types) |name, T| {
            @field(out, name) = try reflected(alloc, T, @field(self, name));
        }
        return state;
    }
};

/// Nothing calls it, so its name says it.
fn uncalled(arena: Allocator) !usize {
    const a = try arena.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

/// Spec scenario "Call that may be of another function": `opens` may call it,
/// and its name says that it gets an arena.
fn openWith(arena: Allocator) !usize {
    const a = try arena.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

fn opens(gpa: Allocator, file: anytype) !usize {
    return file.openWith(gpa);
}

/// Nothing says that this is one.
fn uncalledOther(alloc: Allocator) !usize {
    // expect: 104:5: error: leak: 'a' is not freed before this return
    // expect: 103:19: note: 'a' is allocated here
    const a = try alloc.alloc(u8, 1);
    return if (a.len == 0) 0 else a[0];
}

/// Only a call that passes an arena on to itself.
fn again(alloc: Allocator, n: usize) !usize {
    const a = try alloc.alloc(u8, n);
    if (n == 0) return a.len;
    return again(alloc, n - 1);
}

fn caller(gpa: Allocator) !void {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const alloc = state.allocator();
    _ = try between(alloc);
    _ = try everyCaller(state.allocator());
    _ = try oneWithout(alloc);
    _ = try again(alloc, 3);
    _ = try inNameOnly(alloc);
    _ = try unclear(alloc);
}

/// Nothing calls it, so zct cannot tell what `alloc` is: that does not take
/// `inName` its name, and is not enough for `unclear`.
fn uncalledCaller(alloc: Allocator) !void {
    _ = try inName(alloc);
    _ = try unclear(alloc);
}

/// What these two make leaks.
fn general() !void {
    // expect: 137:24: error: unsupported construct: name 'gpa'
    const gpa = std.heap.smp_allocator;
    _ = try oneWithout(gpa);
    _ = try inNameOnly(gpa);
}

/// A build frees all that it made at once.
fn build(b: *std.Build) !void {
    const a = try b.allocator.alloc(u8, 1);
    _ = try ofBuild(b.allocator, a.len);
}

fn ofBuild(alloc: Allocator, n: usize) !usize {
    const a = try alloc.alloc(u8, n);
    return if (a.len == 0) 0 else a[0];
}

test "arenas behind parameters" {
    const gpa = std.testing.allocator;
    try caller(gpa);
    try general();
    const fields: Fields = .{ .one = .{ .name = "a", .text = "b" } };
    var state = try fields.copy(gpa);
    state.deinit();
    _ = &.{ &uncalled, &uncalledOther, &uncalledCaller, &build };
}
// expect: 63:41: note: 'x.copyInto' is unchecked: zct cannot find its declaration, so it assumes only its result's type where checked code calls it
// expect: 96:12: note: 'file.openWith' is unchecked: zct cannot find its declaration, so it assumes only its result's type where checked code calls it
// expect: 63:41: note: 'x.copyInto' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 96:12: note: 'file.openWith' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
