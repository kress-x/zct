//! Memory: what slices and pointers point at. A read of an element or of
//! `p.*` is a value of memory as it is now; a write gives that memory a new
//! version, after which only what the write itself shows is known, since
//! another slice or pointer of the same type may point at the same place.
//! A call that may write through its arguments, a loop that may write and
//! a join with an arm that writes do the same. Provisional name.
//@ check
const std = @import("std");
const assert = std.debug.assert;

const Pair = struct { a: u32, b: u32 };

/// Two slices may be the same: the second write may change `xs[0]`.
fn aliased(xs: []u8, ys: []u8) void {
    // expect: 21:5: error: cannot prove xs[0] == 1 (assert)
    // expect: 21:5: note: no known facts share a variable with the claim
    // expect: 21:5: note: the facts allow xs[0] = 0
    if (xs.len == 0 or ys.len == 0) return;
    xs[0] = 1;
    ys[0] = 2;
    assert(xs[0] == 1);
}

/// A write shows the value written.
fn written(xs: []u8, i: usize) void {
    if (i >= xs.len) return;
    xs[i] = 5;
    assert(xs[i] == 5);
}

/// A write changes no length.
fn lengthKept(xs: []u8) u8 {
    if (xs.len < 2) return 0;
    xs[0] = 1;
    return xs[1];
}

/// A capture of a `for` is the element it reads, until a write.
fn captured(xs: []const u8) void {
    for (xs, 0..) |x, i| assert(x == xs[i]);
}

fn capturedThenWritten(xs: []u8, ys: []u8) void {
    // expect: 50:9: error: cannot prove x == xs[i] (assert)
    // expect: 50:9: note: known facts: xs[i] (earlier) >= 0, xs[i] (earlier) <= 255
    // expect: 50:9: note: the facts allow xs[i] = 0, xs[i] (earlier) = 1
    if (ys.len == 0) return;
    for (xs, 0..) |x, i| {
        ys[0] = 0;
        assert(x == xs[i]);
    }
}

/// What a pointer points at, read after a write.
fn store(p: *u32) void {
    p.* = 5;
    assert(p.* == 5);
}

/// A write to a field keeps the integer fields beside it.
fn sibling(p: *Pair) void {
    const b = p.b;
    p.a = 1;
    assert(p.b == b);
    assert(p.a == 1);
}

fn setFive(out: *u32) void {
    out.* = 5;
}

fn get(p: *const u32) u32 {
    return p.*;
}

/// A call given `&x` for a mutable pointer may change `x`: only its type
/// is known after.
fn outParam() u32 {
    // expect: 85:14: error: cannot prove x + 1 <= 4294967295 (u32 overflow)
    // expect: 85:14: note: known facts: x >= 0, x <= 4294967295
    // expect: 85:14: note: the facts allow x = 4294967295
    // expect: 85:14: note: to fix: assert a bound at the start of the function, or use '+%'
    var x: u32 = 0;
    setFive(&x);
    return x + 1;
}

/// For a `*const` pointer, `x` keeps its value.
fn constParam() void {
    const x: u32 = 3;
    _ = get(&x);
    assert(x == 3);
}

/// What `&x` points at is `x`, which no slice or pointer from before
/// points at.
fn localNotMemory(p: *u32) void {
    const before = p.*;
    var x: u32 = 0;
    setFive(&x);
    assert(p.* == before);
}

/// A call given a mutable pointer may write what it points at.
fn callStores(p: *u32, q: *u32) void {
    // expect: 111:5: error: cannot prove q.* == before (assert)
    // expect: 111:5: note: known facts: q.* (earlier) >= 0, q.* (earlier) <= 4294967295
    // expect: 111:5: note: the facts allow q.* = 1, q.* (earlier) = 0
    const before = q.*;
    setFive(p);
    assert(q.* == before);
}

fn clearFirst(xs: []u8) void {
    if (xs.len > 0) xs[0] = 0;
}

fn sum(xs: []const u8) u32 {
    var total: u32 = 0;
    for (xs) |x| total +%= x;
    return total;
}

/// A call given a mutable slice may write what it points at.
fn callWrites(xs: []u8, ys: []u8) void {
    // expect: 132:5: error: cannot prove xs[0] == before (assert)
    // expect: 132:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 132:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    clearFirst(ys);
    assert(xs[0] == before);
}

/// A call given a `const` slice writes nothing.
fn callReads(xs: []u8, ys: []const u8) void {
    if (xs.len == 0) return;
    const before = xs[0];
    _ = sum(ys);
    assert(xs[0] == before);
}

/// A loop that may write forgets what memory held before it.
fn loopWrites(xs: []u8, ys: []u8) void {
    // expect: 151:5: error: cannot prove xs[0] == before (assert)
    // expect: 151:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 151:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    for (0..ys.len) |i| ys[i] = 0;
    assert(xs[0] == before);
}

/// So does a loop that calls a function that may write.
fn loopCallWrites(xs: []u8, ys: []u8) void {
    // expect: 162:5: error: cannot prove xs[0] == before (assert)
    // expect: 162:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 162:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    for (0..2) |_| clearFirst(ys);
    assert(xs[0] == before);
}

/// Or that writes a field through a pointer.
fn loopFieldWrites(p: *Pair, q: *Pair, n: usize) void {
    // expect: 172:5: error: cannot prove q.b == before (assert)
    // expect: 172:5: note: known facts: q.*.b (earlier) >= 0, q.*.b (earlier) <= 4294967295
    // expect: 172:5: note: the facts allow q.*.b = 1, q.*.b (earlier) = 0
    const before = q.b;
    for (0..n) |_| p.b = 1;
    assert(q.b == before);
}

/// A loop that only reads keeps it.
fn loopReads(xs: []u8, ys: []const u8) void {
    if (xs.len == 0) return;
    const before = xs[0];
    var total: u32 = 0;
    for (ys) |y| total +%= y;
    assert(xs[0] == before);
}

/// So does one that passes `&x` only for a `*const` pointer.
fn loopConstAddress(xs: []u8, n: usize) void {
    if (xs.len == 0) return;
    const before = xs[0];
    const x: u32 = 3;
    for (0..n) |_| {
        _ = get(&x);
    }
    assert(xs[0] == before);
}

/// A loop that takes `&x` may change `x` at each iteration.
fn outInLoop(n: usize) u32 {
    // expect: 203:14: error: cannot prove x + 1 <= 4294967295 (u32 overflow)
    // expect: 203:14: note: known facts: x >= 0, x <= 4294967295
    // expect: 203:14: note: the facts allow x = 4294967295
    // expect: 203:14: note: to fix: assert a bound at the start of the function, state a loop invariant, or use '+%'
    var x: u32 = 0;
    for (0..n) |_| setFive(&x);
    return x + 1;
}

/// A pointer to a `u32` may point into a `Pair`, so a write through it
/// may change one.
fn intoField(p: *Pair, q: *u32) void {
    // expect: 214:5: error: cannot prove p.a == before (assert)
    // expect: 214:5: note: known facts: p.*.a (earlier) >= 0, p.*.a (earlier) <= 4294967295
    // expect: 214:5: note: the facts allow p.*.a = 1, p.*.a (earlier) = 0
    const before = p.a;
    q.* = 1;
    assert(p.a == before);
}

/// And a write of a whole `Pair` may change the `u32` a pointer points
/// at.
fn wholeStruct(p: *Pair, q: *u32) void {
    // expect: 225:5: error: cannot prove q.* == before (assert)
    // expect: 225:5: note: known facts: q.* (earlier) >= 0, q.* (earlier) <= 4294967295
    // expect: 225:5: note: the facts allow q.* = 1, q.* (earlier) = 0
    const before = q.*;
    p.* = .{ .a = 1, .b = 2 };
    assert(q.* == before);
}

/// Zig lets a `[][]u8` pass for a `[]const []const u8`, so the two may
/// share their memory.
fn nestedConst(xs: []const []const u8, ys: [][]u8, zs: []u8) void {
    // expect: 237:5: error: cannot prove xs[0].len == before (assert)
    // expect: 237:5: note: known facts: xs[0] (earlier).len >= 0, xs[0] (earlier).len <= 18446744073709551615
    // expect: 237:5: note: the facts allow xs[0].len = 1, xs[0] (earlier).len = 0
    if (xs.len == 0 or ys.len == 0) return;
    const before = xs[0].len;
    ys[0] = zs;
    assert(xs[0].len == before);
}

/// And a `[]*u32` for a `[]const *const u32`.
fn nestedPointer(xs: []const *const u32, ys: []*u32, p: *u32) void {
    // expect: 248:5: error: cannot prove xs[0].* == before (assert)
    // expect: 248:5: note: known facts: xs[0] (earlier).* >= 0, xs[0] (earlier).* <= 4294967295
    // expect: 248:5: note: the facts allow xs[0].* = 1, xs[0] (earlier).* = 0
    if (xs.len == 0 or ys.len == 0) return;
    const before = xs[0].*;
    ys[0] = p;
    assert(xs[0].* == before);
}

/// A length outlives a write to another slice.
fn lengthOther(xs: []u8, ys: []const u8) u8 {
    if (ys.len < 2 or xs.len == 0) return 0;
    xs[0] = 1;
    return ys[1];
}

const Box = struct { p: *u32 };

fn keep(b: *Box, p: *u32) void {
    b.p = p;
}

fn poke(b: *Box) void {
    b.p.* = 5;
}

fn pokeOne(b: *Box) u8 {
    b.p.* = 5;
    return 1;
}

fn id(p: *u32) *u32 {
    return p;
}

/// A callee may keep `&x`, and a later write through the pointer it kept
/// may change `x`.
fn escaped(b: *Box) void {
    // expect: 289:5: error: cannot prove x == 0 (assert)
    // expect: 289:5: note: known facts: x >= 0, x <= 4294967295
    // expect: 289:5: note: the facts allow x = 1
    // expect: 290:1: error: 'x' ends while 'b' still points into it
    // expect: 286:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    poke(b);
    assert(x == 0);
}

/// And a write to `x` may change what the pointer kept points at.
fn keptRead(b: *Box) void {
    // expect: 303:5: error: cannot prove b.p.* == before (assert)
    // expect: 303:5: note: known facts: b.*.p.* (earlier) >= 0, b.*.p.* (earlier) <= 4294967295
    // expect: 303:5: note: the facts allow b.*.p.* = 1, b.*.p.* (earlier) = 0
    // expect: 304:1: error: 'x' ends while 'b' still points into it
    // expect: 300:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    const before = b.p.*;
    x = 1;
    assert(b.p.* == before);
}

/// So may a compound assignment to `x`.
fn keptReadCompound(b: *Box) void {
    // expect: 317:5: error: cannot prove b.p.* == before (assert)
    // expect: 317:5: note: known facts: b.*.p.* (earlier) >= 0, b.*.p.* (earlier) <= 4294967295
    // expect: 317:5: note: the facts allow b.*.p.* = 1, b.*.p.* (earlier) = 0
    // expect: 318:1: error: 'x' ends while 'b' still points into it
    // expect: 314:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    const before = b.p.*;
    x +%= 1;
    assert(b.p.* == before);
}

const PairBox = struct { p: *Pair };

fn keepPair(b: *PairBox, p: *Pair) void {
    b.p = p;
}

/// Or an assignment to a field of `x`.
fn keptReadField(b: *PairBox) void {
    // expect: 337:5: error: cannot prove b.p.a == before (assert)
    // expect: 337:5: note: known facts: b.*.p.*.a (earlier) >= 0, b.*.p.*.a (earlier) <= 4294967295
    // expect: 337:5: note: the facts allow b.*.p.*.a = 1, b.*.p.*.a (earlier) = 0
    // expect: 338:1: error: 'x' ends while 'b' still points into it
    // expect: 334:5: note: borrowed here
    var x: Pair = .{ .a = 0, .b = 0 };
    keepPair(b, &x);
    const before = b.p.a;
    x.a = 1;
    assert(b.p.a == before);
}

/// A write through the pointer kept may change `x` without a call.
fn escapedWrite(b: *Box) void {
    // expect: 351:5: error: cannot prove x == 0 (assert)
    // expect: 351:5: note: known facts: x >= 0, x <= 4294967295
    // expect: 351:5: note: the facts allow x = 1
    // expect: 352:1: error: 'x' ends while 'b' still points into it
    // expect: 348:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    b.p.* = 5;
    assert(x == 0);
}

/// So may a call that writes `x` through a new `&x`.
fn keptThenSet(b: *Box) void {
    // expect: 365:5: error: cannot prove b.p.* == before (assert)
    // expect: 365:5: note: known facts: b.*.p.* (earlier) >= 0, b.*.p.* (earlier) <= 4294967295
    // expect: 365:5: note: the facts allow b.*.p.* = 1, b.*.p.* (earlier) = 0
    // expect: 366:1: error: 'x' ends while 'b' still points into it
    // expect: 362:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    const before = b.p.*;
    setFive(&x);
    assert(b.p.* == before);
}

/// A callee that returns `&x` lets it escape too.
fn returned() void {
    // expect: 379:5: error: 'x' changes while 'q' still borrows from it
    // expect: 377:15: note: borrowed here
    // expect: 380:12: note: 'q' is used later here
    // expect: 380:5: error: cannot prove q.* == before (assert)
    // expect: 380:5: note: known facts: q.* (earlier) >= 0, q.* (earlier) <= 4294967295
    // expect: 380:5: note: the facts allow q.* = 1, q.* (earlier) = 0
    var x: u32 = 0;
    const q = id(&x);
    const before = q.*;
    x = 1;
    assert(q.* == before);
}

/// A loop that writes through the pointer kept may change `x`.
fn escapedLoop(b: *Box, n: usize) void {
    // expect: 394:5: error: cannot prove x == 0 (assert)
    // expect: 394:5: note: known facts: x >= 0, x <= 4294967295
    // expect: 394:5: note: the facts allow x = 1
    // expect: 395:1: error: 'x' ends while 'b' still points into it
    // expect: 391:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    for (0..n) |_| poke(b);
    assert(x == 0);
}

/// A loop that assigns `x` may change what the pointer kept points at.
fn keptReadLoop(b: *Box, n: usize) void {
    // expect: 408:5: error: cannot prove b.p.* == before (assert)
    // expect: 408:5: note: known facts: b.*.p (earlier).* (earlier) >= 0, b.*.p (earlier).* (earlier) <= 4294967295
    // expect: 408:5: note: the facts allow b.*.p.* = 1, b.*.p (earlier).* (earlier) = 0
    // expect: 409:1: error: 'x' ends while 'b' still points into it
    // expect: 405:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    const before = b.p.*;
    for (0..n) |_| x = 1;
    assert(b.p.* == before);
}

/// A pointer kept in one pass of a loop may be written in the next.
fn escapedInLoop(b: *Box, n: usize) void {
    // expect: 422:9: error: cannot prove x == 0 (assert)
    // expect: 422:9: note: known facts: x >= 0, x <= 4294967295
    // expect: 422:9: note: the facts allow x = 1
    // expect: 425:1: error: 'x' ends while 'b' still points into it
    // expect: 423:9: note: borrowed here
    var x: u32 = 0;
    for (0..n) |_| {
        x = 0;
        poke(b);
        assert(x == 0);
        keep(b, &x);
    }
}

/// An arm of a join that writes through the pointer kept may change `x`.
fn escapedJoin(b: *Box, c: bool) void {
    // expect: 438:5: error: cannot prove x == 0 (assert)
    // expect: 438:5: note: known facts: x >= 0, x <= 4294967295
    // expect: 438:5: note: the facts allow x = 1
    // expect: 439:1: error: 'x' ends while 'b' still points into it
    // expect: 435:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    _ = if (c) pokeOne(b) else 0;
    assert(x == 0);
}

/// So does the other arm of `orelse`, of `catch`, or of `and`.
fn escapedOrelse(b: *Box, m: ?u8) void {
    // expect: 452:5: error: cannot prove x == 0 (assert)
    // expect: 452:5: note: known facts: x >= 0, x <= 4294967295
    // expect: 452:5: note: the facts allow x = 1
    // expect: 453:1: error: 'x' ends while 'b' still points into it
    // expect: 449:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    _ = m orelse pokeOne(b);
    assert(x == 0);
}

fn escapedCatch(b: *Box, c: bool) void {
    // expect: 465:5: error: cannot prove x == 0 (assert)
    // expect: 465:5: note: known facts: x >= 0, x <= 4294967295
    // expect: 465:5: note: the facts allow x = 1
    // expect: 466:1: error: 'x' ends while 'b' still points into it
    // expect: 462:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    _ = mayFail(c) catch pokeOne(b);
    assert(x == 0);
}

fn escapedAnd(b: *Box, c: bool) void {
    // expect: 478:5: error: cannot prove x == 0 (assert)
    // expect: 478:5: note: known facts: x >= 0, x <= 4294967295
    // expect: 478:5: note: the facts allow x = 1
    // expect: 479:1: error: 'x' ends while 'b' still points into it
    // expect: 475:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    _ = c and pokeOne(b) == 1;
    assert(x == 0);
}

/// A write of another type leaves an escaped local alone.
fn escapedOtherType(b: *Box, xs: []u8) void {
    // expect: 491:1: error: 'x' ends while 'b' still points into it
    // expect: 487:5: note: borrowed here
    if (xs.len == 0) return;
    var x: u32 = 0;
    keep(b, &x);
    x = 0;
    xs[0] = 1;
    assert(x == 0);
}

/// And an assignment to one leaves memory of another type alone.
fn escapedAssignOther(b: *Box, xs: []const u8) void {
    // expect: 503:1: error: 'x' ends while 'b' still points into it
    // expect: 499:5: note: borrowed here
    if (xs.len == 0) return;
    var x: u32 = 0;
    keep(b, &x);
    const before = xs[0];
    x = 1;
    assert(xs[0] == before);
}

const ConstBox = struct { p: *const u32 };

fn keepConst(b: *ConstBox, p: *const u32) void {
    b.p = p;
}

/// A `const` local never changes, whatever pointers to it are kept.
fn constKept(b: *ConstBox, c: *Box) void {
    // expect: 519:1: error: 'x' ends while 'b' still points into it
    // expect: 516:5: note: borrowed here
    const x: u32 = 3;
    keepConst(b, &x);
    poke(c);
    assert(x == 3);
}

/// Nor does a loop that passes `&x` of a `const`.
fn constKeptLoop(b: *ConstBox, n: usize) void {
    // expect: 528:1: error: 'x' ends while 'b' still points into it
    // expect: 526:20: note: borrowed here
    const x: u32 = 3;
    for (0..n) |_| keepConst(b, &x);
    assert(x == 3);
}

/// A call given `&x` for a `*const` pointer changes neither `x` nor what
/// the pointer kept points at.
fn keptThenRead(b: *Box) void {
    // expect: 540:1: error: 'x' ends while 'b' still points into it
    // expect: 536:5: note: borrowed here
    var x: u32 = 0;
    keep(b, &x);
    const before = b.p.*;
    _ = get(&x);
    assert(b.p.* == before);
}

/// An assignment to a local whose address never escaped leaves memory
/// alone.
fn localAssign(p: *u32) void {
    var x: u32 = 0;
    p.* = 5;
    x = 1;
    assert(p.* == 5 and x == 1);
}

const OptBox = struct { p: *?u32 };

fn keepOpt(b: *OptBox, p: *?u32) void {
    b.p = p;
}

fn clearOpt(b: *OptBox) void {
    b.p.* = null;
}

/// What a test showed about an escaped local is lost when it is.
fn escapedNarrowed(b: *OptBox) u32 {
    // expect: 572:20: error: 'x' ends while 'b' still points into it
    // expect: 571:5: note: borrowed here
    // expect: 574:5: error: 'x' ends while 'b' still points into it
    // expect: 571:5: note: borrowed here
    // expect: 574:13: error: cannot prove x != null (null unwrap)
    // expect: 574:13: note: known facts: x.? >= 0, x.? <= 4294967295
    // expect: 574:13: note: to fix: test 'if (x != null)' first, or use 'orelse'
    var x: ?u32 = 5;
    keepOpt(b, &x);
    if (x == null) return 0;
    clearOpt(b);
    return x.?;
}

const Labeled = struct { label: ?u32 };

const LabeledBox = struct { p: *Labeled };

fn keepLabeled(b: *LabeledBox, p: *Labeled) void {
    b.p = p;
}

fn clearLabel(b: *LabeledBox) void {
    const p = b.p;
    p.label = null;
}

/// So is what a test showed about a field of one.
fn escapedFieldNarrowed(b: *LabeledBox) u32 {
    // expect: 601:26: error: 'x' ends while 'b' still points into it
    // expect: 600:5: note: borrowed here
    // expect: 603:5: error: 'x' ends while 'b' still points into it
    // expect: 600:5: note: borrowed here
    // expect: 603:19: error: cannot prove x.label != null (null unwrap)
    // expect: 603:19: note: known facts: x.label.? >= 0, x.label.? <= 4294967295
    // expect: 603:19: note: to fix: test 'if (x.label != null)' first, or use 'orelse'
    var x: Labeled = .{ .label = 5 };
    keepLabeled(b, &x);
    if (x.label == null) return 0;
    clearLabel(b);
    return x.label.?;
}

fn zeroFirst(xs: []u8) u8 {
    if (xs.len > 0) xs[0] = 0;
    return 0;
}

/// An arm of a join that writes forgets memory too.
fn joinWrites(xs: []u8, ys: []u8, c: bool) void {
    // expect: 619:5: error: cannot prove xs[0] == before (assert)
    // expect: 619:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 619:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    _ = if (c) zeroFirst(ys) else 0;
    assert(xs[0] == before);
}

/// So does the other arm of `orelse`, of `catch`, or of `and`.
fn orelseWrites(xs: []u8, ys: []u8, m: ?u8) void {
    // expect: 630:5: error: cannot prove xs[0] == before (assert)
    // expect: 630:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 630:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    _ = m orelse zeroFirst(ys);
    assert(xs[0] == before);
}

fn mayFail(c: bool) error{No}!u8 {
    if (c) return error.No;
    return 0;
}

fn catchWrites(xs: []u8, ys: []u8, c: bool) void {
    // expect: 645:5: error: cannot prove xs[0] == before (assert)
    // expect: 645:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 645:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    _ = mayFail(c) catch zeroFirst(ys);
    assert(xs[0] == before);
}

fn andWrites(xs: []u8, ys: []u8, c: bool) void {
    // expect: 655:5: error: cannot prove xs[0] == before (assert)
    // expect: 655:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 655:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    _ = c and zeroFirst(ys) == 0;
    assert(xs[0] == before);
}

/// `@memcpy` writes what its destination points at.
fn copyForgets(dst: []u8, src: []const u8, xs: []u8) void {
    // expect: 666:5: error: cannot prove xs[0] == before (assert)
    // expect: 666:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 666:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0 or dst.len != src.len) return;
    const before = xs[0];
    @memcpy(dst, src);
    assert(xs[0] == before);
}

fn loopCopies(dst: []u8, src: []const u8, xs: []u8, n: usize) void {
    // expect: 676:5: error: cannot prove xs[0] == before (assert)
    // expect: 676:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 676:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0 or dst.len != src.len) return;
    const before = xs[0];
    for (0..n) |_| @memcpy(dst, src);
    assert(xs[0] == before);
}

/// An element plus one can pass its type's maximum.
fn bump(xs: []u8, i: usize) void {
    // expect: 686:11: error: cannot prove xs[i] + 1 <= 255 (u8 overflow)
    // expect: 686:11: note: known facts: xs[i] >= 0, xs[i] <= 255
    // expect: 686:11: note: the facts allow xs[i] = 255
    // expect: 686:11: note: to fix: assert a bound at the start of the function, or use '+%='
    if (i >= xs.len) return;
    xs[i] += 1;
}

fn bumpBelowMax(xs: []u8, i: usize) void {
    if (i >= xs.len) return;
    if (xs[i] < 255) xs[i] += 1;
}

/// An arm that passes `&x` may change `x`.
fn addressInJoin(c: bool) u32 {
    var x: u32 = 0;
    const y = if (c) get(&x) else 0;
    return x + y;
}

/// `x` may change through a pointer to it that a local keeps, ...
fn addressKept() u32 {
    var x: u32 = 0;
    const p = &x;
    p.* = 1;
    return x;
}

/// ... and a field through a pointer to it.
fn addressOfField(pair: *Pair) void {
    // expect: 716:5: error: cannot prove pair.b == before (assert)
    // expect: 716:5: note: known facts: pair.*.b (earlier) >= 0, pair.*.b (earlier) <= 4294967295
    // expect: 716:5: note: the facts allow pair.*.b = 1, pair.*.b (earlier) = 0
    const before = pair.b;
    setFive(&pair.a);
    assert(pair.b == before);
}

/// Zig rejects a write through a `*const` pointer, once the function is
/// used; zct rejects it at once.
fn throughConst(p: *const u32) void {
    // expect: 723:5: error: unsupported construct: assignment through '*const u32'
    p.* = 1;
}

fn zeroHead(comptime T: type, xs: []T) void {
    if (xs.len > 0) xs[0] = 0;
}

fn firstOr(comptime T: type, xs: []const T) T {
    if (xs.len > 0) return xs[0];
    return 0;
}

fn clearAny(xs: anytype) void {
    if (xs.len > 0) xs[0] = 0;
}

/// A loop judges a call of a generic function by its parameters' types
/// with the call's types: `zeroHead(u8, ys)` may write.
fn loopGenericWrites(xs: []u8, ys: []u8) void {
    // expect: 748:5: error: cannot prove xs[0] == before (assert)
    // expect: 748:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 748:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    for (0..2) |_| zeroHead(u8, ys);
    assert(xs[0] == before);
}

/// `firstOr(u8, ys)` only reads.
fn loopGenericReads(xs: []u8, ys: []u8) void {
    if (xs.len == 0) return;
    const before = xs[0];
    for (0..2) |_| _ = firstOr(u8, ys);
    assert(xs[0] == before);
}

/// An `anytype` parameter may be written through.
fn loopAnytypeWrites(xs: []u8, ys: []u8) void {
    // expect: 767:5: error: cannot prove xs[0] == before (assert)
    // expect: 767:5: note: known facts: xs[0] (earlier) >= 0, xs[0] (earlier) <= 255
    // expect: 767:5: note: the facts allow xs[0] = 1, xs[0] (earlier) = 0
    if (xs.len == 0) return;
    const before = xs[0];
    for (0..2) |_| clearAny(ys);
    assert(xs[0] == before);
}

test "the checked functions run as plain Zig" {
    var a = [_]u8{ 1, 2, 3 };
    var b = [_]u8{ 4, 5, 6 };
    written(&a, 1);
    try std.testing.expectEqual(5, lengthKept(&a));
    captured(&a);
    var p: u32 = 0;
    store(&p);
    var pair: Pair = .{ .a = 0, .b = 7 };
    sibling(&pair);
    try std.testing.expectEqual(6, outParam());
    constParam();
    localNotMemory(&p);
    callWrites(&a, &b);
    callReads(&a, &b);
    loopReads(&a, &b);
    loopConstAddress(&a, 2);
    var q: u32 = 0;
    intoField(&pair, &q);
    wholeStruct(&pair, &q);
    var rows = [_][]u8{&a};
    const read_rows = [_][]const u8{&b};
    nestedConst(&read_rows, &rows, &b);
    var cells = [_]*u32{&p};
    const read_cells = [_]*const u32{&q};
    nestedPointer(&read_cells, &cells, &q);
    try std.testing.expectEqual(5, lengthOther(&a, &b));
    var box: Box = .{ .p = &q };
    escapedLoop(&box, 0);
    keptReadLoop(&box, 0);
    // The pointers kept above are gone with their frames.
    box.p = &q;
    escapedInLoop(&box, 1);
    escapedJoin(&box, false);
    escapedOrelse(&box, 1);
    escapedCatch(&box, false);
    escapedAnd(&box, false);
    escapedOtherType(&box, &a);
    escapedAssignOther(&box, &b);
    box.p = &q;
    var cbox: ConstBox = .{ .p = &q };
    constKept(&cbox, &box);
    constKeptLoop(&cbox, 1);
    keptThenRead(&box);
    box.p = &q;
    localAssign(&q);
    // These fail as zct says they may.
    _ = &escaped;
    _ = &keptRead;
    _ = &keptThenSet;
    _ = &returned;
    _ = &keptReadCompound;
    _ = &keptReadField;
    _ = &escapedWrite;
    _ = &escapedNarrowed;
    _ = &escapedFieldNarrowed;
    joinWrites(&a, &b, true);
    orelseWrites(&a, &b, null);
    catchWrites(&a, &b, true);
    andWrites(&a, &b, true);
    bumpBelowMax(&a, 0);
    loopGenericWrites(&a, &b);
    loopGenericReads(&a, &b);
    loopAnytypeWrites(&a, &b);
}
