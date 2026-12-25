// options: --doubts error
//@ check
//! One place in the code is one doubt, whatever number of values it is about
//! (ownership spec, "One doubt for each place").
const std = @import("std");
const Allocator = std.mem.Allocator;
const List = std.ArrayList(u8);

/// Spec scenario "Two values in doubt at one place".
fn two(gpa: Allocator, xs: *List, ys: *List, change: *const fn (Allocator, *List, *List) void) u8 {
    // expect: 19:5: error: 'xs' may change while 'a' still borrows from it
    // expect: 17:15: note: borrowed here
    // expect: 21:12: note: 'a' is used later here
    // expect: 19:5: note: 'ys' may change while 'b' still borrows from it
    // expect: 18:15: note: borrowed here
    // expect: 21:19: note: 'b' is used later here
    const a = xs.items;
    const b = ys.items;
    change(gpa, xs, ys);
    if (a.len == 0 or b.len == 0) return 0;
    return a[0] | b[0];
}

fn nothing(_: Allocator, _: *List, _: *List) void {}

test "two values" {
    const gpa = std.testing.allocator;
    var xs: List = .empty;
    var ys: List = .empty;
    _ = two(gpa, &xs, &ys, &nothing);
}
// expect: 19:5: note: 'change' is unchecked: zct cannot find its declaration, so it assumes only its result's type where checked code calls it
// expect: 19:5: note: 'change' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: zct: 2 functions checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 1 doubt, 1 ownership gap
