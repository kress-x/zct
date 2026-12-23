//! The laws digest (laws-digest spec, design D9): a hash of everything in a
//! run that states what the code must do, so that a check fails when an
//! agent weakens a law or a contract instead of fixing the code.
//! Provisional name.
//!
//! It covers each `//@ check`, each law and spec function, the contract of
//! each `pub` or `export` function that zct checks, that of each `trusted`
//! one, the rule of each struct, and each `//@ ignore` with the code it
//! covers. The hash is of the tokens, so neither `zig fmt` nor a comment
//! changes it, and `zct laws` prints the source of the same tokens.
//! A constant or a function that a covered item names is not covered.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const Blake3 = std.crypto.hash.Blake3;
const annotations = @import("annotations.zig");
const totality = @import("totality.zig");
const translate = @import("translate.zig");

/// The digest in hexadecimal.
pub const Hex = [2 * Blake3.digest_length]u8;

/// A file of the run: the index of its unit, and its path from the common
/// root of the paths that zct was given. Provisional name.
pub const File = struct { path: []const u8, unit: u32 };

/// The digest of `files`, in whatever order they are, with what it covers
/// appended to `text` as `zct laws` prints it.
pub fn compute(gpa: Allocator, arena: Allocator, units: *translate.Units, files: []const File, text: *std.ArrayList(u8)) Allocator.Error!Hex {
    const sorted = try arena.dupe(File, files);
    std.mem.sort(File, sorted, {}, struct {
        fn less(_: void, a: File, b: File) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.less);
    var hash: Blake3 = .init(.{});
    for (sorted) |file| {
        const unit = units.list.items[file.unit];
        var writer: Writer = .{ .arena = arena, .hash = &hash, .text = text, .path = file.path, .tree = unit.tree, .unit = unit };
        try writer.file(try translate.statedBy(gpa, arena, units, file.unit));
    }
    var digest: [Blake3.digest_length]u8 = undefined;
    hash.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

/// The digest that `text` holds: 64 hexadecimal digits, alone or as in the
/// last line that `zct laws` prints.
pub fn parse(text: []const u8) ?Hex {
    var rest = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.startsWith(u8, rest, label)) rest = rest[label.len..];
    if (rest.len != @typeInfo(Hex).array.len) return null;
    var hex: Hex = undefined;
    for (rest, &hex) |c, *to| {
        if (!std.ascii.isHex(c)) return null;
        to.* = std.ascii.toLower(c);
    }
    return hex;
}

pub const label = "laws digest ";

/// Hashes the covered items of a file and prints their source. Each line of
/// what it hashes is a word of zct or a run of tokens, and no token but the
/// quoted ones holds a space or a line break. Provisional name.
const Writer = struct {
    arena: Allocator,
    hash: *Blake3,
    text: *std.ArrayList(u8),
    path: []const u8,
    tree: Ast,
    unit: translate.Unit,
    /// Whether the file had a covered item so far.
    started: bool = false,
    /// How far the item is indented, which its text leaves out.
    margin: usize = 0,

    fn file(w: *Writer, stated: []const translate.Stated) Allocator.Error!void {
        const file_wide = annotations.fileWide(w.unit.blocks);
        if (file_wide) {
            try w.item("");
            try w.word("//@ check");
        }
        // Both are in source order.
        var next: usize = 0;
        for (stated) |s| {
            next = try w.others(next, w.tree.firstToken(s.node));
            try w.function(s, file_wide);
        }
        _ = try w.others(next, @intCast(w.tree.tokens.len));
    }

    /// Writes each `ignore` comment and each struct's rule before the token
    /// `end`, from the block `start` on, and returns the block to go on
    /// from.
    fn others(w: *Writer, start: usize, end: Ast.TokenIndex) Allocator.Error!usize {
        for (w.unit.blocks[start..], start..) |block, i| {
            if (block.token >= end) return i;
            if (block.word == .invariant) if (annotations.structAt(w.tree, block.token)) |keyword| {
                const text = block.text orelse continue;
                // A struct's lines are one item.
                if (i == 0 or w.unit.blocks[i - 1].token != block.token) {
                    try w.item(try w.around(block.token));
                    w.margin = w.indent(block.token);
                }
                const before = try std.fmt.allocPrint(w.arena, "//@ invariant |{s}| ", .{block.capture.?});
                try w.tokens(before, text.tree, text.tree.firstToken(text.node), text.tree.lastToken(text.node), "\n");
                const last = i + 1 == w.unit.blocks.len or w.unit.blocks[i + 1].token != block.token;
                if (last) try w.tokens("", w.tree, block.token, keyword, "\n");
                continue;
            };
            const ignore = block.ignore orelse continue;
            var container = try w.around(block.token);
            if (annotations.functionAround(w.tree, block.token)) |node| {
                var buffer: [1]Node.Index = undefined;
                const name = if (w.tree.fullFnProto(&buffer, node).?.name_token) |token| w.tree.tokenSlice(token) else "_";
                const outer = try w.around(w.tree.firstToken(node));
                container = if (outer.len > 0) try std.fmt.allocPrint(w.arena, "{s}.{s}", .{ outer, name }) else name;
            }
            try w.item(container);
            try w.word(try std.fmt.allocPrint(w.arena, "//@ ignore {t} \"{s}\"", .{ ignore.rule, ignore.reason }));
            w.margin = w.indent(block.token);
            if (ignore.last) |last| try w.tokens("", w.tree, block.token, last, "\n");
        }
        return w.unit.blocks.len;
    }

    fn function(w: *Writer, s: translate.Stated, file_wide: bool) Allocator.Error!void {
        const tree = w.tree;
        const status = annotations.status(tree, w.unit.blocks, file_wide, s.node);
        if (status != .checked and status != .trusted) return;
        const kind = totality.kindOf(tree, w.unit.blocks, s.node);
        if (kind == .lemma and status == .checked) return;
        const first = tree.firstToken(s.node);
        const marked = for (w.unit.blocks) |block| {
            if (block.token == first and block.word == .check and !block.file_wide) break true;
        } else false;
        var buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, s.node).?;
        const public = proto.visib_token != null or
            if (proto.extern_export_inline_token) |token| tree.tokenTag(token) == .keyword_export else false;
        const whole = kind == .law or kind == .spec;
        const stating = whole or public or status == .trusted;
        if (!marked and !stating) return;

        try w.item(try w.around(first));
        w.margin = w.indent(first);
        if (marked) try w.word("//@ check");
        if (status == .trusted) try w.word("//@ trusted");
        if (kind != .code) try w.word(try std.fmt.allocPrint(w.arena, "//@ {t}", .{kind}));
        if (!stating) return w.word(try std.fmt.allocPrint(w.arena, "fn {s}", .{tree.tokenSlice(proto.name_token.?)}));
        for (s.contract.post) |ensures| {
            const e = ensures.expr;
            const start = if (ensures.capture) |name| try std.fmt.allocPrint(w.arena, "//@ ensures |{s}| ", .{name}) else "//@ ensures ";
            try w.tokens(start, e.tree, e.tree.firstToken(e.node), e.tree.lastToken(e.node), "\n");
        }
        if (whole) return w.body(s);
        const last = if (tree.nodeTag(s.node) == .fn_decl) tree.firstToken(tree.nodeData(s.node).node_and_node[1]) - 1 else tree.lastToken(s.node);
        const pre = s.contract.pre;
        try w.tokens("", tree, first, last, if (pre.len > 0) " {\n" else "\n");
        for (pre) |e| try w.condition(e);
        if (pre.len > 0) try w.text.appendSlice(w.arena, "}\n");
    }

    /// Writes the law or spec function `s` without its ghost code. Which
    /// asserts of a law are hypotheses depends on the ghost code between
    /// them, so a line in the law says where its claims start.
    fn body(w: *Writer, s: translate.Stated) Allocator.Error!void {
        const tree = w.tree;
        const first = tree.firstToken(s.node);
        const last = tree.lastToken(s.node);
        if (tree.nodeTag(s.node) != .fn_decl) return w.tokens("", tree, first, last, "\n");
        for (s.contract.pre) |e| {
            if (e.tree.source.ptr != tree.source.ptr) try w.condition(e);
        }
        var buffer: [2]Node.Index = undefined;
        const statements = tree.blockStatements(&buffer, tree.nodeData(s.node).node_and_node[1]).?;
        const claims = s.hypotheses orelse statements.len;
        if (claims == statements.len) return w.tokens("", tree, first, last, "\n");
        const claim = tree.firstToken(statements[claims]);
        try w.tokens("", tree, first, claim - 1, "\n");
        try w.word("    // claims:");
        try w.tokens("    ", tree, claim, last, "\n");
    }

    /// Writes the condition `e` of a precondition as the `assert` it is in.
    fn condition(w: *Writer, e: translate.Expr) Allocator.Error!void {
        const ghost = e.tree.source.ptr != w.tree.source.ptr;
        try w.tokens(if (ghost) "    //@ assert(" else "    assert(", e.tree, e.tree.firstToken(e.node), e.tree.lastToken(e.node), ");\n");
    }

    /// Starts an item, which is in the container `container` of the file if
    /// that is not empty.
    fn item(w: *Writer, container: []const u8) Allocator.Error!void {
        if (!w.started) {
            w.started = true;
            try w.word(try std.fmt.allocPrint(w.arena, "// {s}", .{w.path}));
        }
        try w.text.append(w.arena, '\n');
        if (container.len > 0) try w.word(try std.fmt.allocPrint(w.arena, "// in {s}", .{container}));
    }

    /// Writes a line of zct's own.
    fn word(w: *Writer, line: []const u8) Allocator.Error!void {
        w.hash.update(line);
        w.hash.update("\n");
        try w.text.appendSlice(w.arena, line);
        try w.text.append(w.arena, '\n');
    }

    /// Writes the tokens `first` to `last` of `tree` between `before` and
    /// `after`, without comments, doc comments included. The comma that `zig
    /// fmt` puts before a closing bracket, or removes, is not hashed.
    fn tokens(w: *Writer, before: []const u8, tree: Ast, first: Ast.TokenIndex, last: Ast.TokenIndex, after: []const u8) Allocator.Error!void {
        w.hash.update(std.mem.trimStart(u8, before, " "));
        try w.text.appendSlice(w.arena, before);
        var end: ?usize = null;
        for (first..last + 1) |i| {
            const token: Ast.TokenIndex = @intCast(i);
            if (tree.tokenTag(token) == .doc_comment) continue;
            const start = tree.tokenStart(token);
            const slice = std.mem.trimEnd(u8, tree.tokenSlice(token), "\r\n");
            if (end) |e| {
                const gap = tree.source[e..start];
                if (std.mem.lastIndexOfScalar(u8, gap, '\n')) |line| {
                    const spaces = gap[line + 1 ..];
                    try w.text.append(w.arena, '\n');
                    try w.text.appendSlice(w.arena, spaces[@min(w.margin, spaces.len)..]);
                } else try w.text.appendSlice(w.arena, gap);
            }
            end = start + slice.len;
            try w.text.appendSlice(w.arena, slice);
            if (tree.tokenTag(token) == .comma) switch (tree.tokenTag(token + 1)) {
                .r_paren, .r_brace, .r_bracket => continue,
                else => {},
            };
            w.hash.update(slice);
            w.hash.update(" ");
        }
        w.hash.update("\n");
        try w.text.appendSlice(w.arena, after);
    }

    /// How many spaces come before `token` on its line, or 0 if code does.
    fn indent(w: *Writer, token: Ast.TokenIndex) usize {
        const start = w.tree.tokenStart(token);
        const line = if (std.mem.lastIndexOfScalar(u8, w.tree.source[0..start], '\n')) |i| i + 1 else 0;
        const before = w.tree.source[line..start];
        return if (std.mem.trim(u8, before, " ").len == 0) before.len else 0;
    }

    /// The names of the containers around `token`, joined by `.`: each is
    /// that of the declaration it is the value of, or of the function that
    /// returns it, or `_`.
    fn around(w: *Writer, token: Ast.TokenIndex) Allocator.Error![]const u8 {
        const tree = w.tree;
        var names: std.ArrayList(u8) = .empty;
        var starts: std.ArrayList(Ast.TokenIndex) = .empty;
        for (w.unit.containers) |c| {
            if (c.node == .root) continue;
            const first = tree.firstToken(c.node);
            if (first < token and token < tree.lastToken(c.node)) try starts.append(w.arena, first);
        }
        std.mem.sort(Ast.TokenIndex, starts.items, {}, std.sort.asc(Ast.TokenIndex));
        for (starts.items) |start| {
            if (names.items.len > 0) try names.append(w.arena, '.');
            var name: []const u8 = "_";
            if (start >= 2 and tree.tokenTag(start - 1) == .equal and tree.tokenTag(start - 2) == .identifier) {
                name = tree.tokenSlice(start - 2);
            } else if (start >= 1 and tree.tokenTag(start - 1) == .keyword_return) {
                var t = start - 1;
                while (t > 0 and tree.tokenTag(t) != .keyword_fn) t -= 1;
                if (tree.tokenTag(t + 1) == .identifier) name = tree.tokenSlice(t + 1);
            }
            try names.appendSlice(w.arena, name);
        }
        return names.items;
    }
};
