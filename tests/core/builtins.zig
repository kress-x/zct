//! Built-in types: one accepted and one rejected term per type, and the
//! reductions of their eliminators.

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;
const expectSameFromNet = @import("normalize.zig").expectSameFromNet;

fn print(c: *Core, t: zct.core.Term, out: *std.Io.Writer.Allocating) !void {
    try c.print(std.testing.allocator, &out.writer, t);
}

/// Checks that `source` is accepted with the type printed as `expected`.
fn expectAccepted(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const t = try zct.syntax.parse(&c, source);
    const ty = try zct.check.infer(&c, .empty, t);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try print(&c, try zct.normalize.quote(&c, 0, ty), &out);
    try std.testing.expectEqualStrings(expected, out.written());
    try expectSameFromNet(&c, t, try zct.normalize.normalize(&c, t));
}

fn expectRejected(source: []const u8, expected: zct.check.Error) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try std.testing.expectError(expected, zct.check.infer(&c, .empty, try zct.syntax.parse(&c, source)));
}

/// Checks that `source` normalizes to the term printed as `expected`.
fn expectNormal(source: []const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const t = try zct.syntax.parse(&c, source);
    const normal = try zct.normalize.normalize(&c, t);
    try print(&c, normal, &out);
    try std.testing.expectEqualStrings(expected, out.written());
    try expectSameFromNet(&c, t, normal);
}

test "every built-in's type is a type" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    for (std.enums.values(zct.core.Builtin)) |b| {
        const sort = try zct.check.infer(&c, .empty, try zct.check.builtinType(&c, b));
        try std.testing.expect(sort.* == .sort);
    }
}

test "Int literals compute, and a wrong sum is rejected" {
    try expectAccepted("@as(Eq(Int, add(2, mul(3, 4)), 14), refl(Int, 14))", "Eq(Int, 14, 14)");
    try expectAccepted("@as(Eq(Int, sub(2, 3), -1), refl(Int, -1))", "Eq(Int, -1, -1)");
    try expectRejected("@as(Eq(Int, sub(2, 3), 1), refl(Int, 1))", error.TypeMismatch);
}

test "arithmetic stays unreduced on variables and past `Number`" {
    try expectNormal("|n| add(n, 1)", "|n| add(n, 1)");
    try expectNormal(
        "mul(340282366920938463463374607431768211456, 340282366920938463463374607431768211456)",
        "mul(340282366920938463463374607431768211456, 340282366920938463463374607431768211456)",
    );
}

test "a comparison is a type, distinct from the other comparison" {
    try expectAccepted("@as((n: Int) -> le(0, n) -> le(0, n), |n| |h| h)", "(n: Int) -> le(0, n) -> le(0, n)");
    try expectRejected("@as((n: Int) -> le(0, n) -> lt(0, n), |n| |h| h)", error.TypeMismatch);
}

test "an equality rewrites a type, and refl proves only equal values" {
    try expectAccepted(
        "@as((a: Int) -> (b: Int) -> Eq(Int, a, b) -> le(0, a) -> le(0, b), |a| |b| |e| |h| rewrite(Int, a, b, |x| le(0, x), e, h))",
        "(a: Int) -> (b: Int) -> Eq(Int, a, b) -> le(0, a) -> le(0, b)",
    );
    try expectRejected("@as((a: Int) -> (b: Int) -> Eq(Int, a, b), |a| |b| refl(Int, a))", error.TypeMismatch);
}

test "rewrite reduces on refl and nothing else" {
    try expectNormal("|h| rewrite(Int, 1, 1, |x| Int, refl(Int, 1), h)", "|h| h");
    try expectNormal("|e| |h| rewrite(Int, 1, 2, |x| Int, e, h)", "|e| |h| rewrite(Int, 1, 2, |x| Int, e, h)");
}

test "a dependent pair's second part has the type its first part picks" {
    try expectAccepted(
        "@as((n: Int) -> Pair(Int, |m| Eq(Int, m, n)), |n| pair(Int, |m| Eq(Int, m, n), n, refl(Int, n)))",
        "(n: Int) -> Pair(Int, |m| Eq(Int, m, n))",
    );
    try expectRejected(
        "@as((n: Int) -> Pair(Int, |m| Eq(Int, m, n)), |n| pair(Int, |m| Eq(Int, m, n), 0, refl(Int, n)))",
        error.TypeMismatch,
    );
}

test "fst and snd take a pair apart" {
    try expectNormal("fst(Int, |x| Int, pair(Int, |x| Int, 1, 2))", "1");
    try expectNormal("snd(Int, |x| Int, pair(Int, |x| Int, 1, 2))", "2");
    try expectNormal("|p| fst(Int, |x| Int, p)", "|p| fst(Int, |x| Int, p)");
    // A stuck `fst` whose result is a function stays stuck when applied, even
    // to a pair.
    try expectNormal(
        "|p| fst(Pair(Int, |x| Int) -> Int, |x| Int, p, pair(Int, |x| Int, 1, 2))",
        "|p| fst(Pair(Int, |x| Int) -> Int, |x| Int, p, pair(Int, |x| Int, 1, 2))",
    );
}

test "a subset value needs a proof of its property" {
    try expectAccepted(
        "@as((n: Int) -> le(0, n) -> {x: Int | le(0, x)}, |n| |h| refine(Int, |x| le(0, x), n, h))",
        "(n: Int) -> le(0, n) -> {x: Int | le(0, x)}",
    );
    try expectRejected(
        "@as((n: Int) -> le(0, n) -> {x: Int | le(0, x)}, |n| |h| refine(Int, |x| le(0, x), sub(0, n), h))",
        error.TypeMismatch,
    );
}

test "value and proof take a subset value apart" {
    try expectNormal("value(Int, |x| Int, refine(Int, |x| Int, 1, 2))", "1");
    try expectNormal("proof(Int, |x| Int, refine(Int, |x| Int, 1, 2))", "2");
}

test "slice access reads a version of memory and needs both bounds, in order" {
    try expectAccepted(
        "@as((s: Slice(Int)) -> (m: Int) -> (i: Int) -> le(0, i) -> lt(i, len(Int, s)) -> Int, |s| |m| |i| |lo| |hi| at(Int, s, m, i, lo, hi))",
        "(s: Slice(Int)) -> Int -> (i: Int) -> le(0, i) -> lt(i, len(Int, s)) -> Int",
    );
    try expectRejected(
        "@as((s: Slice(Int)) -> (m: Int) -> (i: Int) -> le(0, i) -> lt(i, len(Int, s)) -> Int, |s| |m| |i| |lo| |hi| at(Int, s, m, i, hi, lo))",
        error.TypeMismatch,
    );
}

test "two reads of an element in one version are equal, whatever proves their bounds" {
    const ty = "(s: Slice(Int)) -> (m: Int) -> (i: Int) -> (a: le(0, i)) -> (b: le(0, i)) -> (u: lt(i, len(Int, s))) -> Eq(Int, at(Int, s, m, i, a, u), at(Int, s, m, i, b, u))";
    try expectAccepted("@as(" ++ ty ++ ", |s| |m| |i| |a| |b| |u| refl(Int, at(Int, s, m, i, a, u)))", ty);
    // Reads of two versions are not.
    try expectRejected(
        "@as((s: Slice(Int)) -> (i: Int) -> (l: le(0, i)) -> (u: lt(i, len(Int, s))) -> Eq(Int, at(Int, s, 0, i, l, u), at(Int, s, 1, i, l, u)), |s| |i| |l| |u| refl(Int, at(Int, s, 0, i, l, u)))",
        error.TypeMismatch,
    );
}

test "a sum is the same value however it is written" {
    const sums = [_][2][]const u8{
        .{ "add(1, sub(i, 1))", "i" },
        .{ "sub(i, i)", "0" },
        .{ "mul(2, add(i, j))", "add(add(j, i), add(i, j))" },
        .{ "sub(mul(i, j), j)", "add(mul(i, j), sub(0, j))" },
    };
    inline for (sums) |pair| {
        const ty = "(i: Int) -> (j: Int) -> Eq(Int, sub(add(i, j), j), i) -> Eq(Int, " ++ pair[0] ++ ", " ++ pair[1] ++ ")";
        try expectAccepted("@as(" ++ ty ++ ", |i| |j| |e| refl(Int, " ++ pair[0] ++ "))", ty);
    }
    const wrong = [_][2][]const u8{ .{ "add(1, i)", "i" }, .{ "mul(i, j)", "mul(j, j)" }, .{ "sub(i, j)", "sub(j, i)" } };
    inline for (wrong) |pair| {
        try expectRejected("@as((i: Int) -> (j: Int) -> Eq(Int, " ++ pair[0] ++ ", " ++ pair[1] ++ "), |i| |j| refl(Int, " ++ pair[0] ++ "))", error.TypeMismatch);
    }
}

test "load reads what a pointer points at, in a version of memory" {
    try expectAccepted("@as((p: Ptr(Int)) -> (m: Int) -> Int, |p| |m| load(Int, p, m))", "Ptr(Int) -> Int -> Int");
    try expectAccepted("@as(Ptr(Int), addr(Int, 3))", "Ptr(Int)");
    try expectRejected("@as((p: Ptr(Int)) -> Int, |p| load(Int, p, p))", error.TypeMismatch);
}

test "a slice of a slice needs its bounds in order, and has their difference as length" {
    const ty = "(s: Slice(Int)) -> (a: Int) -> (b: Int) -> le(0, a) -> le(a, b) -> le(b, len(Int, s)) -> {t: Slice(Int) | Eq(Int, len(Int, t), sub(b, a))}";
    try expectAccepted("@as(" ++ ty ++ ", |s| |a| |b| |p| |q| |r| slice(Int, s, a, b, p, q, r))", ty);
    try expectRejected("@as(" ++ ty ++ ", |s| |a| |b| |p| |q| |r| slice(Int, s, a, b, p, r, q))", error.TypeMismatch);
}

test "array access needs the index below the array's length" {
    try expectAccepted(
        "@as(Array(3, Int) -> (i: Int) -> le(0, i) -> lt(i, 3) -> Int, |a| |i| |l| |u| atArray(3, Int, a, i, l, u))",
        "Array(3, Int) -> (i: Int) -> le(0, i) -> lt(i, 3) -> Int",
    );
    try expectRejected(
        "@as(Array(3, Int) -> (i: Int) -> le(0, i) -> lt(i, 4) -> Int, |a| |i| |l| |u| atArray(3, Int, a, i, l, u))",
        error.TypeMismatch,
    );
}

test "floorDiv needs a positive divisor and bounds its quotient" {
    const ty = "(x: Int) -> (d: Int) -> lt(0, d) -> {k: Int | struct { floor: le(mul(k, d), x), ceil: lt(x, add(mul(k, d), d)) }}";
    try expectAccepted("@as(" ++ ty ++ ", |x| |d| |q| floorDiv(x, d, q))", ty);
    try expectRejected(
        "@as((x: Int) -> (d: Int) -> le(0, d) -> Int, |x| |d| |q| value(Int, |k| Int, floorDiv(x, d, q)))",
        error.TypeMismatch,
    );
}

test "fit gives a value in its range, not the value it was given" {
    const ty = "Int -> {r: Int | union(enum) { within: struct { low: le(0, r), high: le(r, 255) }, empty: lt(255, 0) }}";
    try expectAccepted("@as(" ++ ty ++ ", |v| fit(0, 255, v))", ty);
    try expectRejected("@as((v: Int) -> {r: Int | Eq(Int, r, v)}, |v| fit(0, 255, v))", error.TypeMismatch);
}

test "the opaque integer operations stay unreduced" {
    try expectAccepted("@as(Int, shl(1, 2))", "Int");
    try expectNormal("divTrunc(7, 2)", "divTrunc(7, 2)");
    try expectNormal("divFloor(-7, 2)", "divFloor(-7, 2)");
    try expectNormal("shr(4, 1)", "shr(4, 1)");
    try expectRejected("@as(Eq(Int, shr(4, 1), 2), refl(Int, 2))", error.TypeMismatch);
}

test "an array type takes a length and an element type" {
    try expectAccepted("@as(Type, Array(3, Int))", "Type");
    try expectRejected("@as(Type, Array(Int, Int))", error.TypeMismatch);
}

test "float operations stay unreduced, and each width is its own type" {
    try expectAccepted("@as(Float(64) -> Float(64), |x| fdiv(64, fadd(64, x, x), x))", "Float(64) -> Float(64)");
    try expectAccepted("@as(Float(32) -> Float(32), |x| fmul(32, fsub(32, x, x), x))", "Float(32) -> Float(32)");
    try expectNormal("|x| fadd(64, fdiv(64, x, x), x)", "|x| fadd(64, fdiv(64, x, x), x)");
    try expectRejected("@as(Float(32) -> Float(64), |x| x)", error.TypeMismatch);
    try expectRejected("@as(Float(32) -> Float(32), |x| fadd(64, x, x))", error.TypeMismatch);
}

test "a pointer type takes a type" {
    try expectAccepted("@as(Type, Ptr(Int))", "Type");
    try expectRejected("@as(Type, Ptr(3))", error.TypeMismatch);
}

test "the checker ignores borrow tags but not the type they tag" {
    try expectAccepted("@as(Ptr(Int) -> PtrConst(Int), |p| p)", "Ptr(Int) -> PtrConst(Int)");
    try expectAccepted("@as(SliceConst(Int) -> Int, |s| len(Int, s))", "SliceConst(Int) -> Int");
    try expectRejected("@as(Ptr(Int) -> Slice(Int), |p| p)", error.TypeMismatch);
}

test "normalizing keeps borrow tags for the ownership passes" {
    try expectNormal("PtrConst(Int)", "PtrConst(Int)");
    try expectNormal("SliceConst(Int)", "SliceConst(Int)");
}

test "every built-in definition checks against its type" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var defined: usize = 0;
    for (std.enums.values(zct.core.Builtin)) |b| {
        const definition = try zct.normalize.builtinDefinition(&c, b) orelse continue;
        const ty = try zct.normalize.eval(&c, null, try zct.check.builtinType(&c, b));
        try zct.check.check(&c, .empty, definition, ty);
        defined += 1;
    }
    try std.testing.expectEqual(5, defined);
}

test "a record literal needs the fields of its type, in order" {
    try expectAccepted("@as(struct { a: Int, b: Bool }, .{ .a = 1, .b = .true })", "struct { a: Int, b: union(enum) { false, true } }");
    try expectRejected("@as(struct { a: Int, b: Bool }, .{ .b = .true, .a = 1 })", error.TypeMismatch);
    try expectRejected("@as(struct { a: Int, b: Int }, .{ .b = 1, .a = 2 })", error.TypeMismatch);
    try expectRejected("@as(struct { a: Int, b: Bool }, .{ .a = 1 })", error.TypeMismatch);
    try expectRejected("@as(struct { a: Int }, .{ .a = .true })", error.TypeMismatch);
    try expectRejected("@as(Int, .{})", error.TypeMismatch);
    try expectRejected(".{}", error.CannotInfer);
}

test "a record type lives in the largest sort of its fields" {
    try expectAccepted("@as(Type, struct {})", "Type");
    try expectAccepted("@as(Type1, struct { a: Int, T: Type })", "Type1");
    try expectRejected("@as(Type, struct { a: Int, T: Type })", error.TypeMismatch);
    try expectRejected("@as(Type, union(enum) { a: Int, T: Type })", error.TypeMismatch);
    try expectAccepted("@as(Type1, union(enum) { a: Int, T: Type })", "Type1");
    try expectRejected("struct { a: 3 }", error.NotAType);
}

test "a field has the type its record type gives it" {
    try expectAccepted(
        "@as(struct { a: Int, b: Bool } -> Bool, |r| r.b)",
        "struct { a: Int, b: union(enum) { false, true } } -> union(enum) { false, true }",
    );
    try expectRejected("@as(struct { a: Int } -> Int, |r| r.b)", error.NoSuchField);
    try expectRejected("@as(Int -> Int, |r| r.a)", error.NoSuchField);
}

test "a field of a record literal reduces, and of a variable stays" {
    try expectNormal("@as(struct { a: Int, b: Int }, .{ .a = 1, .b = 2 }).b", "2");
    try expectNormal("|r| r.a", "|r| r.a");
    try expectNormal("|r| r.f(1)", "|r| r.f(1)");
}

test "an injection needs a variant of its sum type and that variant's payload" {
    try expectAccepted("@as(Option(Int), .some(3))", "union(enum) { none, some: Int }");
    try expectAccepted("@as(Option(Int), .none)", "union(enum) { none, some: Int }");
    try expectRejected("@as(Option(Int), .some(.true))", error.TypeMismatch);
    try expectRejected("@as(Option(Int), .other(3))", error.TypeMismatch);
    try expectRejected("@as(Int, .some(3))", error.TypeMismatch);
    try expectRejected(".none", error.CannotInfer);
}

test "Bool has two values" {
    try expectAccepted("@as(Bool, .true)", "union(enum) { false, true }");
    try expectRejected("@as(Bool, .maybe)", error.TypeMismatch);
}

test "a Result holds an error or a value" {
    try expectAccepted("@as(Result(Bool, Int), .err(.false))", "union(enum) { err: union(enum) { false, true }, ok: Int }");
    try expectRejected("@as(Result(Bool, Int), .ok(.false))", error.TypeMismatch);
}

test "Empty has no values, and absurd turns one into anything" {
    try expectAccepted("@as(Empty -> Int, |e| absurd(Int, e))", "union(enum) {} -> Int");
    try expectRejected("@as(Empty, .none)", error.TypeMismatch);
    try expectRejected("@as(Bool -> Int, |b| switch (b, |_| Int) {})", error.TypeMismatch);
}

test "a decision gives each prong a proof of the comparison or of its negation" {
    try expectAccepted(
        "@as(Int -> Int -> Int, |x| |y| switch (decideLt(x, y), |_| Int) { .false => |p| let 0 q = @as(le(y, x), p); 0, .true => |p| let 0 q = @as(lt(x, y), p); 1 })",
        "Int -> Int -> Int",
    );
    try expectAccepted(
        "@as(Int -> Int -> Int, |x| |y| switch (decideLe(x, y), |_| Int) { .false => |p| let 0 q = @as(lt(y, x), p); 0, .true => |p| let 0 q = @as(le(x, y), p); 1 })",
        "Int -> Int -> Int",
    );
    try expectAccepted(
        "@as(Int -> Int, |x| switch (decideEq(x, 3), |_| Int) { .false => |p| let 0 q = @as(Eq(Int, x, 3) -> Empty, p); 0, .true => |p| let 0 q = @as(Eq(Int, x, 3), p); 1 })",
        "Int -> Int",
    );
    try expectRejected("@as(Int -> Int -> Int, |x| |y| switch (decideLe(x, y), |_| Int) { .false => |p| let 0 q = @as(le(x, y), p); 0, .true => |p| 1 })", error.TypeMismatch);
}

test "a decision stays stuck, even on literals" {
    try expectNormal("decideLt(1, 2)", "decideLt(1, 2)");
    try expectNormal(
        "|x| switch (decideEq(x, 3), |_| Int) { .false => |_| 0, .true => |_| 1 }",
        "|x| switch (decideEq(x, 3), |_| Int) { .false => 0, .true => 1 }",
    );
}

test "a switch needs one prong per variant, in order, each given its payload" {
    try expectAccepted(
        "@as(Option(Int) -> Int, |o| switch (o, |_| Int) { .none => 0, .some => |n| n })",
        "union(enum) { none, some: Int } -> Int",
    );
    try expectRejected("@as(Option(Int) -> Int, |o| switch (o, |_| Int) { .some => |n| n, .none => 0 })", error.TypeMismatch);
    try expectRejected("@as(Option(Int) -> Int, |o| switch (o, |_| Int) { .none => 0 })", error.TypeMismatch);
    try expectRejected("@as(Bool -> Int, |b| switch (b, |_| Int) { .true => 0, .false => 1 })", error.TypeMismatch);
    try expectRejected("@as(Bool -> Int, |b| switch (b, |_| Int) { .no => 0, .yes => 1 })", error.TypeMismatch);
    try expectRejected("@as(Option(Bool) -> Int, |o| switch (o, |_| Int) { .none => 0, .some => |b| b })", error.TypeMismatch);
    try expectRejected("@as(Int -> Int, |n| switch (n, |_| Int) {})", error.TypeMismatch);
    try expectRejected("@as(Bool -> Int, |b| switch (b, |_| 3) { .false => 0, .true => 1 })", error.NotAType);
}

test "a prong sees a payload of type struct {} as .{}" {
    try expectAccepted(
        "@as(Bool -> Eq(struct {}, .{}, .{}), |b| switch (b, |_| Eq(struct {}, .{}, .{})) { .false => |p| refl(struct {}, p), .true => |p| refl(struct {}, p) })",
        "union(enum) { false, true } -> Eq(struct {}, .{}, .{})",
    );
}

test "a prong sees any other payload as unknown" {
    try expectAccepted(
        \\let U = union(enum) { a: struct { x: Int } };
        \\let get = @as(U -> Int, |u| switch (u, |_| Int) { .a => |p| p.x });
        \\@as((u: U) -> Eq(Int, get(u), get(u)), |u| switch (u, |y| Eq(Int, get(y), get(y))) { .a => |p| refl(Int, p.x) })
    ,
        "(u: union(enum) { a: struct { x: Int } }) -> Eq(Int, switch (u, |_| Int) { .a => |p| p.x }, switch (u, |_| Int) { .a => |p| p.x })",
    );
}

test "a switch reduces on an injection and stays stuck on a variable" {
    try expectNormal("switch (@as(Option(Int), .some(5)), |_| Int) { .none => 0, .some => |n| add(n, 1) }", "6");
    try expectNormal("switch (@as(Bool, .false), |_| Int) { .false => 0, .true => 1 }", "0");
    try expectNormal(
        "|o| switch (o, |_| Int) { .none => 0, .some => |n| add(n, 1) }",
        "|o| switch (o, |_| Int) { .none => 0, .some => |n| add(n, 1) }",
    );
    try expectNormal(
        "|b| switch (b, |_| Int -> Int) { .false => |_| |n| n, .true => |_| |n| add(n, 1) }(3)",
        "|b| switch (b, |_| Int -> Int) { .false => |_| |n| n, .true => |_| |n| add(n, 1) }(3)",
    );
}

const not_not =
    \\let not = @as(Bool -> Bool, |b| switch (b, |_| Bool) { .false => .true, .true => .false });
    \\@as((b: Bool) -> Eq(Bool, not(not(b)), b), |b| PROOF)
;

test "a switch with a dependent motive proves a fact about each variant" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const by_cases = try std.mem.replaceOwned(u8, a, not_not, "PROOF", "switch (b, |x| Eq(Bool, not(not(x)), x)) { .false => refl(Bool, .false), .true => refl(Bool, .true) }");
    try expectAccepted(by_cases, "(b: union(enum) { false, true }) -> Eq(union(enum) { false, true }, " ++
        "switch (switch (b, |_| union(enum) { false, true }) { .false => .true, .true => .false }, |_| union(enum) { false, true }) { .false => .true, .true => .false }, b)");
    // Without the cases, not(not(b)) is stuck and differs from b.
    try expectRejected(try std.mem.replaceOwned(u8, a, not_not, "PROOF", "refl(Bool, b)"), error.TypeMismatch);
}

/// Checks whether the values of `a` and `b` are convertible. The terms are
/// not type checked, so they can differ where well-typed terms cannot.
fn expectConvertible(a: []const u8, b: []const u8, expected: bool) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const x = try zct.normalize.eval(&c, null, try zct.syntax.parse(&c, a));
    const y = try zct.normalize.eval(&c, null, try zct.syntax.parse(&c, b));
    try std.testing.expectEqual(expected, try zct.check.convertible(&c, 0, x, y));
}

test "records, sums and their values are convertible when their parts are" {
    try expectConvertible("struct { a: Int }", "struct { a: Int }", true);
    try expectConvertible("struct { a: Int }", "struct { b: Int }", false);
    try expectConvertible("struct { a: Int }", "struct { a: Bool }", false);
    try expectConvertible("struct { a: Int }", "struct { a: Int, b: Int }", false);
    try expectConvertible("struct { a: Int }", "union(enum) { a: Int }", false);
    try expectConvertible("union(enum) { a: Int }", "struct { a: Int }", false);
    try expectConvertible("union(enum) { a: Int }", "union(enum) { a: Int }", true);
    try expectConvertible("union(enum) { a: Int }", "union(enum) { a: Bool }", false);
    try expectConvertible(".{ .a = 1 }", ".{ .a = 1 }", true);
    try expectConvertible(".{ .a = 1 }", ".{ .a = 2 }", false);
    try expectConvertible(".{ .a = 1 }", "struct { a: 1 }", false);
    try expectConvertible(".a(1)", ".a(1)", true);
    try expectConvertible(".a(1)", ".b(1)", false);
    try expectConvertible(".a(1)", ".a(2)", false);
    try expectConvertible(".a(1)", "1", false);
}

test "stuck fields and switches are convertible when their parts are" {
    try expectConvertible("|r| r.a", "|r| r.a", true);
    try expectConvertible("|r| r.a", "|r| r.b", false);
    try expectConvertible("|r| |s| r.a", "|r| |s| s.a", false);
    try expectConvertible("|r| r.a", "|r| r", false);
    const m = "|b| |c| switch (b, |_| Int) { .false => 0, .true => 1 }";
    try expectConvertible(m, m, true);
    try expectConvertible(m, "|b| |c| switch (b, |_| Bool) { .false => 0, .true => 1 }", true);
    try expectConvertible(m, "|b| |c| switch (c, |_| Int) { .false => 0, .true => 1 }", false);
    try expectConvertible(m, "|b| |c| switch (b, |_| Int) { .false => 0, .true => 2 }", false);
    try expectConvertible(m, "|b| |c| switch (b, |_| Int) { .false => 0 }", false);
    try expectConvertible(m, "|b| |c| b", false);
}

test "a built-in that lacks arguments reduces once it has them" {
    try expectNormal("let f = pair(Int, Int); fst(Int, Int, f(1, 2))", "1");
    try expectNormal("let f = pair(Int, Int); f(1)", "pair(Int, Int, 1)");
    try expectNormal("let f = add(2); add(f(3), f(4))", "11");
    try expectNormal("|x| let f = add(2); f(x)", "|x| add(2, x)");
}

test "records with the same fields in another order stay apart" {
    try expectNormal(
        "|x| .{ .p = .{ .a = 1, .b = 2 }.a, .q = .{ .b = 3, .a = x }.b, .r = .{ .b = 3, .a = x } }",
        "|x| .{ .p = 1, .q = 3, .r = .{ .b = 3, .a = x } }",
    );
    try expectNormal("|x| switch (.b(x), |_| Int) { .b => |y| y, .a => 0 }", "|x| x");
    try expectNormal("|x| switch (x, |_| Int) { .b => |y| switch (.a(y), |_| Int) { .a => |z| z, .b => 0 }, .a => 1 }", "|x| switch (x, |_| Int) { .b => |y| y, .a => 1 }");
}

test "a stuck value taken apart twice keeps both" {
    try expectNormal("|p| fst(Int, Int, snd(Int, Int, p)).a.b", "|p| fst(Int, Int, snd(Int, Int, p)).a.b");
}
