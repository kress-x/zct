//! `//@` annotations: finding their blocks in a file, parsing each block's
//! word and Zig text, and attaching it to the token it annotates.
//!
//! A `//@` line that starts with one of the nine words is a block of its
//! own. Other `//@` lines are ghost code, and ghost lines on consecutive
//! lines form one block. A block applies to the first token after it that is
//! not a doc comment.
//!
//! The Zig text is parsed with `std.zig.Ast` from a copy of the file from
//! the block's first `//@` to the end of its last line, with everything but
//! the text blanked, so its offsets are the file's offsets minus the offset
//! of that `//@`, and a parse error points where it would in the file.
//!
//! The blocks attached to a function also decide whether zct checks it,
//! which `status` answers for the translator and for `totality.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const source = @import("source.zig");
const Message = source.Message;

/// The words a block may start with.
pub const Word = enum { check, trusted, ensures, invariant, decreases, law, lemma, spec, ignore };

/// The rules an `ignore` may name (design D8).
pub const Rule = enum { borrow };

pub const Block = struct {
    /// The word the block starts with, or null for ghost code.
    word: ?Word,
    /// The byte offset in the file of the block's first `//@`.
    start: usize,
    /// The token of the file's tree that the block annotates.
    token: Ast.TokenIndex,
    /// The name an `ensures` or `invariant` captures, as `r` in `|r|`. The
    /// `invariant` of a struct always has one.
    capture: ?[]const u8 = null,
    /// The expression after `ensures`, `invariant` or `decreases`, or the
    /// ghost code. Null for the other words and when the text did not parse.
    text: ?Text = null,
    /// Whether the text did not parse. zct has reported why.
    malformed: bool = false,
    /// Whether the block is a `check` at the top of the file, before any
    /// token but `//!` comments, so every function in the file is checked,
    /// even when a function follows it directly. Provisional name.
    file_wide: bool = false,
    /// What an `ignore` says. Null for the other words.
    ignore: ?Ignore = null,
};

/// An `ignore` comment. Provisional name.
pub const Ignore = struct {
    rule: Rule,
    /// Why, as the string between its quotes is written.
    reason: []const u8,
    /// The last token of what it covers, which starts at the block's token:
    /// the statement there, up to the first block in it. Null if it covers
    /// nothing, as at the end of a block.
    last: ?Ast.TokenIndex,
};

/// Whether `block`, of `tree`, is an `ignore` of `rule` that covers byte
/// `offset` of the file.
pub fn ignores(tree: Ast, block: Block, rule: Rule, offset: usize) bool {
    const ignore = block.ignore orelse return false;
    const last = ignore.last orelse return false;
    return ignore.rule == rule and offset >= tree.tokenStart(block.token) and offset < tree.tokenStart(last) + tree.tokenSlice(last).len;
}

/// The innermost function of `tree` with a body that `token` is in.
pub fn functionAround(tree: Ast, token: Ast.TokenIndex) ?Ast.Node.Index {
    var found: ?Ast.Node.Index = null;
    for (0..tree.nodes.len) |i| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
        if (tree.nodeTag(node) != .fn_decl) continue;
        if (token < tree.firstToken(node) or token > tree.lastToken(node)) continue;
        if (found) |outer| if (tree.firstToken(node) < tree.firstToken(outer)) continue;
        found = node;
    }
    return found;
}

/// The `struct` token of the declaration `const Name = struct {` that starts
/// at `token` of `tree`, if one does.
pub fn structAt(tree: Ast, token: Ast.TokenIndex) ?Ast.TokenIndex {
    var t = token;
    if (tree.tokenTag(t) == .keyword_pub) t += 1;
    for ([_]std.zig.Token.Tag{ .keyword_const, .identifier, .equal }) |tag| {
        if (tree.tokenTag(t) != tag) return null;
        t += 1;
    }
    if (tree.tokenTag(t) == .keyword_extern or tree.tokenTag(t) == .keyword_packed) t += 1;
    return if (tree.tokenTag(t) == .keyword_struct) t else null;
}

/// Zig text from a block: an expression after a word, or ghost code as a
/// block expression whose statements are the ghost lines.
pub const Text = struct {
    /// Byte `i` of `tree.source` is byte `base + i` of the file.
    tree: Ast,
    base: usize,
    node: Ast.Node.Index,
};

/// Whether the statement `node` of the ghost code `tree` is a compile log,
/// which only prints. Provisional name.
pub fn isLog(tree: Ast, node: Ast.Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@compileLog"),
        else => false,
    };
}

/// Whether `block` is ghost code that only prints. Provisional name.
pub fn onlyLogs(block: Block) bool {
    if (block.word != null) return false;
    const text = block.text orelse return false;
    var buffer: [2]Ast.Node.Index = undefined;
    for (text.tree.blockStatements(&buffer, text.node).?) |statement| if (!isLog(text.tree, statement)) return false;
    return true;
}

/// Finds the blocks of `tree`, a file without parse errors, in source order,
/// and appends an error to `messages` for each block zct cannot use. A
/// misplaced block is left out; a malformed one is kept and marked.
pub fn scan(arena: Allocator, tree: Ast, messages: *std.ArrayList(Message)) Allocator.Error![]const Block {
    var scanner: Scanner = .{ .arena = arena, .tree = tree, .messages = messages };
    var tokenizer: std.zig.Tokenizer = .init(tree.source);
    var gap_start: usize = 0;
    var index: Ast.TokenIndex = 0;
    while (true) : (index += 1) {
        // The parser read the same tokens, so their indices match the tree's.
        const token = tokenizer.next();
        std.debug.assert(tree.tokenStart(index) == token.loc.start);
        // Between two tokens there is only whitespace and plain comments.
        try scanner.gap(gap_start, token.loc.start, index);
        if (token.tag == .eof) break;
        if (token.tag != .container_doc_comment) scanner.at_top = false;
        gap_start = token.loc.end;
    }
    return scanner.blocks.items;
}

/// Whether zct checks a function (annotations spec, "Which functions are
/// checked"). Provisional name.
pub const Status = enum { unchecked, checked, trusted, malformed };

/// Whether `blocks` holds a `check` at the top of the file.
pub fn fileWide(blocks: []const Block) bool {
    for (blocks) |block| {
        if (block.file_wide) return true;
    }
    return false;
}

/// The status of the function `node` of `tree`, whose blocks are `blocks`,
/// in a file that starts with `//@ check` if `file_wide`. A `trusted`
/// function is not checked, whatever else annotates it, and neither is one
/// with a malformed block before or in it, since its parse error is
/// reported and what depends on it cannot be checked. A function without a
/// body, such as an `extern` one, is trusted or unchecked.
pub fn status(tree: Ast, blocks: []const Block, file_wide: bool, node: Ast.Node.Index) Status {
    const first = tree.firstToken(node);
    const last = tree.lastToken(node);
    const start = tree.tokenStart(first);
    const end = tree.tokenStart(last) + tree.tokenSlice(last).len;
    var result: Status = if (file_wide) .checked else .unchecked;
    for (blocks) |block| {
        const attached = block.token == first;
        if (!attached and (block.start < start or block.start >= end)) continue;
        if (block.malformed) return .malformed;
        if (!attached) continue;
        if (block.word == .trusted) {
            result = .trusted;
        } else if (result != .trusted) {
            result = .checked;
        }
    }
    return if (result == .checked and tree.nodeTag(node) != .fn_decl) .unchecked else result;
}

/// A `//@` comment: where it starts, and the range of its text after `//@`.
//@ invariant |l| l.comment <= l.text and l.text <= l.end
const Line = struct { comment: usize, text: usize, end: usize };

const Scanner = struct {
    arena: Allocator,
    tree: Ast,
    messages: *std.ArrayList(Message),
    blocks: std.ArrayList(Block) = .empty,
    /// Consecutive ghost lines not yet made into a block.
    ghost: std.ArrayList(Line) = .empty,
    /// Whether every token before the current gap is a `//!` comment.
    at_top: bool = true,
    /// The first token of every statement in a block, with the statement,
    /// and every block's closing brace: the places ghost code may go. Found
    /// when first needed.
    statements: ?std.AutoHashMapUnmanaged(Ast.TokenIndex, Ast.Node.OptionalIndex) = null,

    /// Scans the bytes from `start` to `end`, which come before token `next`.
    fn gap(s: *Scanner, start: usize, end: usize, next: Ast.TokenIndex) Allocator.Error!void {
        const text = s.tree.source;
        var target = next;
        while (s.tree.tokenTag(target) == .doc_comment or s.tree.tokenTag(target) == .container_doc_comment) target += 1;
        var pos = start;
        while (pos < end) {
            if (text[pos] != '/') {
                pos += 1;
                continue;
            }
            const line_end = std.mem.indexOfScalarPos(u8, text[0..end], pos, '\n') orelse end;
            const comment = pos;
            pos = line_end;
            if (!std.mem.startsWith(u8, text[comment..line_end], "//@")) continue;
            const line: Line = .{
                .comment = comment,
                .text = comment + 3,
                .end = if (text[line_end - 1] == '\r') line_end - 1 else line_end,
            };
            // A comment after code starts its gap, so no ghost line is pending.
            if (!onOwnLine(text, comment)) {
                try s.fail(comment, "annotation must be on its own line", .{});
                continue;
            }
            // Zig rejects a tab in a comment, so only spaces separate words.
            const rest = std.mem.trimStart(u8, text[line.text..line.end], " ");
            const word_start = line.end - rest.len;
            var word_len: usize = 0;
            while (word_len < rest.len and isIdentifierByte(rest[word_len])) word_len += 1;
            if (std.meta.stringToEnum(Word, rest[0..word_len])) |word| {
                try s.flushGhost(target);
                try s.wordBlock(line, word, word_start, target);
            } else {
                if (s.ghost.items.len > 0 and !adjacent(text, s.ghost.items[s.ghost.items.len - 1], line)) try s.flushGhost(target);
                try s.ghost.append(s.arena, line);
            }
        }
        try s.flushGhost(target);
    }

    fn wordBlock(s: *Scanner, line: Line, word: Word, word_start: usize, target: Ast.TokenIndex) Allocator.Error!void {
        const text = s.tree.source;
        var block: Block = .{ .word = word, .start = line.comment, .token = target };
        var pos = word_start + @tagName(word).len;
        while (pos < line.end and text[pos] == ' ') pos += 1;
        switch (word) {
            .check, .trusted, .law, .lemma, .spec => if (pos < line.end) {
                return s.fail(pos, "'{t}' takes nothing after it", .{word});
            },
            .ensures, .invariant, .decreases => {
                const base = line.comment;
                const buffer = try blank(s.arena, text, base, line.end, &.{.{ .comment = pos, .text = pos, .end = line.end }}, "");
                if (pos < line.end and text[pos] == '|') {
                    if (word == .decreases) return s.fail(pos, "'decreases' takes no capture", .{});
                    var tokenizer: std.zig.Tokenizer = .init(buffer);
                    tokenizer.index = pos + 1 - base;
                    const name = tokenizer.next();
                    if (name.tag != .identifier) return s.fail(base + name.loc.start, "expected a name after '|'", .{});
                    const close = tokenizer.next();
                    if (close.tag != .pipe) return s.fail(base + close.loc.start, "expected '|' after the captured name", .{});
                    block.capture = text[base + name.loc.start .. base + name.loc.end];
                    pos = base + close.loc.end;
                    @memset(buffer[0..close.loc.end], ' ');
                }
                if (std.mem.trim(u8, text[pos..line.end], " ").len == 0) {
                    return s.fail(word_start, "'{t}' needs an expression", .{word});
                }
                if (try s.parse(buffer, base, line.end)) |tree| {
                    block.text = .{ .tree = tree, .base = base, .node = tree.nodeData(.root).node };
                } else {
                    block.malformed = true;
                }
            },
            .ignore => block.ignore = try s.ignore(line, word_start, pos, target) orelse return,
        }
        if (!try s.placed(word, target, s.at_top)) {
            if (block.malformed) return;
            return switch (word) {
                .check => s.fail(word_start, "'check' must be at the top of a file or before a function", .{}),
                .trusted, .ensures, .law, .lemma, .spec => s.fail(word_start, "'{t}' must come before a function", .{word}),
                .decreases => s.fail(word_start, "'decreases' must come before a function or a loop", .{}),
                .invariant => if (try s.unreadStruct(target)) |why|
                    s.fail(word_start, "zct reads no rule there: {s}", .{why})
                else
                    s.fail(word_start, "'invariant' must come before a loop or a struct", .{}),
                .ignore => s.fail(word_start, "'ignore' must come before a statement", .{}),
            };
        }
        if (word == .invariant and block.capture == null and !s.isLoop(target)) {
            return s.fail(word_start, "the rule of a struct needs a name for the value, as in '//@ invariant |s| s.len <= s.buf.len'", .{});
        }
        block.file_wide = word == .check and s.at_top;
        try s.blocks.append(s.arena, block);
    }

    /// Reads the rule and the reason after the `ignore` at `word_start`, from
    /// `pos` on. Reports an error and returns null if zct cannot use them.
    fn ignore(s: *Scanner, line: Line, word_start: usize, pos: usize, target: Ast.TokenIndex) Allocator.Error!?Ignore {
        const text = s.tree.source;
        const base = line.comment;
        const buffer = try blank(s.arena, text, base, line.end, &.{.{ .comment = pos, .text = pos, .end = line.end }}, "");
        var tokenizer: std.zig.Tokenizer = .init(buffer);
        tokenizer.index = pos - base;
        const example = "as in '//@ ignore borrow \"why it is safe\"'";
        const name = tokenizer.next();
        if (name.tag != .identifier) {
            try s.fail(word_start, "'ignore' needs a rule and a reason, " ++ example, .{});
            return null;
        }
        const name_text = buffer[name.loc.start..name.loc.end];
        const rule = std.meta.stringToEnum(Rule, name_text) orelse {
            try s.fail(base + name.loc.start, "cannot ignore '{s}': 'borrow' is the only rule that can be ignored", .{name_text});
            return null;
        };
        const reason = tokenizer.next();
        const quoted = buffer[reason.loc.start..reason.loc.end];
        if (reason.tag == .invalid) {
            try s.fail(base + reason.loc.start, "the reason must be a Zig string, " ++ example, .{});
            return null;
        }
        const value = if (reason.tag == .string_literal) std.zig.string_literal.parseAlloc(s.arena, quoted) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLiteral => {
                try s.fail(base + reason.loc.start, "the reason must be a Zig string, " ++ example, .{});
                return null;
            },
        } else "";
        if (std.mem.trim(u8, value, &std.ascii.whitespace).len == 0) {
            try s.fail(word_start, "'ignore {t}' needs a reason, " ++ example, .{rule});
            return null;
        }
        const after = tokenizer.next();
        if (after.tag != .eof) {
            try s.fail(base + after.loc.start, "'ignore' takes nothing after the reason", .{});
            return null;
        }
        return .{ .rule = rule, .reason = quoted[1 .. quoted.len - 1], .last = try s.covered(target) };
    }

    /// The last token that an `ignore` before `target` covers.
    fn covered(s: *Scanner, target: Ast.TokenIndex) Allocator.Error!?Ast.TokenIndex {
        const tree = s.tree;
        if (!try s.isStatement(target)) return null;
        const statement = s.statements.?.get(target).?.unwrap() orelse return null;
        // A `switch` counts as a block, as its prongs are code of their own.
        var end = tree.lastToken(statement) + 1;
        for (0..tree.nodes.len) |i| {
            const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
            const start = switch (tree.nodeTag(node)) {
                .block_two, .block_two_semicolon, .block, .block_semicolon => tree.firstToken(node),
                .@"switch", .switch_comma => tree.lastToken(tree.fullSwitch(node).?.ast.condition) + 2,
                else => continue,
            };
            if (start >= target) end = @min(end, start);
        }
        return if (end == target) null else end - 1;
    }

    /// Makes the pending ghost lines, which come before `target`, a block.
    fn flushGhost(s: *Scanner, target: Ast.TokenIndex) Allocator.Error!void {
        const lines = s.ghost.items;
        if (lines.len == 0) return;
        defer s.ghost = .empty;
        const text = s.tree.source;
        const first_text = for (lines) |line| {
            const rest = std.mem.trimStart(u8, text[line.text..line.end], " ");
            if (rest.len > 0) break line.end - rest.len;
        } else return; // Only blank `//@` lines.
        const last = lines[lines.len - 1];
        const base = lines[0].comment;
        // The lines become the statements of a block expression.
        const buffer = try blank(s.arena, text, base, last.end, lines, "\n}");
        buffer[0] = '{';
        var block: Block = .{ .word = null, .start = lines[0].comment, .token = target };
        if (try s.parse(buffer, base, last.end)) |tree| {
            block.text = .{ .tree = tree, .base = base, .node = tree.nodeData(.root).node };
        } else {
            block.malformed = true;
        }
        if (!try s.isStatement(target)) {
            if (block.malformed) return;
            return s.fail(first_text, "ghost code must be where a statement can go", .{});
        }
        try s.blocks.append(s.arena, block);
    }

    /// Parses `buffer` as one expression; on a parse error, reports it and
    /// returns null. Byte `i` of `buffer` is byte `base + i` of the file, up
    /// to byte `end`.
    fn parse(s: *Scanner, buffer: [:0]const u8, base: usize, end: usize) Allocator.Error!?Ast {
        const tree = try Ast.parse(s.arena, buffer, .{ .mode = .zon });
        if (tree.errors.len == 0) return tree;
        try source.appendParseError(s.arena, tree, base, end - base, s.messages);
        return null;
    }

    fn placed(s: *Scanner, word: Word, target: Ast.TokenIndex, at_top: bool) Allocator.Error!bool {
        return switch (word) {
            .check => at_top or s.isFunction(target),
            .trusted, .ensures, .law, .lemma, .spec => s.isFunction(target),
            .decreases => s.isFunction(target) or s.isLoop(target),
            .invariant => s.isLoop(target) or structAt(s.tree, target) != null and !try s.inFunction(target),
            .ignore => s.isStatement(target),
        };
    }

    fn isFunction(s: *Scanner, token: Ast.TokenIndex) bool {
        var t = token;
        while (true) : (t += 1) switch (s.tree.tokenTag(t)) {
            .keyword_pub, .keyword_export, .keyword_extern, .string_literal, .keyword_inline, .keyword_noinline => {},
            .keyword_fn => return true,
            else => return false,
        };
    }

    fn isLoop(s: *Scanner, token: Ast.TokenIndex) bool {
        var t = token;
        if (s.tree.tokenTag(t) == .identifier and s.tree.tokenTag(t + 1) == .colon) t += 2;
        if (s.tree.tokenTag(t) == .keyword_inline) t += 1;
        return s.tree.tokenTag(t) == .keyword_while or s.tree.tokenTag(t) == .keyword_for;
    }

    /// Why zct reads no rule of the type declared at `target`, or null if
    /// none is. Provisional name.
    fn unreadStruct(s: *Scanner, target: Ast.TokenIndex) Allocator.Error!?[]const u8 {
        const tree = s.tree;
        if (tree.tokenTag(target) != .keyword_return and structAt(tree, target) != null) return "the struct is declared in a function";
        var t = target;
        while (true) : (t += 1) switch (tree.tokenTag(t)) {
            .keyword_pub, .keyword_const, .keyword_var, .identifier, .equal, .keyword_return, .keyword_extern, .keyword_packed => {},
            .keyword_struct => return "only a struct that a 'const' names can have a rule",
            .keyword_enum, .keyword_union, .keyword_opaque => return "only a struct can have a rule",
            else => return null,
        };
    }

    fn inFunction(s: *Scanner, token: Ast.TokenIndex) Allocator.Error!bool {
        return functionAround(s.tree, token) != null;
    }

    fn isStatement(s: *Scanner, token: Ast.TokenIndex) Allocator.Error!bool {
        if (s.statements == null) {
            var set: std.AutoHashMapUnmanaged(Ast.TokenIndex, Ast.Node.OptionalIndex) = .empty;
            var buffer: [2]Ast.Node.Index = undefined;
            for (0..s.tree.nodes.len) |i| {
                const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
                const statements = s.tree.blockStatements(&buffer, node) orelse continue;
                for (statements) |statement| try set.put(s.arena, s.tree.firstToken(statement), statement.toOptional());
                try set.put(s.arena, s.tree.lastToken(node), .none);
            }
            s.statements = set;
        }
        return s.statements.?.contains(token);
    }

    fn fail(s: *Scanner, offset: usize, comptime format: []const u8, args: anytype) Allocator.Error!void {
        const text = try std.fmt.allocPrint(s.arena, format, args);
        try s.messages.append(s.arena, .{ .kind = .@"error", .offset = offset, .text = text });
    }
};

fn isIdentifierByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

fn onOwnLine(text: []const u8, comment: usize) bool {
    var i = comment;
    while (i > 0 and (text[i - 1] == ' ' or text[i - 1] == '\t')) i -= 1;
    return i == 0 or text[i - 1] == '\n';
}

/// Whether `line` is on the line right after `previous`. Both are in one
/// gap between tokens, so only indentation can come between them.
fn adjacent(text: []const u8, previous: Line, line: Line) bool {
    return std.mem.count(u8, text[previous.end..line.comment], "\n") == 1;
}

/// A copy of the file's bytes from `base` to `end` in which only the text of
/// `lines` and the newlines are kept, followed by `suffix`.
fn blank(arena: Allocator, text: []const u8, base: usize, end: usize, lines: []const Line, suffix: []const u8) Allocator.Error![:0]u8 {
    const buffer = try arena.allocSentinel(u8, end - base + suffix.len, 0);
    for (buffer[0 .. end - base], text[base..end]) |*byte, original| byte.* = if (original == '\n') '\n' else ' ';
    for (lines) |line| @memcpy(buffer[line.text - base .. line.end - base], text[line.text..line.end]);
    @memcpy(buffer[end - base ..], suffix);
    return buffer;
}

const testing = std.testing;

const Scanned = struct {
    arena: std.heap.ArenaAllocator,
    tree: Ast,
    blocks: []const Block,
    messages: []const Message,

    fn init(text: [:0]const u8) !Scanned {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        errdefer arena.deinit();
        const tree = try Ast.parse(arena.allocator(), text, .{});
        try testing.expectEqual(0, tree.errors.len);
        var messages: std.ArrayList(Message) = .empty;
        const blocks = try scan(arena.allocator(), tree, &messages);
        return .{ .arena = arena, .tree = tree, .blocks = blocks, .messages = messages.items };
    }

    fn deinit(scanned: *Scanned) void {
        scanned.arena.deinit();
    }
};

test "a word's capture and expression are read as Zig" {
    var scanned = try Scanned.init(
        \\//@ ensures |r| r <= xs.len
        \\fn count(xs: []const u8) usize {
        \\    return xs.len;
        \\}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(1, scanned.blocks.len);
    const block = scanned.blocks[0];
    try testing.expectEqual(Word.ensures, block.word.?);
    try testing.expectEqualStrings("r", block.capture.?);
    const text = block.text.?;
    try testing.expectEqual(Ast.Node.Tag.less_or_equal, text.tree.nodeTag(text.node));
    try testing.expectEqualStrings("r <= xs.len", text.tree.getNodeSource(text.node));
    // The expression's offsets are the file's.
    try testing.expectEqual(16, text.base + text.tree.tokenStart(text.tree.firstToken(text.node)));
}

test "a capture is optional" {
    var scanned = try Scanned.init(
        \\fn sum(xs: []const u8) void {
        \\    //@ invariant xs.len >= 0
        \\    for (xs) |_| {}
        \\}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(null, scanned.blocks[0].capture);
    try testing.expectEqualStrings("xs.len >= 0", scanned.blocks[0].text.?.tree.getNodeSource(scanned.blocks[0].text.?.node));
}

test "blocks before and after a doc comment annotate the function" {
    var scanned = try Scanned.init(
        \\//@ check
        \\const a = 1;
        \\//@ trusted
        \\/// Doc.
        \\//@ decreases 0
        \\pub fn f() void {}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(3, scanned.blocks.len);
    try testing.expectEqual(@as(Ast.TokenIndex, 0), scanned.blocks[0].token);
    try testing.expectEqual(scanned.blocks[1].token, scanned.blocks[2].token);
    try testing.expectEqual(.keyword_pub, scanned.tree.tokenTag(scanned.blocks[1].token));
}

test "a block before a file's doc comment annotates what follows it" {
    var scanned = try Scanned.init(
        \\//@ trusted
        \\//! Doc.
        \\fn f() void {}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(.keyword_fn, scanned.tree.tokenTag(scanned.blocks[0].token));
}

test "consecutive ghost lines form one block of statements" {
    var scanned = try Scanned.init(
        \\fn f(x: u8) void {
        \\    //@ const y = x;
        \\    //@ if (y < 10) {
        \\    //@     assert(y < 11);
        \\    //@ }
        \\
        \\    //@ assert(x == x);
        \\    _ = x;
        \\}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(2, scanned.blocks.len);
    var buffer: [2]Ast.Node.Index = undefined;
    const first = scanned.blocks[0].text.?;
    try testing.expectEqual(2, first.tree.blockStatements(&buffer, first.node).?.len);
    const second = scanned.blocks[1].text.?;
    try testing.expectEqual(1, second.tree.blockStatements(&buffer, second.node).?.len);
    try testing.expectEqualStrings("_", scanned.tree.tokenSlice(scanned.blocks[1].token));
}

test "a function named like a word is called as @\"check\" in ghost code" {
    var scanned = try Scanned.init(
        \\fn f(x: u8) void {
        \\    //@ @"check"(x);
        \\    _ = x;
        \\}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(null, scanned.blocks[0].word);
}

test "a ghost line that starts with a longer name is ghost code" {
    var scanned = try Scanned.init(
        \\fn f(x: u8) void {
        \\    //@ checkSorted(x);
        \\    //@ law2(x);
        \\    //@ spec_(x);
        \\    _ = x;
        \\}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(1, scanned.blocks.len);
    try testing.expectEqual(null, scanned.blocks[0].word);
}

test "blocks come in source order" {
    var scanned = try Scanned.init(
        \\fn f(xs: []const u8) void {
        \\    //@ assert(xs.len >= 0);
        \\    //@ invariant true
        \\    for (xs) |_| {}
        \\}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(null, scanned.blocks[0].word);
    try testing.expectEqual(Word.invariant, scanned.blocks[1].word.?);
}

test "tabs may indent an annotation" {
    var scanned = try Scanned.init("\t//@ check\nfn f() u8 {\n\t//@ assert(true);\n\treturn 1;\n}\n");
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(2, scanned.blocks.len);
}

test "an error about a word points at the word after any spaces" {
    var scanned = try Scanned.init(
        \\//@   invariant true
        \\fn f() void {}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(1, scanned.messages.len);
    try testing.expectEqual(6, scanned.messages[0].offset);
}

test "a loop may have a label and be inline" {
    var scanned = try Scanned.init(
        \\fn f(xs: []const u8) void {
        \\    //@ invariant true
        \\    outer: while (true) break :outer;
        \\    //@ invariant true
        \\    inline for (.{ 1, 2 }) |_| {}
        \\    //@ invariant true
        \\    blk: inline for (xs) |_| break :blk;
        \\}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(3, scanned.blocks.len);
}

test "a file with CRLF line ends reads as one with LF" {
    var scanned = try Scanned.init("//@ check\r\nconst a = 1;\r\n//@ ensures |r| r == 1\r\nfn f() u8 {\r\n    //@ if (a == 1) {\r\n    //@ }\r\n    return 1;\r\n}\r\n");
    defer scanned.deinit();
    try testing.expectEqual(0, scanned.messages.len);
    try testing.expectEqual(3, scanned.blocks.len);
    try testing.expectEqualStrings("r == 1", scanned.blocks[1].text.?.tree.getNodeSource(scanned.blocks[1].text.?.node));
}

test "a malformed block is kept and marked" {
    var scanned = try Scanned.init(
        \\//@ ensures |r| r <=
        \\fn f() void {}
        \\
    );
    defer scanned.deinit();
    try testing.expectEqual(1, scanned.messages.len);
    try testing.expect(scanned.blocks[0].malformed);
    try testing.expectEqual(null, scanned.blocks[0].text);
}
