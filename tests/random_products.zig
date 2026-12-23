//! Compares the arithmetic procedure with brute force: for random facts
//! about three integers and their products, no goal that it proves is false
//! for any three small integers that satisfy the facts, and the values it
//! gives as a counterexample satisfy the facts it lists and break the goal. Each goal is that a sum is at
//! most a number near the largest value it takes, so a step that proves
//! slightly too much shows. Provisional name.
//!
//! usage: random_products <sets of facts> <seed>

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;
const Value = zct.normalize.Value;

/// Brute force tries each variable from `-reach` to `reach`.
const reach = 5;

/// `x`, `y`, `z`, and the products of two of them, in the order of `terms`.
const terms = [_][]const u8{ "x", "y", "z", "mul(x, y)", "mul(z, y)", "mul(z, x)", "mul(x, x)", "mul(add(y, 1), x)", "mul(sub(x, y), z)" };

fn termValue(i: usize, v: [3]i64) i64 {
    const x, const y, const z = v;
    return switch (i) {
        0 => x,
        1 => y,
        2 => z,
        3 => x * y,
        4 => z * y,
        5 => z * x,
        6 => x * x,
        7 => (y + 1) * x,
        8 => (x - y) * z,
        else => unreachable,
    };
}

/// `coefs` times `terms`, summed, is at most `bound`.
const Bound = struct {
    coefs: [terms.len]i64 = @splat(0),
    bound: i64,

    fn sum(b: Bound, v: [3]i64) i64 {
        var out: i64 = 0;
        for (b.coefs, 0..) |k, i| {
            if (k != 0) out += k * termValue(i, v);
        }
        return out;
    }

    fn write(b: Bound, w: *std.Io.Writer) !void {
        var open: usize = 0;
        try w.writeAll("le(");
        for (b.coefs, terms) |k, t| {
            if (k == 0) continue;
            try w.print("add(mul(sub({d}, {d}), {s}), ", .{ @max(k, 0), @max(-k, 0), t });
            open += 1;
        }
        try w.writeAll("0");
        try w.splatByteAll(')', open);
        try w.print(", sub({d}, {d}))", .{ @max(b.bound, 0), @max(-b.bound, 0) });
    }
};

fn satisfied(facts: []const Bound, v: [3]i64) bool {
    for (facts) |f| if (f.sum(v) > f.bound) return false;
    return true;
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const sets = try std.fmt.parseInt(usize, args[1], 10);
    var prng: std.Random.DefaultPrng = .init(try std.fmt.parseInt(u64, args[2], 10));
    const random = prng.random();
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    var proven: usize = 0;
    var broken: usize = 0;
    for (0..sets) |_| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();

        var facts: std.ArrayList(Bound) = .empty;
        // Most variables have a lower and an upper limit.
        for (0..3) |i| for ([_]i64{ 1, -1 }) |sign| {
            if (random.uintLessThan(u8, 8) == 0) continue;
            var f: Bound = .{ .bound = random.intRangeAtMost(i64, -1, reach) };
            f.coefs[i] = sign;
            try facts.append(a, f);
        };
        for (0..random.uintLessThan(usize, 3)) |_| {
            var f: Bound = .{ .bound = random.intRangeAtMost(i64, -3, 3) };
            f.coefs[random.uintLessThan(usize, 3)] = random.intRangeAtMost(i64, -2, 2);
            f.coefs[random.uintLessThan(usize, if (random.boolean()) 3 else terms.len)] = random.intRangeAtMost(i64, -2, 2);
            try facts.append(a, f);
        }
        var goal: Bound = .{ .bound = 0 };
        goal.coefs[3 + random.uintLessThan(usize, terms.len - 3)] = if (random.boolean()) 1 else -1;
        goal.coefs[random.uintLessThan(usize, terms.len)] = random.intRangeAtMost(i64, -2, 2);

        var most: ?i64 = null;
        var x: i64 = -reach;
        while (x <= reach) : (x += 1) {
            var y: i64 = -reach;
            while (y <= reach) : (y += 1) {
                var z: i64 = -reach;
                while (z <= reach) : (z += 1) {
                    const v = [3]i64{ x, y, z };
                    if (satisfied(facts.items, v)) most = @max(most orelse goal.sum(v), goal.sum(v));
                }
            }
        }
        const largest = most orelse continue;
        goal.bound = largest + ([_]i64{ -1, -1, 0, 0, 0, 1, 3, 10 })[random.uintLessThan(usize, 8)];

        var source: std.Io.Writer.Allocating = .init(a);
        try source.writer.writeAll("(x: Int) -> (y: Int) -> (z: Int) -> ");
        for (facts.items) |f| {
            try f.write(&source.writer);
            try source.writer.writeAll(" -> ");
        }
        try goal.write(&source.writer);
        const all, const verdict = try prove(a, init.gpa, source.written());
        switch (verdict) {
            .proven => {
                proven += 1;
                if (goal.bound >= largest) continue;
                std.debug.print("proven, but the facts allow {d}: {s}\n", .{ largest, source.written() });
                return 1;
            },
            .unproven => |why| {
                var v: [3]i64 = @splat(0);
                for (why.values orelse continue) |assignment| {
                    if (assignment.atom.neutral.head != .level) continue;
                    v[assignment.atom.neutral.head.level] = @intCast(assignment.value);
                }
                broken += 1;
                // The first three are the variables themselves.
                const holds = for (all[3..], facts.items) |ty, f| {
                    if (std.mem.indexOfScalar(*const Value, why.facts, ty) != null and f.sum(v) > f.bound) break false;
                } else true;
                if (holds and goal.sum(v) > goal.bound) continue;
                std.debug.print("{any} is no counterexample: {s}\n", .{ v, source.written() });
                return 1;
            },
        }
    }
    // Without proofs and counterexamples, the comparison would show nothing.
    if (proven < sets / 10 or broken < sets / 10) {
        std.debug.print("of {d} goals, only {d} were proven and {d} broken\n", .{ sets, proven, broken });
        return 1;
    }
    return 0;
}

/// The parameter types of the function type `source`, and the procedure's
/// verdict on whether they prove its result type.
fn prove(arena: std.mem.Allocator, gpa: std.mem.Allocator, source: []const u8) !struct { []const *const Value, zct.arith.Verdict } {
    var c: Core = .init(arena);
    const term = try zct.syntax.parse(&c, source);
    _ = try zct.check.infer(&c, .empty, term);
    var ty = try zct.normalize.eval(&c, null, term);
    var facts: std.ArrayList(*const Value) = .empty;
    var depth: u32 = 0;
    while (ty.* == .pi) : (depth += 1) {
        try facts.append(arena, ty.pi.domain);
        ty = try zct.normalize.instantiate(&c, zct.normalize.codomainOf(&c, ty), try zct.normalize.variable(&c, depth));
    }
    const verdict = zct.arith.prove(&c, gpa, depth, facts.items, ty, .{}) catch |err| switch (err) {
        error.GaveUp => zct.arith.Verdict{ .unproven = .{ .facts = &.{}, .values = null } },
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ facts.items, verdict };
}
