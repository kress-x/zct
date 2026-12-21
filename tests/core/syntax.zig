//! Reading core terms back from their printed form.

const std = @import("std");
const zct = @import("zct");
const Core = zct.core.Core;

/// Checks that `source` reads as a term that prints as `source` again.
fn expectRoundTrip(source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Core = .init(arena.allocator());
    const t = try zct.syntax.parse(&c, source);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try c.print(std.testing.allocator, &out.writer, t);
    try std.testing.expectEqualStrings(source, out.written());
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

test "a literal past i128 or a subset without a bar is a syntax error" {
    try expectParseError("170141183460469231731687303715884105728", error.SyntaxError);
    try expectParseError("{x: Int le(0, x)}", error.SyntaxError);
}
