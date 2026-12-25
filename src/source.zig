//! A Zig file that zct reads: its syntax tree and the locations that
//! diagnostics point at, counted as the Zig compiler counts them.

const std = @import("std");
const Ast = std.zig.Ast;
const Allocator = std.mem.Allocator;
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

/// One line zct prints about a file.
pub const Message = struct {
    kind: Kind,
    /// The byte offset in the file of what the message is about.
    offset: usize,
    text: []const u8,
    /// The index of the file the offset is in, when it is another of the
    /// run's files than the one whose messages hold it, as for a note at
    /// the precondition of a function of an imported file. Provisional
    /// name.
    unit: ?u32 = null,
    /// Whether it is a borrow conflict, which a comment may hide and an
    /// option may turn into a warning. Provisional name.
    conflict: bool = false,
    /// Whether it is a doubt: zct cannot tell whether it is an error.
    /// Provisional name.
    doubt: bool = false,

    pub const Kind = enum { @"error", warning, note, suggestion };
};

/// Writes `message` about the file at `path` with contents `text`, in the
/// Zig compiler's format.
pub fn write(w: *Writer, path: []const u8, text: []const u8, message: Message) Writer.Error!void {
    const loc = locate(text, message.offset);
    try w.print("{s}:{d}:{d}: {t}: {s}\n", .{ path, loc.line, loc.column, message.kind, message.text });
}

/// Appends the first parse error of `tree` and its notes to `messages`, with
/// the text and location the Zig compiler gives them. `tree` must have an
/// error. Byte `i` of `tree.source` is byte `base + i` of the file, for `i`
/// below `len`; a message about a later byte, which zct added to the text it
/// parsed, points at byte `base + len` instead.
pub fn appendParseError(arena: Allocator, tree: Ast, base: usize, len: usize, messages: *std.ArrayList(Message)) Allocator.Error!void {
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
        return messages.append(arena, .{ .kind = .@"error", .offset = fileOffset(base, len, start + bad), .text = try render(arena, tree, err) });
    }
    try messages.append(arena, .{
        .kind = .@"error",
        .offset = fileOffset(base, len, tree.tokenStart(first.token) + tree.errorOffset(first)),
        .text = try render(arena, tree, first),
    });
    for (tree.errors[1..]) |err| {
        if (!err.is_note) break;
        try messages.append(arena, .{ .kind = .note, .offset = fileOffset(base, len, tree.tokenStart(err.token)), .text = try render(arena, tree, err) });
    }
}

fn fileOffset(base: usize, len: usize, i: usize) usize {
    return base + @min(i, len);
}

fn isQuotedStart(text: []const u8) bool {
    return text[0] == '"' or text[0] == '\'' or text[0] == '/' or std.mem.startsWith(u8, text, "\\\\");
}

/// Sorts `messages` by where they point, keeping each note after the error
/// or warning before it, and messages at the same place in the order they
/// came.
/// Provisional name.
pub fn sortByLocation(arena: Allocator, messages: []Message) Allocator.Error!void {
    const Keyed = struct {
        key: usize,
        message: Message,

        fn lessThan(_: void, a: @This(), b: @This()) bool {
            return a.key < b.key;
        }
    };
    const keyed = try arena.alloc(Keyed, messages.len);
    var key: usize = 0;
    for (messages, keyed) |message, *k| {
        if (message.kind != .note) key = message.offset;
        k.* = .{ .key = key, .message = message };
    }
    std.mem.sort(Keyed, keyed, {}, Keyed.lessThan);
    for (messages, keyed) |*message, k| message.* = k.message;
}

fn render(arena: Allocator, tree: Ast, err: Ast.Error) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    tree.renderError(err, &out.writer) catch return error.OutOfMemory;
    return out.written();
}

const testing = std.testing;

test "a location counts lines and bytes from 1" {
    const text = "ab\ncd\n";
    try testing.expectEqual(Location{ .line = 1, .column = 1 }, locate(text, 0));
    try testing.expectEqual(Location{ .line = 1, .column = 3 }, locate(text, 2));
    try testing.expectEqual(Location{ .line = 2, .column = 2 }, locate(text, 4));
    try testing.expectEqual(Location{ .line = 3, .column = 1 }, locate(text, 6));
}

fn expectParseError(text: [:0]const u8, expected: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const tree = try Ast.parse(arena.allocator(), text, .{});
    var messages: std.ArrayList(Message) = .empty;
    try appendParseError(arena.allocator(), tree, 0, text.len, &messages);
    var out: Writer.Allocating = .init(arena.allocator());
    for (messages.items) |message| try write(&out.writer, "a.zig", text, message);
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

test "messages sort by location, each note after its error" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var messages = [_]Message{
        .{ .kind = .@"error", .offset = 10, .text = "late" },
        .{ .kind = .note, .offset = 3, .text = "note of late" },
        .{ .kind = .@"error", .offset = 5, .text = "early" },
        .{ .kind = .@"error", .offset = 5, .text = "early too" },
    };
    try sortByLocation(arena.allocator(), &messages);
    var texts: [messages.len][]const u8 = undefined;
    for (messages, &texts) |m, *t| t.* = m.text;
    try testing.expectEqualDeep([_][]const u8{ "early", "early too", "late", "note of late" }, texts);
}
