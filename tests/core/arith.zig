//! The arithmetic procedure (design D7 and the arithmetic spec): it proves
//! goals in linear integer arithmetic from the facts in scope, treats
//! non-linear terms as atoms, uses only facts related to the goal, and gives
//! up, as an error, past its limits. When a goal stays unproven, it gives
//! values that break it, if it finds any that evaluate correctly.

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;
const Number = zct.core.Number;
const Value = zct.normalize.Value;
const Limits = zct.arith.Limits;

/// Asks the procedure whether the parameter types of the function type
/// `source`, the facts in scope, prove its result type. Parameters such as
/// `(x: Int)` only bring variables into scope. The result type must not be
/// a function type, which would read as more parameters.
fn prove(source: []const u8, limits: Limits) zct.arith.Error!std.meta.Tag(zct.arith.Verdict) {
    return proveWith(std.testing.allocator, source, limits);
}

/// `prove`, with `gpa` for the procedure's own data.
fn proveWith(gpa: std.mem.Allocator, source: []const u8, limits: Limits) zct.arith.Error!std.meta.Tag(zct.arith.Verdict) {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    return std.meta.activeTag(try proveIn(&c, gpa, source, limits));
}

/// `prove`, with the verdict and its values allocated in `c`.
fn proveIn(c: *Core, gpa: std.mem.Allocator, source: []const u8, limits: Limits) zct.arith.Error!zct.arith.Verdict {
    const term = zct.syntax.parse(c, source) catch unreachable;
    _ = zct.check.infer(c, .empty, term) catch unreachable;
    var ty = try zct.normalize.eval(c, null, term);
    var facts: std.ArrayList(*const Value) = .empty;
    var depth: u32 = 0;
    while (ty.* == .pi) : (depth += 1) {
        try facts.append(c.arena, ty.pi.domain);
        ty = try zct.normalize.instantiate(c, zct.normalize.codomainOf(c, ty), try zct.normalize.variable(c, depth));
    }
    return zct.arith.prove(c, gpa, depth, facts.items, ty, limits);
}

/// The values that the counterexample for `source` gives its first `n`
/// parameters, by position, null for one it leaves out; null when the
/// procedure finds no counterexample. `source` must stay unproven, and no
/// atom may be given twice.
fn counterexample(comptime n: usize, source: []const u8) !?[n]?Number {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const assignments = switch (try proveIn(&c, std.testing.allocator, source, .{})) {
        .proven => return error.TestUnexpectedResult,
        .unproven => |why| why.values orelse return null,
    };
    var out: [n]?Number = @splat(null);
    for (assignments) |a| {
        const atom = a.atom;
        if (atom.* == .neutral and atom.neutral.head == .level and atom.neutral.spine == null and atom.neutral.head.level < n) {
            // Each atom has one value.
            if (out[atom.neutral.head.level] != null) return error.TestUnexpectedResult;
            out[atom.neutral.head.level] = a.value;
        }
    }
    return out;
}

fn expectProven(source: []const u8) !void {
    try std.testing.expectEqual(.proven, try prove(source, .{}));
}

fn expectUnproven(source: []const u8) !void {
    try std.testing.expectEqual(.unproven, try prove(source, .{}));
}

test "a chain of linear facts proves a goal, and a broken chain does not" {
    try expectProven("(i: Int) -> (j: Int) -> (xs: Slice(Int)) -> lt(i, j) -> le(j, len(Int, xs)) -> lt(i, len(Int, xs))");
    try expectUnproven("(i: Int) -> (j: Int) -> (xs: Slice(Int)) -> lt(i, j) -> lt(i, len(Int, xs))");
    try expectUnproven("(i: Int) -> (j: Int) -> (xs: Slice(Int)) -> lt(i, j) -> le(len(Int, xs), j) -> lt(i, len(Int, xs))");
}

test "a goal that holds for every value needs no fact" {
    try expectProven("(x: Int) -> le(add(x, 1), add(x, 2))");
    try expectUnproven("(x: Int) -> le(add(x, 2), add(x, 1))");
}

test "a < b is read as a + 1 <= b" {
    try expectProven("(x: Int) -> (y: Int) -> lt(x, y) -> le(add(x, 1), y)");
    try expectProven("(x: Int) -> (y: Int) -> le(add(x, 1), y) -> lt(x, y)");
    try expectUnproven("(x: Int) -> (y: Int) -> le(x, y) -> lt(x, y)");
}

test "facts whose only solutions are fractions prove a goal on the same atoms" {
    // 2x = 1 has no integer solution.
    try expectProven("(x: Int) -> le(1, mul(2, x)) -> le(mul(2, x), 1) -> le(5, x)");
    try expectUnproven("(x: Int) -> le(0, mul(2, x)) -> le(mul(2, x), 1) -> le(5, x)");
}

test "a product of two non-literals is one atom, and a product with a literal is linear" {
    try expectProven("(a: Int) -> (b: Int) -> le(mul(a, b), 100) -> le(add(mul(a, b), 1), 101)");
    try expectUnproven("(a: Int) -> (b: Int) -> le(mul(a, b), 100) -> le(add(mul(a, b), 1), 100)");
    try expectUnproven("(a: Int) -> (b: Int) -> le(a, 10) -> le(b, 10) -> le(mul(a, b), 100)");
    try expectProven("(a: Int) -> le(a, 10) -> le(mul(3, a), 30)");
    try expectProven("(a: Int) -> le(a, 10) -> le(mul(a, 3), 30)");
    try expectUnproven("(a: Int) -> le(a, 10) -> le(mul(3, a), 29)");
    try expectProven("(a: Int) -> (b: Int) -> le(a, b) -> le(sub(a, b), 0)");
}

test "a product is the same however it is written" {
    const xy = "(x: Int) -> (y: Int) -> (z: Int) -> ";
    try expectProven(xy ++ "le(mul(y, x), mul(x, y))");
    try expectUnproven(xy ++ "le(mul(y, x), mul(x, z))");
    try expectProven(xy ++ "Eq(Int, mul(add(x, 1), y), add(mul(x, y), y))");
    try expectUnproven(xy ++ "Eq(Int, mul(add(x, 1), y), add(mul(x, y), x))");
    try expectProven(xy ++ "Eq(Int, mul(sub(x, y), add(x, y)), sub(mul(x, x), mul(y, y)))");
    try expectUnproven(xy ++ "Eq(Int, mul(sub(x, y), add(x, y)), add(mul(x, x), mul(y, y)))");
    try expectProven("(a: Int) -> (b: Int) -> (f: (n: Int) -> Int) -> le(f(mul(a, add(b, 1))), f(add(a, mul(b, a))))");
}

test "a product that would give more than 16 parts is one atom" {
    const vars = "(a: Int) -> (b: Int) -> (c: Int) -> (d: Int) -> (e: Int) -> (x: Int) -> (y: Int) -> (z: Int) -> (w: Int) -> ";
    const five = "add(a, add(b, add(c, add(d, e))))";
    const four = "add(x, add(y, add(z, w)))";
    const product = "mul(" ++ five ++ ", " ++ four ++ ")";
    try expectProven(vars ++ "le(" ++ product ++ ", 100) -> le(add(" ++ product ++ ", 1), 101)");
    try expectUnproven(vars ++ "le(" ++ product ++ ", 100) -> le(add(" ++ product ++ ", 1), 100)");
}

test "an equality on Int holds in both directions, as a fact and as a goal" {
    try expectProven("(x: Int) -> (y: Int) -> Eq(Int, x, y) -> le(y, x)");
    try expectProven("(x: Int) -> le(x, 3) -> le(3, x) -> Eq(Int, x, 3)");
    try expectUnproven("(x: Int) -> le(x, 3) -> Eq(Int, x, 3)");
}

test "a fact that is a disjunction is split into cases" {
    try expectProven("(x: Int) -> union(enum) { zero: Eq(Int, x, 0), big: le(2, x) } -> (Eq(Int, x, 0) -> Empty) -> le(2, x)");
    try expectUnproven("(x: Int) -> union(enum) { zero: Eq(Int, x, 0), big: le(2, x) } -> le(2, x)");
}

test "a goal that is a disjunction is proven when the cases cover every value" {
    try expectProven("(x: Int) -> union(enum) { low: le(x, 0), high: le(1, x) }");
    try expectUnproven("(x: Int) -> union(enum) { low: le(x, 0), high: le(2, x) }");
}

test "a record of comparisons is a conjunction, as a fact and as a goal" {
    try expectProven("(x: Int) -> struct { lo: le(0, x), hi: le(x, 5) } -> le(x, 5)");
    try expectProven("(x: Int) -> le(0, x) -> le(x, 5) -> struct { lo: le(0, x), hi: le(x, 9) }");
    try expectUnproven("(x: Int) -> le(0, x) -> le(x, 5) -> struct { lo: le(0, x), hi: le(x, 4) }");
}

test "a function into Empty is a negation, and a function into anything else tells nothing" {
    try expectProven("(x: Int) -> (le(x, 0) -> Empty) -> le(1, x)");
    try expectUnproven("(x: Int) -> (le(x, 0) -> Int) -> le(1, x)");
    try expectUnproven("(x: Int) -> (le(x, 0) -> Bool) -> le(1, x)");
}

test "equal arguments give equal results" {
    try expectProven("(f: Int -> Int) -> (i: Int) -> (j: Int) -> Eq(Int, i, j) -> le(f(i), f(j))");
    try expectProven("(f: Int -> Int -> Int) -> (i: Int) -> (j: Int) -> (k: Int) -> le(i, 0) -> le(0, i) -> Eq(Int, j, k) -> Eq(Int, f(i, k), f(0, j))");
    try expectUnproven("(f: Int -> Int) -> (i: Int) -> (j: Int) -> le(i, j) -> le(f(i), f(j))");
    try expectUnproven("(f: Int -> Int) -> (g: Int -> Int) -> (i: Int) -> (j: Int) -> Eq(Int, i, j) -> le(f(i), g(j))");
    // Facts that share no atom contradict each other through one.
    try expectProven("(f: Int -> Int) -> (i: Int) -> (j: Int) -> lt(f(i), f(j)) -> Eq(Int, i, j) -> Empty");
    // The third value is one of the other two.
    try expectProven("(f: Int -> Int) -> (i: Int) -> le(0, i) -> le(i, 1) -> le(f(0), 5) -> le(f(1), 5) -> le(f(i), 5)");
    try expectUnproven("(f: Int -> Int) -> (i: Int) -> le(0, i) -> le(i, 2) -> le(f(0), 5) -> le(f(1), 5) -> le(f(i), 5)");
}

test "a goal gets the same verdict after goals with other facts as it gets alone" {
    const gpa = std.testing.allocator;
    // The last three are the goals. Every list has the first two facts,
    // since a value is a number only once a fact compares it.
    const source = "(f: Int -> Int) -> (i: Int) -> (j: Int) -> le(i, 9) -> le(j, 9) -> le(i, j) -> le(j, i) -> le(f(i), 5) -> le(7, f(j)) -> le(j, 3) -> " ++
        "le(f(j), 6) -> le(i, 4) -> Empty -> Int";
    const first = 5;
    const last = 10;
    const Problem = struct {
        c: Core,
        types: [13]*const Value,

        fn init(arena: std.mem.Allocator) !@This() {
            var p: @This() = .{ .c = .init(arena), .types = undefined };
            const c = &p.c;
            const term = try zct.syntax.parse(c, source);
            _ = try zct.check.infer(c, .empty, term);
            var ty = try zct.normalize.eval(c, null, term);
            for (&p.types, 0..) |*t, depth| {
                t.* = ty.pi.domain;
                ty = try zct.normalize.instantiate(c, zct.normalize.codomainOf(c, ty), try zct.normalize.variable(c, @intCast(depth)));
            }
            return p;
        }

        /// The verdict on each goal with the facts that `set` picks, in
        /// digits.
        fn verdicts(p: *@This(), set: u32) !u32 {
            var facts: std.ArrayList(*const Value) = .empty;
            for (0..last) |i| {
                if (i < first or set >> @intCast(i - first) & 1 == 1) try facts.append(p.c.arena, p.types[i]);
            }
            var out: u32 = 0;
            for (p.types[last..]) |goal| {
                const verdict = try zct.arith.prove(&p.c, p.c.arena, p.types.len, facts.items, goal, .{});
                out = out * 100 + switch (verdict) {
                    .proven => 0,
                    .unproven => |why| 10 + @as(u32, @intCast(why.facts.len)),
                };
            }
            return out;
        }
    };
    var shared_arena: std.heap.ArenaAllocator = .init(gpa);
    defer shared_arena.deinit();
    var shared: Problem = try .init(shared_arena.allocator());
    var seen: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer seen.deinit(gpa);
    // Counting changes the first fact each time, so the lists share few, and
    // counting with the bits reversed changes the last one.
    for (0..2 << (last - first)) |n| {
        const set: u32 = if (n < 1 << (last - first)) @intCast(n) else @bitReverse(@as(u5, @truncate(n)));
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var alone: Problem = try .init(arena.allocator());
        const expected = try alone.verdicts(set);
        try std.testing.expectEqual(expected, try shared.verdicts(set));
        try seen.put(gpa, expected, {});
    }
    try std.testing.expect(seen.count() > 5);
}

test "two elements in the same memory are equal when their indexes are, and not in two memories" {
    const two = "(s: Slice(Int)) -> (m: Int) -> (n: Int) -> (i: Int) -> (j: Int) -> (a: le(0, i)) -> (b: lt(i, len(Int, s))) -> (c: le(0, j)) -> (d: lt(j, len(Int, s))) -> le(i, j) -> le(j, i) -> ";
    try expectProven(two ++ "Eq(Int, at(Int, s, m, i, a, b), at(Int, s, m, j, c, d))");
    try expectUnproven(two ++ "Eq(Int, at(Int, s, m, i, a, b), at(Int, s, n, j, c, d))");
    try expectUnproven(two ++ "Eq(Int, m, n) -> Eq(Int, at(Int, s, m, i, a, b), at(Int, s, n, j, c, d))");
}

test "two functions in memory give two results" {
    const two = "(p: Ptr(Int -> Int)) -> (q: Ptr(Int -> Int)) -> (m: Int) -> (i: Int) -> (j: Int) -> Eq(Int, i, j) -> ";
    try expectProven(two ++ "Eq(Int, load(Int -> Int, p, m)(i), load(Int -> Int, p, m)(j))");
    try expectUnproven(two ++ "Eq(Int, load(Int -> Int, p, m)(i), load(Int -> Int, q, m)(j))");
    try expectUnproven(two ++ "Eq(Int, load(Int -> Int, p, m)(i), load(Int -> Int, q, m)(i))");
}

test "facts that contradict each other are found among facts that say nothing" {
    try expectProven("(i: Int) -> (p: Bool) -> (q: Bool) -> Eq(Bool, p, q) -> lt(i, 0) -> Eq(Bool, q, p) -> lt(0, i) -> Empty");
    try expectProven("(p: Bool) -> (i: Int) -> struct { nothing: Eq(Bool, p, p), low: lt(i, 0), high: lt(0, i) } -> Empty");
    try expectProven("(p: Bool) -> (i: Int) -> Eq(Bool, p, p) -> union(enum) { a: lt(i, i), b: Empty } -> Empty");
    try expectProven("(p: Bool) -> Eq(Bool, p, p) -> Empty -> Empty");
    try expectUnproven("(i: Int) -> (p: Bool) -> union(enum) { a: Eq(Bool, p, p), b: lt(i, i) } -> Empty");
}

test "coefficients are exact at the limits of 64 bits and just past them" {
    // Each fact and goal is `x >= 1` times the coefficient.
    for ([_][]const u8{ "9223372036854775807", "9223372036854775808", "9223372036854775809", "18446744073709551615", "18446744073709551616", "18446744073709551617" }) |n| {
        var buffer: [512]u8 = undefined;
        inline for (.{ "", "-" }) |sign| {
            try expectProven(try std.fmt.bufPrint(&buffer, "(x: Int) -> (y: Int) -> le(1, x) -> le(mul({s}{s}, x), y) -> le(y, mul({s}{s}, x)) -> Eq(Int, y, mul({s}{s}, x))", .{ sign, n, sign, n, sign, n }));
            try expectUnproven(try std.fmt.bufPrint(&buffer, "(x: Int) -> (y: Int) -> le(1, x) -> le(mul({s}{s}, x), y) -> le(add(mul({s}{s}, x), 1), y)", .{ sign, n, sign, n }));
        }
        // Two eliminations multiply the coefficients.
        try expectProven(try std.fmt.bufPrint(&buffer, "(x: Int) -> (y: Int) -> (z: Int) -> le(mul({s}, x), y) -> le(mul({s}, y), z) -> le(mul({s}, mul({s}, x)), z)", .{ n, n, n, n }));
    }
}

test "a common factor of up to 64 bits, and of more, leaves no integer solution" {
    // k * x + k * y = c, where k does not divide c.
    for ([_][2][]const u8{
        .{ "9223372036854775808", "9223372036854775809" },
        .{ "18446744073709551615", "18446744073709551616" },
        .{ "18446744073709551616", "18446744073709551617" },
        .{ "36893488147419103232", "18446744073709551616" },
    }) |k| {
        var buffer: [512]u8 = undefined;
        try expectProven(try std.fmt.bufPrint(&buffer, "(x: Int) -> (y: Int) -> Eq(Int, add(mul({s}, x), mul({s}, y)), {s}) -> Empty", .{ k[0], k[0], k[1] }));
        try expectUnproven(try std.fmt.bufPrint(&buffer, "(x: Int) -> (y: Int) -> Eq(Int, add(mul({s}, x), mul({s}, y)), {s}) -> Empty", .{ k[0], k[0], k[0] }));
    }
    // One coefficient of more than 64 bits, and one of fewer.
    try expectProven("(x: Int) -> (y: Int) -> Eq(Int, add(mul(18446744073709551616, x), mul(6, y)), 7) -> Empty");
    try expectUnproven("(x: Int) -> (y: Int) -> Eq(Int, add(mul(18446744073709551616, x), mul(7, y)), 1) -> Empty");
}

test "an equality at a type other than Int tells nothing" {
    try expectUnproven("(p: Bool) -> (q: Bool) -> Eq(Bool, p, q) -> Eq(Bool, q, p)");
}

test "a sum with a variant that proves nothing tells nothing" {
    try expectUnproven("(x: Int) -> Option(le(x, 0)) -> le(x, 0)");
    try expectUnproven("(x: Int) -> union(enum) { small: le(x, 0), other: Int } -> le(x, 0)");
}

test "only facts that share an atom with the goal, directly or through other facts, take part" {
    // Contradictory facts prove any goal they are related to, and no other.
    try expectProven("(i: Int) -> (y: Int) -> (z: Int) -> lt(y, z) -> lt(z, y) -> le(i, y) -> le(i, 0)");
    try expectUnproven("(i: Int) -> (y: Int) -> (z: Int) -> lt(y, z) -> lt(z, y) -> le(i, 0)");
}

test "an unproven goal on a product lists the facts about its factors, which the decision does not use" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const verdict = try proveIn(&c, std.testing.allocator, "(a: Int) -> (b: Int) -> (z: Int) -> le(0, a) -> le(0, b) -> le(0, z) -> le(mul(a, b), 10)", .{});
    // The facts on a and b, not the one on z.
    try std.testing.expectEqual(2, verdict.unproven.facts.len);
}

test "unrelated facts do not make the procedure give up" {
    const source =
        \\(i: Int) -> (j: Int) -> (y: Int) -> (z: Int) ->
        \\le(y, z) -> le(z, y) -> lt(y, add(z, 5)) -> le(0, y) ->
        \\union(enum) { low: le(y, 0), high: le(1, y) } ->
        \\le(i, j) -> le(i, j)
    ;
    try std.testing.expectEqual(.proven, try prove(source, .{ .constraints = 2, .cases = 1 }));
}

test "a goal with no atoms is proven by facts that contradict each other, through other facts too" {
    // `Empty` is the goal on a path that must be impossible.
    try expectProven("(x: Int) -> le(x, 0) -> le(1, x) -> Empty");
    try expectProven("(x: Int) -> (y: Int) -> le(x, y) -> le(y, 0) -> le(1, x) -> Empty");
    try expectUnproven("(x: Int) -> (y: Int) -> le(x, y) -> le(y, 0) -> Empty");
    try expectUnproven("Empty");
}

test "a goal with no atoms tries each group of connected facts alone" {
    // The group of y and z has three constraints, past the limit, and the
    // group of x refutes itself.
    const source =
        \\(x: Int) -> (y: Int) -> (z: Int) ->
        \\le(y, z) -> le(z, y) -> lt(y, add(z, 5)) -> le(x, 0) -> le(1, x) -> Empty
    ;
    try std.testing.expectEqual(.proven, try prove(source, .{ .constraints = 2 }));
    try std.testing.expectError(error.GaveUp, prove("(y: Int) -> (z: Int) -> le(y, z) -> le(z, y) -> lt(y, add(z, 5)) -> Empty", .{ .constraints = 2 }));
}

test "too many related facts make the procedure give up" {
    const source = "(a: Int) -> (b: Int) -> (c: Int) -> (d: Int) -> le(a, b) -> le(b, c) -> le(c, d) -> le(a, d)";
    try std.testing.expectEqual(.proven, try prove(source, .{ .constraints = 4 }));
    try std.testing.expectError(error.GaveUp, prove(source, .{ .constraints = 3 }));
}

test "the procedure gives up when elimination would outgrow the constraint limit" {
    // Five constraints, with the negated goal 2x + 2y + z <= -2, found by
    // a search. The first elimination step keeps six, none of them the same
    // as another or without atoms.
    const source =
        \\(x: Int) -> (y: Int) -> (z: Int) ->
        \\le(x, add(add(y, z), 3)) -> le(add(mul(2, y), 2), add(x, mul(2, z))) ->
        \\le(add(mul(2, z), 1), add(mul(2, x), y)) -> le(y, add(mul(2, x), z)) ->
        \\lt(0, add(add(add(mul(2, x), mul(2, y)), z), 2))
    ;
    try std.testing.expectEqual(.proven, try prove(source, .{ .constraints = 6 }));
    try std.testing.expectError(error.GaveUp, prove(source, .{ .constraints = 5 }));
}

test "rows that elimination merges or drops do not count toward the limit" {
    // Six constraints, with the negated goal y >= 20. Eliminating y pairs
    // two upper bounds with three lower bounds, six rows, but two of them
    // have no atoms and hold, so the step keeps five with the one without y.
    const source =
        \\(x: Int) -> (y: Int) ->
        \\le(add(x, y), 10) -> le(sub(x, y), 10) -> le(sub(y, x), 10) ->
        \\le(0, add(add(x, y), 10)) -> le(0, x) ->
        \\lt(y, 20)
    ;
    try std.testing.expectEqual(.proven, try prove(source, .{ .constraints = 6 }));
}

test "each elimination step takes the atom that leaves the fewest constraints" {
    // Six constraints. Eliminating x first would leave nine; y, then z,
    // then x never leave more than five.
    const source =
        \\(x: Int) -> (y: Int) -> (z: Int) ->
        \\le(x, add(y, 3)) -> le(x, add(z, 4)) -> le(x, 10) -> le(1, x) -> le(2, x) ->
        \\lt(x, 11)
    ;
    try std.testing.expectEqual(.proven, try prove(source, .{ .constraints = 6 }));
}

test "eliminating an atom scales each constraint by the other's coefficient" {
    // 2x <= 3y <= 6, so x <= 3, and x = 3, y = 2 is a solution.
    try expectProven("(x: Int) -> (y: Int) -> le(mul(2, x), mul(3, y)) -> le(y, 2) -> le(x, 3)");
    try expectUnproven("(x: Int) -> (y: Int) -> le(mul(2, x), mul(3, y)) -> le(y, 2) -> le(x, 2)");
}

test "eliminating an atom divides by the common factor of its two coefficients" {
    // Multiplying each constraint by the other's coefficient of y, 3^20,
    // would take the coefficients of x past 2^127.
    try expectProven(
        \\(x: Int) -> (y: Int) ->
        \\le(mul(1267650600228229401496703205376, x), mul(3486784401, y)) ->
        \\lt(mul(3486784401, y), mul(1267650600228229401496703205376, x)) ->
        \\le(x, 0)
    );
}

test "a fact that cannot hold proves its goal without splitting the other facts" {
    // Splitting the 16 disjunctions first would make 65536 cases, which
    // need more memory than the procedure gets here.
    const split = "union(enum) { a: le(i, 0), b: le(1, i) } -> ";
    const source = comptime blk: {
        var s: []const u8 = "(i: Int) -> ";
        for (0..16) |_| s = s ++ split;
        break :blk s ++ "struct { a: le(i, 0), b: Empty } -> le(i, 5)";
    };
    const buffer = try std.testing.allocator.alloc(u8, 1 << 20);
    defer std.testing.allocator.free(buffer);
    var fixed: std.heap.FixedBufferAllocator = .init(buffer);
    try std.testing.expectEqual(.proven, try proveWith(fixed.allocator(), source, .{}));
}

test "the procedure gives up past the disjunction limit" {
    const source = "(x: Int) -> union(enum) { zero: Eq(Int, x, 0), big: le(2, x) } -> (Eq(Int, x, 0) -> Empty) -> le(2, x)";
    // One case without the facts, where x is 0. That breaks x != 0, so two
    // more for x < 0 and x > 0, each of which breaks the first fact, so two
    // more for each of those.
    try std.testing.expectEqual(.proven, try prove(source, .{ .cases = 7 }));
    try std.testing.expectError(error.GaveUp, prove(source, .{ .cases = 6 }));
}

test "a fact is split only where the values found without it break it" {
    // Each x != k alone splits in two, which would make 4096 cases.
    const source = comptime blk: {
        var s: []const u8 = "(x: Int) -> le(0, x) -> ";
        for (1..13) |k| s = s ++ std.fmt.comptimePrint("(Eq(Int, x, {d}) -> Empty) -> ", .{k});
        break :blk s;
    };
    try std.testing.expectEqual(.proven, try prove(source ++ "le(0, add(x, 1))", .{ .cases = 1 }));
    // From 0 up, each number it tries is one that a fact excludes.
    try std.testing.expectEqual(.proven, try prove(source ++ "(Eq(Int, x, 0) -> Empty) -> lt(12, x)", .{}));
    try std.testing.expectEqual(.unproven, try prove(source ++ "(Eq(Int, x, 0) -> Empty) -> lt(13, x)", .{}));
}

/// The largest `Number`, 2^255 - 1.
const max = std.fmt.comptimePrint("{d}", .{std.math.maxInt(Number)});

test "the procedure gives up when a number outgrows `Number`" {
    // Wrapping around would prove the goal in each of these: while reading
    // a term,
    try std.testing.expectError(error.GaveUp, prove("(x: Int) -> le(0, add(add(x, " ++ max ++ "), " ++ max ++ ")) -> le(2, x)", .{}));
    try std.testing.expectError(error.GaveUp, prove("(x: Int) -> le(sub(sub(x, " ++ max ++ "), 1), 0) -> lt(x, 0)", .{}));
    try std.testing.expectError(error.GaveUp, prove("(x: Int) -> le(mul(" ++ max ++ ", mul(2, x)), 0) -> le(0, x)", .{}));
    // and while eliminating x, which adds max * y to max * y in the first,
    // and the bound max to max in the second.
    const coefficient = "(x: Int) -> (y: Int) -> le(add(x, mul({0s}, y)), 0) -> le(mul({0s}, y), x) -> le(0, add(y, 1)) -> le(0, add(y, 2)) -> le(0, y)";
    const bound = "(x: Int) -> le(x, {0s}) -> lt(x, sub(0, {0s}))";
    try std.testing.expectError(error.GaveUp, prove(std.fmt.comptimePrint(coefficient, .{max}), .{}));
    try std.testing.expectError(error.GaveUp, prove(std.fmt.comptimePrint(bound, .{max}), .{}));
    // With small numbers they stay unproven: y = -1 and x = 0 are solutions.
    try expectUnproven(std.fmt.comptimePrint(coefficient, .{"3"}));
    try expectUnproven(std.fmt.comptimePrint(bound, .{"3"}));
    // A coefficient of -2^255 alone has a common factor of 2^255.
    try std.testing.expectError(error.GaveUp, prove("(x: Int) -> le(sub(sub(0, mul(" ++ max ++ ", x)), x), 0) -> le(0, x)", .{}));
}

test "an unproven goal comes with values that satisfy the facts and break it" {
    // a + b overflows u32.
    const values = (try counterexample(2,
        \\(a: Int) -> (b: Int) ->
        \\le(0, a) -> le(a, 4294967295) -> le(0, b) -> le(b, 4294967295) ->
        \\le(add(a, b), 4294967295)
    )).?;
    const a = values[0].?;
    const b = values[1].?;
    try std.testing.expect(0 <= a and a <= 4294967295);
    try std.testing.expect(0 <= b and b <= 4294967295);
    try std.testing.expect(a + b > 4294967295);
}

test "each value is the one nearest 0 that the facts allow" {
    try std.testing.expectEqual([1]?Number{3}, (try counterexample(1, "(x: Int) -> le(x, 10) -> le(x, 2)")).?);
    try std.testing.expectEqual([1]?Number{-3}, (try counterexample(1, "(x: Int) -> le(sub(0, 10), x) -> le(sub(0, 2), x)")).?);
    try std.testing.expectEqual([2]?Number{ 3, -2 }, (try counterexample(2, "(x: Int) -> (y: Int) -> le(3, x) -> le(y, sub(0, 2)) -> le(add(x, y), 0)")).?);
}

test "values satisfy a fact that is a disjunction through one of its cases" {
    try std.testing.expectEqual([1]?Number{0}, (try counterexample(1, "(x: Int) -> union(enum) { zero: Eq(Int, x, 0), big: le(2, x) } -> le(2, x)")).?);
}

test "values on which a product does not evaluate as its atom are dropped" {
    // The atom x * x can be -1, but no value of x gives that.
    try std.testing.expectEqual(null, try counterexample(1, "(x: Int) -> le(0, mul(x, x))"));
}

test "a bound that is not a whole number is rounded toward the values the facts allow" {
    // y is -1, so 2x <= 3y gives x <= -1.5, and x takes -2.
    try std.testing.expectEqual([2]?Number{ -2, -1 }, (try counterexample(2, "(x: Int) -> (y: Int) -> le(mul(2, x), mul(3, y)) -> le(y, sub(0, 1)) -> le(sub(0, 1), y) -> le(0, x)")).?);
    // y is 1, so 3y <= 2x gives x >= 1.5, and x takes 2.
    try std.testing.expectEqual([2]?Number{ 2, 1 }, (try counterexample(2, "(x: Int) -> (y: Int) -> le(mul(3, y), mul(2, x)) -> le(y, 1) -> le(1, y) -> le(x, 0)")).?);
}

test "a product takes the value its factors give" {
    // x is 1, so the atom (x + 2 - 1) * x is 2, which breaks the goal.
    try std.testing.expectEqual([1]?Number{1}, (try counterexample(1,
        \\(x: Int) -> le(1, x) -> le(x, 1) ->
        \\le(mul(sub(add(x, 2), 1), x), add(x, 1)) -> le(mul(sub(add(x, 2), 1), x), 1)
    )).?);
}

test "values on which evaluation outgrows `Number` are dropped" {
    // x = 2^126 + 1 breaks the goal, but 2x does not fit in 128 bits.
    try std.testing.expectEqual(null, try counterexample(1, "(x: Int) -> le(28948022309329048855892746252171976963317496166410141009864396001978282409985, x) -> lt(add(x, x), 0)"));
}

test "a goal left open with no integer values for the facts comes without values" {
    // 27 <= 11x + 13y <= 45 and -10 <= 7x - 9y <= 4 have rational solutions,
    // which elimination keeps, but no integer one, so the goal stays unproven
    // and back-substitution finds no values.
    const src =
        \\(x: Int) -> (y: Int) ->
        \\le(27, add(mul(11, x), mul(13, y))) -> le(add(mul(11, x), mul(13, y)), 45) ->
        \\le(sub(0, 10), sub(mul(7, x), mul(9, y))) -> le(sub(mul(7, x), mul(9, y)), 4) ->
        \\le(add(x, 1), x)
    ;
    try std.testing.expectEqual(.unproven, try prove(src, .{}));
    try std.testing.expectEqual(null, try counterexample(2, src));
}
