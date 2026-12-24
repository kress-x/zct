//! `@bitSizeOf` and `@sizeOf` of an integer are its size, also in the notes.

//@ check
fn past(xs: []const u8, n: usize) u8 {
    // expect: 10:14: error: cannot prove n < xs.len (index out of bounds)
    // expect: 10:14: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, n >= 0, n <= 18446744073709551615, n > 64
    // expect: 10:14: note: the facts allow xs.len = 0, n = 65
    // expect: 10:14: note: to fix: test 'if (n < xs.len)' first, or assert it at the start of the function
    if (n <= @bitSizeOf(u64)) return 0;
    return xs[n];
}
