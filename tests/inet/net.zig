//! Reduction of λ-terms as interaction nets, on Church numerals: `n` is the
//! function that applies `s` to `z` `n` times.

const std = @import("std");
const zct = @import("zct");
const Budget = zct.inet.net.Budget;
const Lambda = zct.inet.lambda.Lambda;

const limit: std.Io.Duration = .fromMilliseconds(2000);

/// Builds terms; each binder gets a number of its own.
const Builder = struct {
    arena: std.mem.Allocator,
    binders: u32 = 0,

    fn make(b: *Builder, term: Lambda) !*const Lambda {
        const t = try b.arena.create(Lambda);
        t.* = term;
        return t;
    }

    fn fresh(b: *Builder) u32 {
        b.binders += 1;
        return b.binders;
    }

    fn lambda(b: *Builder, binder: u32, body: *const Lambda) !*const Lambda {
        return b.make(.{ .lambda = .{ .binder = binder, .body = body } });
    }

    fn variable(b: *Builder, binder: u32) !*const Lambda {
        return b.make(.{ .variable = binder });
    }

    fn apply(b: *Builder, function: *const Lambda, arguments: []const *const Lambda) !*const Lambda {
        var t = function;
        for (arguments) |a| t = try b.make(.{ .apply = .{ .function = t, .argument = a } });
        return t;
    }

    fn numeral(b: *Builder, n: u32) !*const Lambda {
        const s = b.fresh();
        const z = b.fresh();
        var body = try b.variable(z);
        for (0..n) |_| body = try b.apply(try b.variable(s), &.{body});
        return b.lambda(s, try b.lambda(z, body));
    }

    /// `|m| |n| |s| |z| m(s, n(s, z))`
    fn plus(b: *Builder) !*const Lambda {
        const m, const n, const s, const z = .{ b.fresh(), b.fresh(), b.fresh(), b.fresh() };
        const rest = try b.apply(try b.variable(n), &.{ try b.variable(s), try b.variable(z) });
        const body = try b.apply(try b.variable(m), &.{ try b.variable(s), rest });
        return b.lambda(m, try b.lambda(n, try b.lambda(s, try b.lambda(z, body))));
    }

    /// `|m| |n| |s| m(n(s))`
    fn times(b: *Builder) !*const Lambda {
        const m, const n, const s = .{ b.fresh(), b.fresh(), b.fresh() };
        const body = try b.apply(try b.variable(m), &.{try b.apply(try b.variable(n), &.{try b.variable(s)})});
        return b.lambda(m, try b.lambda(n, try b.lambda(s, body)));
    }

    /// `|x| x(x)`
    fn twice(b: *Builder) !*const Lambda {
        const x = b.fresh();
        return b.lambda(x, try b.apply(try b.variable(x), &.{try b.variable(x)}));
    }
};

/// The number that `term` is the numeral of, or null if it is none.
fn count(term: *const Lambda) ?u32 {
    if (term.* != .lambda or term.lambda.body.* != .lambda) return null;
    const s = term.lambda.binder;
    const inner = term.lambda.body.lambda;
    var body = inner.body;
    var n: u32 = 0;
    while (body.* == .apply) : (n += 1) {
        const function = body.apply.function;
        if (function.* != .variable or function.variable != s) return null;
        body = body.apply.argument;
    }
    return if (body.* == .variable and body.variable == inner.binder) n else null;
}

fn normalize(b: *Builder, term: *const Lambda) !*const Lambda {
    var budget: Budget = .init(std.testing.io, limit);
    return zct.inet.lambda.normalize(b.arena, term, &budget);
}

test "a numeral reads back as itself" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: Builder = .{ .arena = arena.allocator() };
    for ([_]u32{ 0, 1, 2, 7 }) |n| {
        try std.testing.expectEqual(n, count(try normalize(&b, try b.numeral(n))).?);
    }
}

test "numerals add and multiply" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: Builder = .{ .arena = arena.allocator() };
    for ([_][2]u32{ .{ 0, 0 }, .{ 0, 3 }, .{ 1, 1 }, .{ 2, 3 }, .{ 5, 4 } }) |pair| {
        const sum = try b.apply(try b.plus(), &.{ try b.numeral(pair[0]), try b.numeral(pair[1]) });
        try std.testing.expectEqual(pair[0] + pair[1], count(try normalize(&b, sum)).?);
        const product = try b.apply(try b.times(), &.{ try b.numeral(pair[0]), try b.numeral(pair[1]) });
        try std.testing.expectEqual(pair[0] * pair[1], count(try normalize(&b, product)).?);
        // `n(m)` is `m` to the power `n`.
        if (pair[0] == 0) continue;
        const power = try b.apply(try b.numeral(pair[0]), &.{try b.numeral(pair[1])});
        try std.testing.expectEqual(std.math.pow(u32, pair[1], pair[0]), count(try normalize(&b, power)).?);
    }
}

test "an argument that nothing uses is not reduced" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: Builder = .{ .arena = arena.allocator() };
    // (|x| 3)((|x| x(x))(|x| x(x)))
    const loop = try b.apply(try b.twice(), &.{try b.twice()});
    const t = try b.apply(try b.lambda(b.fresh(), try b.numeral(3)), &.{loop});
    try std.testing.expectEqual(3, count(try normalize(&b, t)).?);
}

test "a term that never ends runs out of time" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: Builder = .{ .arena = arena.allocator() };
    const t = try b.apply(try b.twice(), &.{try b.twice()});
    var budget: Budget = .init(std.testing.io, .fromMilliseconds(10));
    try std.testing.expectError(error.TimedOut, zct.inet.lambda.normalize(b.arena, t, &budget));
}

test "a term that copies a copy of itself comes out wrong" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: Builder = .{ .arena = arena.allocator() };
    // (|x| x(x))(2) is 4. Both copies of 2 have the duplicator that 2 has,
    // with one label, and one copy copies the other.
    const t = try b.apply(try b.twice(), &.{try b.numeral(2)});
    const result = normalize(&b, t) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.TimedOut, error.TooLarge, error.BrokenNet => return,
    };
    try std.testing.expect(count(result) != 4);
}
