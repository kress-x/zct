//! Structs and tagged unions: a field holds a value of its type, a literal
//! gives each field a value or its default, and an assignment to a field
//! changes that field only. Reading a field of a union claims that it is
//! the active one, and a `switch`, a capture or `u == .a` proves it.
//! Provisional name.
//@ check
const Point = struct { x: u8, y: u8, label: ?u8 = null };
const Box = struct { min: Point, max: Point };
const Shape = union(enum) { circle: u8, square: u8, none };
const Holder = struct { shape: Shape, count: u8 };

/// Two fields of a `u8` can add up past 255.
fn sum(p: Point) u8 {
    // expect: 18:16: error: cannot prove p.x + p.y <= 255 (u8 overflow)
    // expect: 18:16: note: known facts: p.x >= 0, p.x <= 255, p.y >= 0, p.y <= 255
    // expect: 18:16: note: the facts allow p.x = 255, p.y = 1
    // expect: 18:16: note: to fix: assert a bound at the start of the function, or use '+%'
    return p.x + p.y;
}

/// `label` takes its default.
fn origin() Point {
    return .{ .x = 0, .y = 0 };
}

/// A literal's fields are known.
fn literal() u8 {
    const p = Point{ .x = 3, .y = 4, .label = 5 };
    return p.x + p.y + 248;
}

/// The same literal, one too many.
fn literalOver() u8 {
    // expect: 38:22: error: cannot prove p.x + p.y + 249 <= 255 (u8 overflow)
    // expect: 38:22: note: known facts: 0 <= 3, 3 <= 255, 0 <= 4, 4 <= 255, 7 <= 255
    // expect: 38:22: note: to fix: assert a bound at the start of the function, or use '+%'
    const p: Point = .{ .x = 3, .y = 4 };
    return p.x + p.y + 249;
}

/// An assignment to a field.
fn moved(p: Point) u8 {
    var q = p;
    q.x = 3;
    return q.x + 252;
}

/// `+=` on a field that may already be 255.
fn grow(p: Point) Point {
    // expect: 55:9: error: cannot prove q.x + 1 <= 255 (u8 overflow)
    // expect: 55:9: note: known facts: p.x >= 0, p.x <= 255
    // expect: 55:9: note: the facts allow p.x = 255
    // expect: 55:9: note: to fix: assert a bound at the start of the function, or use '+%='
    var q = p;
    q.x += 1;
    return q;
}

/// The same with a test first.
fn growChecked(p: Point) Point {
    var q = p;
    if (q.x < 255) q.x += 1;
    return q;
}

/// A field of a field.
fn nested(b: Box) u8 {
    // expect: 73:20: error: cannot prove c.min.x + 252 <= 255 (u8 overflow)
    // expect: 73:20: note: known facts: 0 <= 4, 4 <= 255
    // expect: 73:20: note: to fix: assert a bound at the start of the function, or use '+%'
    var c = b;
    c.min.x = 4;
    return c.min.x + 252;
}

/// The other fields keep their values.
fn others(b: Box) u8 {
    var c = b;
    c.min.x = 4;
    c.max.y = 5;
    return c.min.x + c.max.y + 246;
}

/// A loop that assigns a field.
fn last(p: Point, n: u8) Point {
    var q = p;
    var i: u8 = 0;
    while (i < n) : (i += 1) {
        q.x = i;
    }
    return q;
}

/// An optional field, tested.
fn labelOr(p: Point) u8 {
    if (p.label) |l| return l;
    return 0;
}

/// The same, tested against null.
fn labelOrZero(p: Point) u8 {
    if (p.label == null) return 0;
    return p.label.?;
}

/// An optional field that nothing tested.
fn labelUnchecked(p: Point) u8 {
    // expect: 111:19: error: cannot prove p.label != null (null unwrap)
    // expect: 111:19: note: no known facts share a variable with the claim
    // expect: 111:19: note: to fix: test 'if (p.label != null)' first, or use 'orelse'
    return p.label.?;
}

/// An assigned payload is known.
fn labelSet(p: Point) u8 {
    var q = p;
    q.label = 5;
    return q.label.? + 250;
}

/// A test before an assignment to the field no longer holds.
fn relabel(p: Point, l: ?u8) u8 {
    // expect: 129:19: error: cannot prove q.label != null (null unwrap)
    // expect: 129:19: note: known facts: q.label.? >= 0, q.label.? <= 255
    // expect: 129:19: note: to fix: test 'if (q.label != null)' first, or use 'orelse'
    var q = p;
    if (q.label == null) return 0;
    q.label = l;
    return q.label.?;
}

/// Nor before an assignment to the whole struct.
fn replaced(p: Point, r: Point) u8 {
    // expect: 140:19: error: cannot prove q.label != null (null unwrap)
    // expect: 140:19: note: known facts: q.label.? >= 0, q.label.? <= 255
    // expect: 140:19: note: to fix: test 'if (q.label != null)' first, or use 'orelse'
    var q = p;
    if (q.label == null) return 0;
    q = r;
    return q.label.?;
}

/// Nor before a loop that assigns the field.
fn relabelLoop(p: Point, n: u8) u8 {
    // expect: 154:19: error: cannot prove q.label != null (null unwrap)
    // expect: 154:19: note: known facts: n >= 0, n <= 255, q.label.? >= 0, q.label.? <= 255, i >= 0, i <= 255, n2 >= 0, n <= i
    // expect: 154:19: note: to fix: test 'if (q.label != null)' first, or use 'orelse'
    var q = p;
    if (q.label == null) return 0;
    var i: u8 = 0;
    while (i < n) : (i += 1) {
        q.label = null;
    }
    return q.label.?;
}

/// After a loop that assigns a field, it may hold what the loop gave it.
fn lastOver(p: Point, n: u8) u8 {
    // expect: 169:16: error: cannot prove q.x + 100 <= 255 (u8 overflow)
    // expect: 169:16: note: known facts: q.x >= 0, q.x <= 255
    // expect: 169:16: note: the facts allow q.x = 156
    // expect: 169:16: note: to fix: assert a bound at the start of the function, state a loop invariant, or use '+%'
    var q = p;
    q.x = 0;
    var i: u8 = 0;
    while (i < n) : (i += 1) {
        q.x = 200;
    }
    return q.x + 100;
}

/// Each prong's capture is the payload of its variant.
fn size(s: Shape) u8 {
    // expect: 180:26: error: cannot prove x + 1 <= 255 (u8 overflow)
    // expect: 180:26: note: known facts: x >= 0, x <= 255
    // expect: 180:26: note: the facts allow x = 255
    // expect: 180:26: note: to fix: assert a bound at the start of the function, or use '+%'
    return switch (s) {
        .circle => |r| r,
        .square => |x| x + 1,
        .none => 0,
    };
}

/// The same with a test first.
fn sizeChecked(s: Shape) u8 {
    switch (s) {
        .circle => |r| return r,
        .square => |x| {
            if (x < 255) return x + 1;
            return 255;
        },
        .none => return 0,
    }
}

/// In a prong, the variant it names is active.
fn radius(s: Shape) u8 {
    switch (s) {
        .circle => return s.circle,
        else => return 0,
    }
}

/// Reads the wrong variant in a prong.
fn radiusWrong(s: Shape) u8 {
    // expect: 210:29: error: cannot prove s == .square (inactive union field)
    // expect: 210:29: note: known facts: s.circle >= 0, s.circle <= 255
    switch (s) {
        .circle => return s.square,
        else => return 0,
    }
}

/// Reads a variant that nothing tested.
fn radiusUnchecked(s: Shape) u8 {
    // expect: 219:14: error: cannot prove s == .circle (inactive union field)
    // expect: 219:14: note: no known facts share a variable with the claim
    return s.circle;
}

/// `==` on a variant proves it.
fn radiusIf(s: Shape) u8 {
    if (s == .circle) return s.circle;
    return 0;
}

/// `!=` on a variant proves it after the return.
fn radiusUnless(s: Shape) u8 {
    if (s != .circle) return 0;
    return s.circle;
}

/// The test the wrong way round.
fn radiusInverted(s: Shape) u8 {
    // expect: 239:14: error: cannot prove s == .circle (inactive union field)
    // expect: 239:14: note: known facts: s.square >= 0, s.square <= 255
    if (s == .circle) return 0;
    return s.circle;
}

/// A literal's variant is known, so the other prongs never run.
fn known(r: u8) u8 {
    const s: Shape = .{ .circle = r };
    switch (s) {
        .circle => |x| return x,
        .square => |x| return x + 255,
        .none => return 0,
    }
}

/// The same with `==`.
fn knownIf(r: u8) u8 {
    const s: Shape = .{ .circle = r };
    if (s == .square) return r + 255;
    return r;
}

/// Reads the other variant of a literal.
fn knownWrong(r: u8) u8 {
    // expect: 264:14: error: cannot prove s == .square (inactive union field)
    // expect: 264:14: note: known facts: r >= 0, r <= 255
    const s: Shape = .{ .circle = r };
    return s.square;
}

/// A loop that may change the variant.
fn reshapedLoop(r: u8, n: u8) u8 {
    // expect: 276:14: error: cannot prove s == .circle (inactive union field)
    // expect: 276:14: note: known facts: r >= 0, r <= 255, n >= 0, n <= 255, i >= 0, i <= 255, n2 >= 0, n <= i
    var s: Shape = .{ .circle = r };
    var i: u8 = 0;
    while (i < n) : (i += 1) {
        s = .none;
    }
    return s.circle;
}

/// A variant without a payload.
fn empty() Shape {
    return .none;
}

/// A union in a struct: tests on the field narrow it.
fn held(h: Holder) u8 {
    if (.square == h.shape) return h.shape.square;
    switch (h.shape) {
        .circle => |r| return r,
        else => return h.count,
    }
}

/// An assigned variant is known.
fn reshaped(h: Holder) u8 {
    var g = h;
    g.shape = .{ .square = 3 };
    return g.shape.square + 252;
}

/// An assigned variant without a payload.
fn emptied(h: Holder) u8 {
    // expect: 306:20: error: cannot prove g.shape == .square (inactive union field)
    // expect: 306:20: note: no known facts share a variable with the claim
    var g = h;
    g.shape = .none;
    return g.shape.square;
}

/// A capture on `else` would hold one of several variants.
fn elseCapture(s: Shape) u8 {
    // expect: 314:18: error: unsupported construct: capture on 'else'
    switch (s) {
        .circle => |r| return r,
        else => |other| {
            _ = other;
            return 0;
        },
    }
}

/// An assignment to a variant's payload.
fn setRadius(s: Shape) Shape {
    // expect: 325:7: error: unsupported construct: assignment to a field of 'Shape'
    var t = s;
    t.circle = 3;
    return t;
}
