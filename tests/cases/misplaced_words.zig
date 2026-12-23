//! A word where it does not belong is an error at the word, and so is ghost
//! code where no statement can go.
const std = @import("std");

// expect: 6:5: error: 'invariant' must come before a loop or a struct
//@ invariant |n| n >= 0
fn one() u8 {
    // expect: 9:9: error: 'ensures' must come before a function
    //@ ensures |r| r == 1
    const r: u8 = 1;
    // expect: 12:18: error: annotation must be on its own line
    const s = r; //@ assert(s == 1);
    return s;
}

// expect: 17:5: error: 'check' must be at the top of a file or before a function
//@ check
const two = 2;

// expect: 21:5: error: 'decreases' must come before a function or a loop
//@ decreases two
const three = 3;

// expect: 25:5: error: ghost code must be where a statement can go
//@ assert(two < three);
const four = 4;

// A misplaced word or ghost code that does not parse gets only its parse
// error.
// expect: 31:22: error: expected expression, found 'EOF'
//@ invariant |n| n <
fn five() void {}

// expect: 35:23: error: expected ',' after argument
//@ assert(two < three;
const six = 6;

fn seven(ok: bool) u8 {
    if (ok)
        // expect: 41:13: error: 'ignore' must come before a statement
        //@ ignore borrow "the comment would have to come before the 'if'"
        return 1;
    return 0;
}

// expect: 47:5: error: 'spec' must come before a function
//@ spec
test "ghost code and words in misplaced annotations change nothing Zig builds" {
    try std.testing.expectEqual(1, one());
}
