//@ check
fn digit(digits: [10]u8, i: u8) u8 {
    // expect: 10:9: error: found compile log statement
    // expect: 10:21: note: known facts about 'i': i >= 0, i <= 255, i <= 10
    // expect: 11:18: error: cannot prove i < 10 (index out of bounds)
    // expect: 11:18: note: known facts: i >= 0, i <= 255, i <= 10
    // expect: 11:18: note: the facts allow i = 10
    // expect: 11:18: note: to fix: test 'if (i < 10)' first, or assert it at the start of the function
    if (i > 10) return 0;
    //@ @compileLog(i);
    return digits[i];
}
