//! `//@ @compileLog(x);` prints what zct knows about `x` there, and changes
//! nothing else that zct says.
//@ check
const std = @import("std");
const assert = std.debug.assert;

fn afterTest(xs: []const u8, i: usize) u8 {
    // expect: 11:9: error: found compile log statement
    // expect: 11:21: note: known facts about 'i': xs.len >= 0, xs.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615, i < xs.len
    if (i >= xs.len) return 0;
    //@ @compileLog(i);
    return xs[i];
}

fn contradictingTests(a: usize) usize {
    // expect: 19:13: error: found compile log statement
    // expect: 19:13: note: no run reaches this
    if (a > 3) if (a < 2) {
        //@ @compileLog(a);
        return 1;
    };
    return a;
}

fn afterReturn(a: usize) usize {
    // expect: 29:9: error: found compile log statement
    // expect: 29:9: note: no run reaches this
    if (a > 3) return 1 else return 2;
    //@ @compileLog();
}

fn reached(a: usize) usize {
    // expect: 35:9: error: found compile log statement
    // expect: 35:9: note: a run may reach this
    //@ @compileLog();
    return a;
}

fn severalPaths(a: u8, b: bool, c: u8) u8 {
    // expect: 52:9: error: found compile log statement
    // expect: 52:21: note: 'b' is false
    // expect: 52:24: note: known facts about 'x': x == a, a >= 0, a <= 255
    // expect: 52:27: note: known facts about 'c': c >= 0, c <= 255
    // expect: 52:21: note: 'b' is true
    // expect: 52:24: note: 'x' is 2
    var x: u8 = 1;
    if (b) {
        x = 2;
    } else {
        x = a;
    }
    //@ @compileLog(b, x, c);
    return x | c;
}

fn slice(xs: []const u8) usize {
    // expect: 60:9: error: found compile log statement
    // expect: 60:21: note: known facts about 'xs': xs.len >= 0, xs.len <= 18446744073709551615, xs.len >= 3
    if (xs.len < 3) return 0;
    //@ @compileLog(xs);
    return xs.len;
}

fn oneValue(a: u8) u8 {
    // expect: 69:9: error: found compile log statement
    // expect: 69:21: note: 'a' is 4, known facts: a >= 0, a <= 255, a >= 4, a <= 4
    // expect: 69:24: note: 'a + 1' is 5, known facts: a >= 0, a <= 255, a >= 4, a <= 4
    if (a < 4 or a > 4) return 0;
    //@ @compileLog(a, a + 1);
    return a;
}

/// `down` on the right is what it was before `down -= 1`.
fn changed(xs: []const u8) usize {
    // expect: 80:13: error: found compile log statement
    // expect: 80:25: note: known facts about 'down': down == down (earlier) - 1, xs.len >= 0, xs.len <= 18446744073709551615, down (earlier) >= 0, down (earlier) <= 18446744073709551615, down (earlier) <= xs.len, down (earlier) > 0, down (earlier) - 1 >= 0
    var down = xs.len;
    while (down > 0) {
        down -= 1;
        //@ @compileLog(down);
    }
    return down;
}

const Counter = struct { n: u8, last: ?u8 };

fn throughPointer(c: *Counter) void {
    // expect: 94:9: error: found compile log statement
    // expect: 94:21: note: known facts about 'before': before == c.*.n (earlier), c.*.n (earlier) >= 0, c.*.n (earlier) <= 255
    // expect: 94:29: note: 'c.n' is 7, known facts: c.*.n >= 0, c.*.n <= 255, c.*.n == 7
    // expect: 94:34: note: known facts about 'c': c.*.n >= 0, c.*.n <= 255, c.*.n == 7
    const before = c.n;
    c.n = 7;
    //@ @compileLog(before, c.n, c);
    c.last = before;
}

const Color = enum { red, green, blue };
const Shape = union(enum) { circle: u8, square: u16, none };

fn otherTypes(color: Color, o: ?u8, s: Shape, f: f32) f32 {
    // expect: 116:9: error: found compile log statement
    // expect: 116:21: note: known facts about 'color': color != .red
    // expect: 116:28: note: no known facts about 'o'
    // expect: 116:31: note: no known facts about 's'
    // expect: 116:34: note: no known facts about 'f'
    // expect: 118:13: error: found compile log statement
    // expect: 118:25: note: known facts about 'o': o != null, v >= 0, v <= 255
    // expect: 122:13: error: found compile log statement
    // expect: 122:25: note: 'o' is null
    // expect: 126:17: error: found compile log statement
    // expect: 126:29: note: known facts about 's': s == .circle
    // expect: 132:13: error: found compile log statement
    // expect: 132:25: note: 'color' is .blue
    if (color == .red) return f;
    //@ @compileLog(color, o, s, f);
    if (o) |v| {
        //@ @compileLog(o);
        if (v > 3) return f;
    }
    if (o == null) {
        //@ @compileLog(o);
    }
    switch (s) {
        .circle => |r| {
            //@ @compileLog(s);
            if (r > 3) return f;
        },
        else => {},
    }
    if (color == .blue) {
        //@ @compileLog(color);
    }
    return f;
}

/// The logs are no other statements before the `assert`s, which callers
/// still prove.
fn precondition(a: u8) u8 {
    // expect: 144:9: error: found compile log statement
    // expect: 144:21: note: known facts about 'a': a >= 0, a <= 255, a < 10, a > 2
    // expect: 146:9: error: found compile log statement
    // expect: 146:21: note: known facts about 'a': a >= 0, a <= 255, a < 10, a > 2
    //@ @compileLog(a);
    assert(a < 10);
    //@ @compileLog(a);
    //@ assert(a > 2);
    return a;
}

fn caller() u8 {
    // expect: 159:28: error: cannot prove precondition(5) + precondition(12) <= 255 (u8 overflow)
    // expect: 159:28: note: known facts: precondition(5) >= 0, precondition(5) <= 255, precondition(12) >= 0, precondition(12) <= 255
    // expect: 159:28: note: the facts allow precondition(5) = 255, precondition(12) = 1
    // expect: 159:28: note: to fix: assert a bound at the start of the function, or use '+%'
    // expect: 159:30: error: cannot prove 12 < 10 (precondition)
    // expect: 159:30: note: known facts: precondition(5) >= 0, precondition(5) <= 255
    // expect: 145:5: note: precondition of 'precondition' declared here
    return precondition(5) + precondition(12);
}

/// Nor do they end the hypotheses of a law.
//@ law
fn hypothesis(a: u8) void {
    // expect: 167:9: error: found compile log statement
    // expect: 167:21: note: known facts about 'a': a >= 0, a <= 255, a < 5
    //@ @compileLog(a);
    assert(a < 5);
    assert(a < 6);
}

/// An index in the log is no claim: the code after it proves its own.
fn otherErrors(xs: []const u8, i: usize, a: u8) u8 {
    // expect: 185:9: error: found compile log statement
    // expect: 185:21: note: known facts about 'xs[i]': xs[i] >= 0, xs[i] <= 255
    // expect: 185:28: note: known facts about 'i': i >= 0, i <= 18446744073709551615
    // expect: 186:17: error: cannot prove i < xs.len (index out of bounds)
    // expect: 186:17: note: known facts: xs.len >= 0, xs.len <= 18446744073709551615, i >= 0, i <= 18446744073709551615
    // expect: 186:17: note: the facts allow xs.len = 0, i = 0
    // expect: 186:17: note: to fix: test 'if (i < xs.len)' first, or assert it at the start of the function
    // expect: 187:14: error: cannot prove x + a <= 255 (u8 overflow)
    // expect: 187:14: note: known facts: a >= 0, a <= 255, xs[i] >= 0, xs[i] <= 255
    // expect: 187:14: note: the facts allow xs[i] = 255, a = 1
    // expect: 187:14: note: to fix: assert a bound at the start of the function, or use '+%'
    //@ @compileLog(xs[i], i);
    const x = xs[i];
    return x + a;
}

fn generic(comptime T: type, x: T) T {
    // expect: 193:9: error: found compile log statement
    // expect: 193:21: note: no known facts about 'x'
    //@ @compileLog(x);
    return x;
}

/// zct does not check a function in the body of another.
fn outer(x: u8) u8 {
    // expect: 205:17: error: found compile log statement
    // expect: 205:17: note: zct did not check this code
    // expect: 204:9: note: 'inner' is unchecked: zct does not check a function declared in the body of another
    // expect: 204:9: note: 'inner' is unchecked: zct assumes only its signature where checked code calls it
    const S = struct {
        fn inner(y: u8) u8 {
            //@ @compileLog(y);
            return y;
        }
    };
    return S.inner(x);
}

test "a law's hypotheses" {
    hypothesis(3);
}
