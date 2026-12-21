//! A Zig file that zct reads: its syntax tree and the locations that
//! diagnostics point at, counted as the Zig compiler counts them.

const std = @import("std");
const Ast = std.zig.Ast;
const Writer = std.Io.Writer;

/// A 1-based line and column; the column counts bytes.
pub const Location = struct { line: usize, column: usize };

/// The location of byte `offset` of `text`.
pub fn locate(text: []const u8, offset: usize) Location {
    var loc: Location = .{ .line = 1, .column = 1 };
    for (text[0..offset]) |byte| {
        if (byte == '\n') {
            loc = .{ .line = loc.line + 1, .column = 1 };
        } else {
            loc.column += 1;
        }
    }
    return loc;
}

/// Writes the first parse error of `tree`, read from `path`, and its notes,
/// with the message and location the Zig compiler gives them. `tree` must
/// have an error.
pub fn writeParseError(tree: Ast, path: []const u8, w: *Writer) Writer.Error!void {
    const first = tree.errors[0];
    // As the compiler does, an invalid token that starts like a string,
    // character or comment is reported at its first bad byte, which is more
    // precise than the parser's "expected" message.
    const token = first.token + @intFromBool(first.token_is_prev);
    const start = tree.tokenStart(token);
    if (tree.tokenTag(token) == .invalid and isQuotedStart(tree.source[start..])) {
        const slice = tree.tokenSlice(token);
        const bad = for (slice, 0..) |byte, i| switch (byte) {
            0x00...0x09, 0x0b...0x1f, 0x7f => break i,
            else => {},
        } else slice.len;
        const err: Ast.Error = .{ .tag = .invalid_byte, .token = token, .extra = .{ .offset = bad } };
        return writeMessage(tree, path, "error", err, start + bad, w);
    }
    try writeMessage(tree, path, "error", first, tree.tokenStart(first.token) + tree.errorOffset(first), w);
    for (tree.errors[1..]) |err| {
        if (!err.is_note) break;
        try writeMessage(tree, path, "note", err, tree.tokenStart(err.token), w);
    }
}

fn isQuotedStart(text: []const u8) bool {
    return text[0] == '"' or text[0] == '\'' or text[0] == '/' or std.mem.startsWith(u8, text, "\\\\");
}

fn writeMessage(tree: Ast, path: []const u8, kind: []const u8, err: Ast.Error, offset: usize, w: *Writer) Writer.Error!void {
    const loc = locate(tree.source, offset);
    try w.print("{s}:{d}:{d}: {s}: ", .{ path, loc.line, loc.column, kind });
    try tree.renderError(err, w);
    try w.writeByte('\n');
}

const testing = std.testing;

test "a location counts lines and bytes from 1" {
    const text = "ab\ncd\n";
    try testing.expectEqual(Location{ .line = 1, .column = 1 }, locate(text, 0));
    try testing.expectEqual(Location{ .line = 1, .column = 3 }, locate(text, 2));
    try testing.expectEqual(Location{ .line = 2, .column = 2 }, locate(text, 4));
    try testing.expectEqual(Location{ .line = 3, .column = 1 }, locate(text, 6));
}

fn expectParseError(source: [:0]const u8, expected: []const u8) !void {
    var tree = try Ast.parse(testing.allocator, source, .{});
    defer tree.deinit(testing.allocator);
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeParseError(tree, "a.zig", &out.writer);
    try testing.expectEqualStrings(expected, out.written());
}

// The expected output is what `zig ast-check` 0.17.1 prints, without its
// source line and caret.
test "a parse error is reported where the compiler reports it" {
    // After the token before the missing one,
    try expectParseError("fn f() u8 {\n    const x = 1\n    return x;\n}\n", "a.zig:2:16: error: expected ';' after statement\n");
    // at the unexpected token,
    try expectParseError("const a = 1;\nconst b = ;\nconst c = ;\n", "a.zig:2:11: error: expected expression, found ';'\n");
    // and at the first bad byte of an unterminated string.
    try expectParseError("const s = \"abc;\n", "a.zig:1:16: error: string literal contains invalid byte: '\\n'\n");
    try expectParseError("fn f() u8 {\n    return \"a\tb\";\n}\n", "a.zig:2:14: error: string literal contains invalid byte: '\\t'\n");
}
