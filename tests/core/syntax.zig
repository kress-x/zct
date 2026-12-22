//! Reading core terms back from their printed form.

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;

/// Checks that `source` reads as a term that prints as `source` again.
fn expectRoundTrip(source: []const u8) !void {
    try expectPrinted(source, source);
}

/// Checks that `source` reads as a term that prints as `printed`.
fn expectPrinted(source: []const u8, printed: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const t = try zct.syntax.parse(&c, source);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try c.print(std.testing.allocator, &out.writer, t);
    try std.testing.expectEqualStrings(printed, out.written());
}

fn expectParseError(source: []const u8, expected: zct.syntax.Error) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    try std.testing.expectError(expected, zct.syntax.parse(&c, source));
}

test "every printed form reads back as the same term" {
    try expectRoundTrip("Type");
    try expectRoundTrip("Type1");
    try expectRoundTrip("@as((A: Type) -> A -> A, |A| |x| x)");
    try expectRoundTrip("(A: Type) -> (B: A -> Type) -> (x: A) -> B(x)");
    try expectRoundTrip("(Type -> Type) -> Type");
    try expectRoundTrip("|f| |a| |b| f(a, b)");
    try expectRoundTrip("(|x| x)(Type)");
    try expectRoundTrip("|f| |a| f(a, a)");
    try expectRoundTrip("let A = Type; @as(A -> A, |x| x)");
    try expectRoundTrip("@as(?0, ?1)");
    try expectRoundTrip("|Nat| |pred| rec f: Nat -> Type decreases |n| n = |n| f(pred(n))");
    try expectRoundTrip("#0");
    try expectRoundTrip("|y| #1(y)");
}

test "multiplicities read back on binders and scrutinees, and a lone 0 or 1 stays a literal" {
    try expectRoundTrip("(1 x: Int) -> Int");
    try expectRoundTrip("(0 A: Type) -> A -> A");
    try expectRoundTrip("let 1 x = 5; x");
    try expectRoundTrip("let 0 x = 5; 0");
    try expectRoundTrip("|s| switch (1 s, |_| Int) { .none => 0, .some => |n| n }");
    try expectRoundTrip("switch (0 0, |_| Int) {}");
    try expectRoundTrip("switch (0, |_| Int) {}");
    try expectRoundTrip("switch (1, |_| Int) {}");
    try expectPrinted("(1)", "1");
    try expectPrinted("(10)", "10");
}

test "names resolve to the nearest binder, and primed names are distinct" {
    try expectRoundTrip("|x| |x'| x");
    try expectRoundTrip("|x| |x'| x'");
    try expectRoundTrip("(x: Type) -> (x': x) -> x'");
    try expectRoundTrip("|letter| letter");
}

test "text that is not a term is rejected" {
    try expectParseError("|x| y", error.UnknownName);
    try expectParseError("|x|", error.SyntaxError);
    try expectParseError("Type Type", error.SyntaxError);
    try expectParseError("(Type", error.SyntaxError);
    try expectParseError("(A: Type) A", error.SyntaxError);
}

test "literals, built-ins and subsets read back" {
    try expectRoundTrip("add(1, -2)");
    try expectRoundTrip("{x: Int | le(0, x)}");
    try expectRoundTrip("|P| Subset(Int, P)");
    try expectRoundTrip("Subset(|x| x)");
    try expectRoundTrip("|Int'| Int'");
}

test "a binder is primed when its name is a sort or a built-in" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    // The binder shadows the built-in: this is the identity.
    try c.print(std.testing.allocator, &out.writer, try zct.syntax.parse(&c, "|Int| Int"));
    try out.writer.writeAll(", ");
    try c.print(std.testing.allocator, &out.writer, try c.lambda("Type", try c.variable(0)));
    try out.writer.writeAll(", ");
    try c.print(std.testing.allocator, &out.writer, try zct.syntax.parse(&c, "|x| Int"));
    try std.testing.expectEqualStrings("|Int'| Int', |Type'| Type', |x| Int", out.written());
}

test "a literal past `Number` or a subset without a bar is a syntax error" {
    try expectParseError("57896044618658097711785492504343953926634992332820282019728792003956564819968", error.SyntaxError);
    try expectParseError("{x: Int le(0, x)}", error.SyntaxError);
}

test "records, sums, fields and switches read back" {
    try expectRoundTrip("struct { a: Int, b: Bool }");
    try expectRoundTrip("struct {}");
    try expectRoundTrip("@as(struct { a: Int }, .{ .a = 1 })");
    try expectRoundTrip("@as(struct {}, .{})");
    try expectRoundTrip("@as(struct { a: Int }, .{ .a = 1 }).a");
    try expectRoundTrip("union(enum) { none, some: Int }");
    try expectRoundTrip("union(enum) {}");
    try expectRoundTrip("@as(Option(Int), .some(3))");
    try expectRoundTrip("@as(Option(Bool), .some(.true))");
    try expectRoundTrip("@as(Bool, .true)");
    try expectRoundTrip("|r| r.a");
    try expectRoundTrip("|r| r.a.b");
    try expectRoundTrip("|f| f(1).a");
    try expectRoundTrip("|r| r.f(1)");
    try expectRoundTrip("|b| switch (b, |x| Int) { .false => 0, .true => 1 }");
    try expectRoundTrip("|o| switch (o, |_| Int) { .none => 0, .some => |n| n }");
    try expectRoundTrip("|o| switch (o, |_| Int) { .none => 0, .some => 1 }");
    try expectRoundTrip("|b| switch (b, |_| Int -> Int) { .false => |_| |n| n, .true => |_| |n| add(n, 1) }");
    try expectRoundTrip("|e| switch (e, |x| Int) {}");
    try expectRoundTrip("(|r| r).a");
    // Only `struct {}` as a variant and `.{}` as a payload are left out.
    try expectRoundTrip("union(enum) { a: .{} }");
    try expectRoundTrip(".a(struct {})");
}

test "a dependent function type names its binder when a record, sum or switch uses it" {
    try expectRoundTrip("(T: Type) -> struct { a: T }");
    try expectRoundTrip("(T: Type) -> union(enum) { a: T }");
    try expectRoundTrip("(x: Int) -> Eq(struct { a: Int }, .{ .a = x }, .{ .a = 1 })");
    try expectRoundTrip("(r: struct { a: Int }) -> Eq(Int, r.a, 1)");
    try expectRoundTrip("(x: Int) -> Eq(Option(Int), .some(x), .none)");
    try expectRoundTrip("(b: Bool) -> switch (b, |_| Type) { .false => Int, .true => Bool }");
    try expectRoundTrip("(T: Type) -> (b: Bool) -> switch (b, |_| T) { .false => Int, .true => Int }");
    try expectRoundTrip("|o| (n: Int) -> switch (o, |_| Type) { .none => Eq(Int, n, n), .some => Int }");
    try expectRoundTrip("|o| (n: Int) -> switch (o, |_| Type) { .none => Int, .some => |m| Eq(Int, m, n) }");
}

test "a field list may end with a comma" {
    try expectPrinted("struct { a: Int, }", "struct { a: Int }");
    try expectPrinted("@as(struct { a: Int }, .{ .a = 1, })", "@as(struct { a: Int }, .{ .a = 1 })");
    try expectPrinted("union(enum) { none, some: Int, }", "union(enum) { none, some: Int }");
    try expectPrinted("|b| switch (b, |x| Int) { .false => 0, .true => 1, }", "|b| switch (b, |x| Int) { .false => 0, .true => 1 }");
}

test "a malformed record, sum or switch is a syntax error" {
    try expectParseError("union { a: Int }", error.SyntaxError);
    try expectParseError("struct { a }", error.SyntaxError);
    try expectParseError("struct { a: Int,, }", error.SyntaxError);
    try expectParseError("struct { , }", error.SyntaxError);
    try expectParseError(".{ a = 1 }", error.SyntaxError);
    try expectParseError("|r| r.", error.SyntaxError);
    try expectParseError("|b| switch (b) {}", error.SyntaxError);
    try expectParseError("|b| switch (b, |x| Int) { false => 0 }", error.SyntaxError);
    try expectParseError("|b| switch (b, |x| Int) { .false 0 }", error.SyntaxError);
}

test "a binder is primed when its name is a keyword" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    for ([_][]const u8{ "let", "rec", "struct", "union", "switch" }) |name| {
        try c.print(std.testing.allocator, &out.writer, try c.lambda(name, try c.variable(0)));
        try out.writer.writeAll(", ");
    }
    try std.testing.expectEqualStrings("|let'| let', |rec'| rec', |struct'| struct', |union'| union', |switch'| switch', ", out.written());
}

test "a prong built without a capture name prints one when it needs it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const int = try c.builtin(.Int);
    const prong = try c.lambda("n", try c.variable(0));
    const t = try c.lambda("b", try c.match(.many, try c.variable(0), "x", int, &.{
        .{ .name = "false", .binder = "", .body = prong },
        .{ .name = "true", .binder = "", .body = try c.variable(0) },
    }));
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try c.print(std.testing.allocator, &out.writer, t);
    try std.testing.expectEqualStrings("|b| switch (b, |x| Int) { .false => |_| |n| n, .true => |_| _ }", out.written());
}
