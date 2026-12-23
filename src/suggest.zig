//! Proposes preconditions for the claims that zct cannot prove
//! (rule-suggestions spec): guesses them from the claim, and keeps one that
//! proves it when the function is checked again. Provisional name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const translate = @import("translate.zig");
const Escalation = @import("escalation.zig").Escalation;
const Message = @import("source.zig").Message;
const Again = translate.Again;
const FunctionAt = translate.FunctionAt;
const Found = translate.Found;

/// The most guesses for one claim.
const max_guesses = 8;
/// The most calls that a suggestion names.
const max_calls = 3;

/// What `suggest` finds. Provisional name.
pub const Suggestions = struct {
    /// Each suggestion and its notes, by unit, in the order of the file.
    messages: []const std.ArrayList(Message),
    count: usize,
    /// How many errors they remove.
    removed: usize,
};

/// Suggests preconditions for the functions of `files`, which `checkFiles`
/// has checked. The messages are allocated from `arena`. `gpa` and `arena`
/// must be safe to use from several threads.
pub fn suggest(gpa: Allocator, arena: Allocator, units: *translate.Units, files: []const translate.Checked, escalation: Escalation) Allocator.Error!Suggestions {
    const again: Again = try .init(gpa, arena, units, files, escalation.jobs);
    defer again.deinit();
    var run: Run = .{ .gpa = gpa, .arena = arena, .again = again };
    for (files) |file| {
        try run.first.append(arena, @intCast(run.functions.items.len));
        for (again.functions(file.unit), 0..) |f, i| {
            try run.functions.append(arena, .{ .at = .{ .unit = file.unit, .function = @intCast(i) }, .code = f.status == .checked and f.kind == .code });
        }
    }
    try escalation.run(&run, run.functions.items.len);
    for (run.functions.items, 0..) |f, i| for (f.found.calls.items) |callee| {
        const callers = &run.functions.items[run.indexOf(callee)].callers;
        if (std.mem.indexOfScalar(u32, callers.items, @intCast(i)) == null) try callers.append(arena, @intCast(i));
    };
    run.guessing = true;
    try escalation.run(&run, run.functions.items.len);

    const messages = try arena.alloc(std.ArrayList(Message), files.len);
    @memset(messages, .empty);
    var all: Suggestions = .{ .messages = messages, .count = 0, .removed = 0 };
    for (run.functions.items) |f| {
        for (f.suggestions.items) |s| {
            const list = for (files, messages) |file, *list| {
                if (file.unit == f.at.unit) break list;
            } else unreachable;
            try list.append(arena, .{ .kind = .suggestion, .offset = try again.start(arena, f.at), .text = try std.fmt.allocPrint(arena, "{s}({s});", .{ again.assertName(f.at), s.condition }) });
            for (s.removes) |e| try list.append(arena, .{ .kind = .note, .offset = e.offset, .text = try std.fmt.allocPrint(arena, "it removes the error '{s}'", .{e.text}) });
            if (s.fails_first) try list.append(arena, .{ .kind = .note, .offset = s.removes[s.removes.len - 1].offset, .text = "a call that returns an error before this does not need it" });
            for (s.calls[0..@min(s.calls.len, max_calls)]) |c| {
                try list.append(arena, .{ .kind = .note, .offset = c.offset, .unit = c.unit, .text = try std.fmt.allocPrint(arena, "but this call would then fail: {s}", .{c.text}) });
            }
            if (s.calls.len > max_calls) {
                const others = s.calls.len - max_calls;
                try list.append(arena, .{ .kind = .note, .offset = list.items[list.items.len - 1].offset, .unit = list.items[list.items.len - 1].unit, .text = try std.fmt.allocPrint(arena, "and {d} other call{s}", .{ others, if (others == 1) "" else "s" }) });
            }
            all.count += 1;
            all.removed += s.removes.len;
        }
    }
    return all;
}

const Failure = struct { unit: u32, offset: usize, text: []const u8 };

const Suggestion = struct {
    condition: []const u8,
    removes: []const translate.Finding,
    /// The calls that would then have to prove it, and cannot.
    calls: []const Failure,
    /// Whether the function may return an error before it needs the
    /// condition.
    fails_first: bool,
};

const Function = struct {
    at: FunctionAt,
    /// Whether it is a checked function, and no law, lemma or spec function.
    code: bool,
    found: Found = .{},
    /// The functions that call it, by index in `Run.functions`.
    callers: std.ArrayList(u32) = .empty,
    suggestions: std.ArrayList(Suggestion) = .empty,
};

/// Every function of the run: first each is checked again as it is, then
/// with guesses. Provisional name.
const Run = struct {
    gpa: Allocator,
    arena: Allocator,
    again: Again,
    functions: std.ArrayList(Function) = .empty,
    /// The index in `functions` of the first function of each unit.
    first: std.ArrayList(u32) = .empty,
    guessing: bool = false,

    fn indexOf(r: *const Run, at: FunctionAt) usize {
        return r.first.items[at.unit] + at.function;
    }

    pub fn work(r: *Run, thread: usize, i: usize) Allocator.Error!void {
        const f = &r.functions.items[i];
        if (!r.guessing) {
            f.found = try r.again.check(r.arena, thread, f.at, null);
            return;
        }
        if (!f.code) return;
        var scratch: std.heap.ArenaAllocator = .init(r.gpa);
        defer scratch.deinit();
        try r.guess(scratch.allocator(), thread, f);
    }

    /// Looks for a suggestion for each error of `f`.
    fn guess(r: *Run, scratch: Allocator, thread: usize, f: *Function) Allocator.Error!void {
        const errors = f.found.errors.items;
        const done = try scratch.alloc(bool, errors.len);
        for (errors, done, 0..) |e, *d, i| d.* = has(errors[0..i], e);
        var accepted: std.ArrayList(translate.Expr) = .empty;
        for (errors, 0..) |e, i| {
            const claim = e.claim orelse continue;
            if (done[i] or claim.refuted) continue;
            var best: ?Suggestion = null;
            var best_condition: translate.Expr = undefined;
            var left: []const translate.Finding = &.{};
            const unit = r.again.units.list.items[f.at.unit];
            const decl = r.again.functions(f.at.unit)[f.at.function].node;
            const around = try escapes(scratch, unit.tree, decl, e.offset) orelse continue;
            for (try guesses(scratch, claim.solved, claim.source)) |guess_| {
                const text = try std.mem.concat(scratch, u8, &.{ around.text, guess_ });
                const condition = try r.again.condition(scratch, f.at, text) orelse continue;
                const found = try r.tried(scratch, thread, f, &.{condition}, e) orelse continue;
                if (accepted.items.len > 0) {
                    const all = try std.mem.concat(scratch, translate.Expr, &.{ accepted.items, &.{condition} });
                    if (try r.tried(scratch, thread, f, all, e) == null) continue;
                }
                if (claim.solved == null and try writes(scratch, unit.tree, decl, e.offset, guess_)) continue;
                if (claim.solved != null and !try r.needed(scratch, thread, f, text, e)) continue;
                const calls = try r.failures(scratch, thread, f, condition);
                if (best) |b| if (b.calls.len <= calls.len) continue;
                var removes: std.ArrayList(translate.Finding) = .empty;
                for (errors, done) |other, d| if (!d and !has(found.errors.items, other)) try removes.append(r.arena, other);
                best = .{ .condition = try r.arena.dupe(u8, text), .removes = removes.items, .calls = calls, .fails_first = around.errors };
                best_condition = condition;
                left = found.errors.items;
                if (calls.len == 0) break;
            }
            var s = best orelse continue;
            for (errors, done) |other, *d| d.* = d.* or has(s.removes, other);
            // An earlier suggestion that this one makes needless goes.
            var kept: usize = 0;
            for (f.suggestions.items, accepted.items) |earlier, condition| {
                for (earlier.removes) |other| {
                    if (has(left, other)) break;
                } else {
                    s.removes = try std.mem.concat(r.arena, translate.Finding, &.{ earlier.removes, s.removes });
                    continue;
                }
                f.suggestions.items[kept] = earlier;
                accepted.items[kept] = condition;
                kept += 1;
            }
            f.suggestions.shrinkRetainingCapacity(kept);
            accepted.shrinkRetainingCapacity(kept);
            try f.suggestions.append(r.arena, s);
            try accepted.append(scratch, best_condition);
        }
    }

    /// What is left of the errors of `f` with `conditions`, if they prove
    /// what `e` claims, add no error, cannot trap and can be met.
    fn tried(r: *Run, scratch: Allocator, thread: usize, f: *const Function, conditions: []const translate.Expr, e: translate.Finding) Allocator.Error!?Found {
        const found = try r.again.check(scratch, thread, f.at, .{ .of = f.at, .conditions = conditions });
        if (!found.possible or found.traps or has(found.errors.items, e)) return null;
        for (found.errors.items) |other| if (!has(f.found.errors.items, other)) return null;
        return found;
    }

    /// Whether `f` needs `text`, the condition that proves what `e` claims:
    /// without it, the claim is false on each path that makes it. A
    /// condition that asks for more would stop calls that work.
    fn needed(r: *Run, scratch: Allocator, thread: usize, f: *const Function, text: []const u8, e: translate.Finding) Allocator.Error!bool {
        const denial = try r.again.condition(scratch, f.at, try std.fmt.allocPrint(scratch, "!({s})", .{text})) orelse return false;
        const found = try r.again.check(scratch, thread, f.at, .{ .of = f.at, .conditions = &.{denial} });
        var claimed: usize = 0;
        for (found.claimed.items) |c| claimed += @intFromBool(c.offset == e.offset and std.mem.eql(u8, c.source, e.claim.?.source));
        var refuted: usize = 0;
        for (found.errors.items) |other| {
            if (other.offset == e.offset and std.mem.eql(u8, other.text, e.text) and other.claim.?.refuted) refuted += 1;
        }
        return refuted > 0 and refuted == claimed;
    }

    /// The calls of `f` that cannot prove `condition`.
    fn failures(r: *Run, scratch: Allocator, thread: usize, f: *const Function, condition: translate.Expr) Allocator.Error![]const Failure {
        var out: std.ArrayList(Failure) = .empty;
        for (f.callers.items) |i| {
            const caller = &r.functions.items[i];
            const found = try r.again.check(scratch, thread, caller.at, .{ .of = f.at, .conditions = &.{condition} });
            for (found.errors.items) |e| {
                if (has(caller.found.errors.items, e)) continue;
                for (out.items) |known| {
                    if (known.unit == caller.at.unit and known.offset == e.offset) break;
                } else try out.append(r.arena, .{ .unit = caller.at.unit, .offset = e.offset, .text = try r.arena.dupe(u8, e.text) });
            }
        }
        return out.items;
    }
};

fn has(errors: []const translate.Finding, e: translate.Finding) bool {
    for (errors) |other| if (other.offset == e.offset and std.mem.eql(u8, other.text, e.text)) return true;
    return false;
}

/// When the function `decl` of `tree` does not get to the byte `at` of its
/// body, so that a claim made there can be asked for where it matters and
/// nowhere else. Provisional name.
const Escapes = struct {
    /// Each condition that leads elsewhere, followed by ` or `: `n == 0 or `
    /// after `if (n == 0) return;`.
    text: []const u8,
    /// Whether an error may, too.
    errors: bool,
};

/// Null if it depends on more than conditions that the function tests.
/// Allocated from `arena`.
fn escapes(arena: Allocator, tree: Ast, decl: Node.Index, at: usize) Allocator.Error!?Escapes {
    var found: Finder = .{ .arena = arena, .tree = tree };
    var exits: std.ArrayList(Node.Index) = .empty;
    var loops: std.ArrayList(Node.Index) = .empty;
    var errors = false;
    const body = tree.nodeData(decl).node_and_node[1];
    const first = tree.firstToken(body);
    const last = tree.lastToken(body);
    for (0..tree.nodes.len) |i| {
        const node: Node.Index = @fromBackingInt(@intCast(i));
        const main = tree.nodeMainToken(node);
        if (main < first or main > last or node == .root) continue;
        const tag = tree.nodeTag(node);
        if (!holds(tree, node, at)) {
            if (tree.tokenStart(main) > at) continue;
            switch (tag) {
                .@"return", .@"break", .@"continue" => try exits.append(arena, node),
                .@"try" => errors = true,
                .while_simple, .while_cont, .@"while", .for_simple, .@"for" => try loops.append(arena, node),
                else => {},
            }
            continue;
        }
        switch (tag) {
            .if_simple, .@"if" => {
                const full = tree.fullIf(node).?;
                if (holds(tree, full.ast.cond_expr, at)) continue;
                try found.add(main, full.ast.cond_expr, holds(tree, full.ast.then_expr, at), full.payload_token != null);
            },
            .bool_and, .bool_or => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                if (holds(tree, rhs, at)) try found.add(main, lhs, tag == .bool_and, false);
            },
            .@"orelse" => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                if (holds(tree, rhs, at)) try found.add(main, lhs, false, true);
            },
            .while_simple, .while_cont, .@"while" => {
                const full = tree.fullWhile(node).?;
                if (holds(tree, full.ast.cond_expr, at)) continue;
                if (!holds(tree, full.ast.then_expr, at)) return null;
                try found.add(main, full.ast.cond_expr, true, full.payload_token != null);
            },
            .for_simple, .@"for" => {
                const full = tree.fullFor(node).?;
                for (full.ast.inputs) |input| {
                    if (holds(tree, input, at)) break;
                } else {
                    if (!holds(tree, full.ast.then_expr, at)) return null;
                    const input = full.ast.inputs[0];
                    if (tree.nodeTag(input) == .for_range) {
                        const from, const to = tree.nodeData(input).node_and_opt_node;
                        try found.escape(main, "{s} >= {s}", .{ tree.getNodeSource(from), tree.getNodeSource(to.unwrap() orelse return null) });
                    } else try found.escape(main, "{s}.len == 0", .{tree.getNodeSource(input)});
                }
            },
            .@"switch", .switch_comma => {
                const full = tree.fullSwitch(node).?;
                if (holds(tree, full.ast.condition, at)) continue;
                const own = for (full.ast.cases) |case| {
                    if (holds(tree, case, at)) break tree.fullSwitchCase(case).?;
                } else return null;
                // The values that lead to its prong, or all others for `else`.
                const other = own.ast.values.len == 0;
                var tests: std.ArrayList(u8) = .empty;
                for (full.ast.cases) |case_| {
                    const case = tree.fullSwitchCase(case_).?;
                    if (!other and case.ast.arrow_token != own.ast.arrow_token) continue;
                    for (case.ast.values) |value| {
                        if (tree.nodeTag(value) == .switch_range) return null;
                        if (tests.items.len > 0) try tests.appendSlice(arena, if (other) " or " else " and ");
                        try tests.print(arena, "{s} {s} {s}", .{ tree.getNodeSource(full.ast.condition), if (other) "==" else "!=", tree.getNodeSource(value) });
                    }
                }
                if (tests.items.len > 0) try found.escape(main, "{s}", .{tests.items});
            },
            .@"catch" => if (!holds(tree, tree.nodeData(node).node_and_node[0], at)) return null,
            .@"defer", .@"errdefer", .fn_decl => return null,
            .block_two, .block_two_semicolon, .block, .block_semicolon => {
                var buffer: [2]Node.Index = undefined;
                for (tree.blockStatements(&buffer, node).?) |statement| {
                    if (holds(tree, statement, at) or tree.tokenStart(tree.firstToken(statement)) > at) break;
                    try found.pass(statement);
                }
            },
            else => {},
        }
    }
    exits: for (exits.items) |exit| {
        const main = tree.tokenStart(tree.nodeMainToken(exit));
        // One that only leaves a loop which the claim comes after.
        const own = tree.nodeTag(exit) != .@"return" and tree.nodeData(exit).opt_token_and_opt_node[0] == .none;
        if (own) for (loops.items) |loop| if (holds(tree, loop, main)) continue :exits;
        for (found.passed.items) |branch| if (holds(tree, branch, main)) continue :exits;
        return null;
    }
    std.mem.sort(Finder.Escape, found.out.items, {}, Finder.Escape.before);
    var text: std.ArrayList(u8) = .empty;
    for (found.out.items) |e| try text.print(arena, "{s} or ", .{e.text});
    return .{ .text = text.items, .errors = errors };
}

const Finder = struct {
    arena: Allocator,
    tree: Ast,
    out: std.ArrayList(Escape) = .empty,
    /// The code that only runs on the way to an exit in `out`.
    passed: std.ArrayList(Node.Index) = .empty,

    const Escape = struct {
        token: Ast.TokenIndex,
        text: []const u8,

        fn before(_: void, a: Escape, b: Escape) bool {
            return a.token < b.token;
        }
    };

    fn escape(f: *Finder, token: Ast.TokenIndex, comptime format: []const u8, args: anytype) Allocator.Error!void {
        try f.out.append(f.arena, .{ .token = token, .text = try std.fmt.allocPrint(f.arena, format, args) });
    }

    /// The code at `token` leads to the claim only if `cond` is `wanted`,
    /// or, if `optional`, only if it is null or not.
    fn add(f: *Finder, token: Ast.TokenIndex, cond: Node.Index, wanted: bool, optional: bool) Allocator.Error!void {
        const text = f.tree.getNodeSource(cond);
        if (optional) return f.escape(token, "{s} {s} null", .{ text, if (wanted) "==" else "!=" });
        return f.escape(token, "{s}", .{if (wanted) try negated(f.arena, f.tree, cond) else text});
    }

    /// The claim comes after `statement`, which may leave before.
    fn pass(f: *Finder, statement: Node.Index) Allocator.Error!void {
        const tree = f.tree;
        if (tree.fullIf(statement)) |full| {
            if (full.ast.else_expr != .none or !leaves(tree, full.ast.then_expr)) return;
            try f.passed.append(f.arena, full.ast.then_expr);
            return f.add(tree.nodeMainToken(statement), full.ast.cond_expr, false, full.payload_token != null);
        }
        const init = (tree.fullVarDecl(statement) orelse return).ast.init_node.unwrap() orelse return;
        if (tree.nodeTag(init) != .@"orelse") return;
        const lhs, const rhs = tree.nodeData(init).node_and_node;
        if (!leaves(tree, rhs)) return;
        try f.passed.append(f.arena, rhs);
        return f.add(tree.nodeMainToken(init), lhs, true, true);
    }
};

/// Whether `decl` of `tree` assigns, before the byte `at`, a field that the
/// condition `text` reads.
fn writes(arena: Allocator, tree: Ast, decl: Node.Index, at: usize, text: []const u8) Allocator.Error!bool {
    const body = tree.nodeData(decl).node_and_node[1];
    for (tree.nodeMainToken(body)..tree.lastToken(body)) |i| {
        const token: Ast.TokenIndex = @intCast(i);
        if (tree.tokenStart(token) > at) break;
        if (tree.tokenTag(token) != .equal or tree.tokenTag(token - 1) != .identifier or tree.tokenTag(token - 2) != .period) continue;
        const field = try std.mem.concat(arena, u8, &.{ ".", tree.tokenSlice(token - 1) });
        if (std.mem.indexOf(u8, text, field) != null) return true;
    }
    return false;
}

/// Whether the byte `at` is in `node`.
fn holds(tree: Ast, node: Node.Index, at: usize) bool {
    const last = tree.lastToken(node);
    return tree.tokenStart(tree.firstToken(node)) <= at and at < tree.tokenStart(last) + tree.tokenSlice(last).len;
}

/// Whether the code `node` ends with a `return`, a `break` or a `continue`.
fn leaves(tree: Ast, node: Node.Index) bool {
    var buffer: [2]Node.Index = undefined;
    const last = if (tree.blockStatements(&buffer, node)) |statements| last: {
        if (statements.len == 0) return false;
        break :last statements[statements.len - 1];
    } else node;
    return switch (tree.nodeTag(last)) {
        .@"return", .@"break", .@"continue" => true,
        else => false,
    };
}

/// The opposite of the condition `node`.
fn negated(arena: Allocator, tree: Ast, node: Node.Index) Allocator.Error![]const u8 {
    const opposite: []const u8 = switch (tree.nodeTag(node)) {
        .less_than => ">=",
        .less_or_equal => ">",
        .greater_than => "<=",
        .greater_or_equal => "<",
        .equal_equal => "!=",
        .bang_equal => "==",
        .bool_not => return tree.getNodeSource(tree.nodeData(node).node),
        .bool_and, .bool_or => return std.fmt.allocPrint(arena, "!({s})", .{tree.getNodeSource(node)}),
        else => return std.fmt.allocPrint(arena, "!{s}", .{tree.getNodeSource(node)}),
    };
    const lhs, const rhs = tree.nodeData(node).node_and_node;
    return std.fmt.allocPrint(arena, "{s} {s} {s}", .{ tree.getNodeSource(lhs), opposite, tree.getNodeSource(rhs) });
}

/// Conditions that may prove a claim, the most useful first, once each:
/// `solved`, the claim with its locals replaced, in forms that do not
/// overflow, and `source`, the claim as the code words it. Allocated from
/// `arena`. Provisional name.
pub fn guesses(arena: Allocator, solved: ?[]const u8, source: []const u8) Allocator.Error![]const []const u8 {
    var g: Guesses = .{ .arena = arena };
    for ([_]?[]const u8{ solved, source }) |text_| {
        const text = text_ orelse continue;
        const tree = try Ast.parse(arena, try std.fmt.allocPrintSentinel(arena, "const _ = {s};", .{text}, 0), .{});
        if (tree.errors.len > 0) continue;
        g.tree = tree;
        const node = tree.fullVarDecl(tree.rootDecls()[0]).?.ast.init_node.unwrap().?;
        try g.forms(node);
        try g.add("{s}", .{text});
    }
    return g.out.items[0..@min(g.out.items.len, max_guesses)];
}

/// A part of a sum: `text`, `times` times.
const Part = struct { text: []const u8, times: i128 };

const Guesses = struct {
    arena: Allocator,
    tree: Ast = undefined,
    out: std.ArrayList([]const u8) = .empty,

    fn add(g: *Guesses, comptime format: []const u8, args: anytype) Allocator.Error!void {
        // Zig reads a field through a pointer without the `.*`.
        const text = try std.mem.replaceOwned(u8, g.arena, try std.fmt.allocPrint(g.arena, format, args), ".*.", ".");
        for (g.out.items) |other| if (std.mem.eql(u8, other, text)) return;
        try g.out.append(g.arena, text);
    }

    /// Adds the forms of the comparison `node` that do not trap: `x <= n - y`
    /// for `x + y <= n`, for example.
    fn forms(g: *Guesses, node: Node.Index) Allocator.Error!void {
        const strict, const swapped = switch (g.tree.nodeTag(node)) {
            .less_or_equal => .{ false, false },
            .less_than => .{ true, false },
            .greater_or_equal => .{ false, true },
            .greater_than => .{ true, true },
            else => return,
        };
        const lhs, const rhs = g.tree.nodeData(node).node_and_node;
        var parts: std.ArrayList(Part) = .empty;
        // The claim is `parts + constant <= 0`.
        var constant: i128 = @intFromBool(strict);
        const sign: i128 = if (swapped) -1 else 1;
        g.sum(lhs, sign, &parts, &constant) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory;
        g.sum(rhs, -sign, &parts, &constant) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory;
        var left: std.ArrayList(Part) = .empty;
        var right: std.ArrayList(Part) = .empty;
        for (parts.items) |p| {
            if (p.times > 0) try left.append(g.arena, p);
            if (p.times < 0) try right.append(g.arena, .{ .text = p.text, .times = -p.times });
        }
        // `left <= right + bound`.
        const bound = -constant;
        const l = left.items;
        const r = right.items;
        if (l.len == 1 and l[0].times > 1) {
            if (r.len == 0) return g.add("{s} <= {d}", .{ l[0].text, @divFloor(bound, l[0].times) });
            if (r.len == 1 and r[0].times == 1 and bound == 0) return g.add("{s} <= {s} / {d}", .{ l[0].text, r[0].text, l[0].times });
            return;
        }
        for (parts.items) |p| if (@abs(p.times) > 1) return;
        const op: []const u8 = if (bound == -1) "<" else "<=";
        const simple = bound == 0 or bound == -1;
        switch (l.len) {
            0 => if (r.len == 1) {
                if (bound == -1) return g.add("{s} > 0", .{r[0].text});
                return g.add("{s} >= {d}", .{ r[0].text, -bound });
            },
            1 => switch (r.len) {
                0 => try g.add("{s} <= {d}", .{ l[0].text, bound }),
                1 => if (simple) {
                    try g.add("{s} {s} {s}", .{ l[0].text, op, r[0].text });
                } else if (bound > 0) {
                    try g.add("{s} <= {d} or {s} - {d} <= {s}", .{ l[0].text, bound, l[0].text, bound, r[0].text });
                } else {
                    try g.add("{s} <= {s} - {d}", .{ l[0].text, r[0].text, -bound });
                    try g.add("{s} >= {d} and {s} <= {s} - {d}", .{ r[0].text, -bound, l[0].text, r[0].text, -bound });
                },
                2 => if (simple) {
                    try g.add("{s} {s} {s} + {s}", .{ l[0].text, op, r[0].text, r[1].text });
                    try g.add("{s} {s} {s} or {s} - {s} {s} {s}", .{ l[0].text, op, r[0].text, l[0].text, r[0].text, op, r[1].text });
                },
                else => {},
            },
            2 => switch (r.len) {
                0 => {
                    try g.add("{s} <= {d} - {s}", .{ l[0].text, bound, l[1].text });
                    try g.add("{s} <= {d} and {s} <= {d} - {s}", .{ l[1].text, bound, l[0].text, bound, l[1].text });
                },
                1 => if (simple) {
                    try g.add("{s} {s} {s} - {s}", .{ l[0].text, op, r[0].text, l[1].text });
                    try g.add("{s} <= {s} and {s} {s} {s} - {s}", .{ l[1].text, r[0].text, l[0].text, op, r[0].text, l[1].text });
                },
                else => {},
            },
            else => {},
        }
    }

    /// Adds `times` times `node` to `parts` and `constant`.
    fn sum(g: *Guesses, node: Node.Index, times: i128, parts: *std.ArrayList(Part), constant: *i128) (Allocator.Error || error{Overflow})!void {
        const tree = g.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return g.sum(tree.nodeData(node).node_and_token[0], times, parts, constant),
            .add, .sub => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                try g.sum(lhs, times, parts, constant);
                return g.sum(rhs, if (tree.nodeTag(node) == .add) times else -times, parts, constant);
            },
            .mul => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                if (g.number(lhs)) |n| return g.sum(rhs, try std.math.mul(i128, times, n), parts, constant);
                if (g.number(rhs)) |n| return g.sum(lhs, try std.math.mul(i128, times, n), parts, constant);
            },
            else => if (g.number(node)) |n| {
                constant.* = try std.math.add(i128, constant.*, try std.math.mul(i128, times, n));
                return;
            },
        }
        const text = tree.getNodeSource(node);
        for (parts.items) |*p| if (std.mem.eql(u8, p.text, text)) {
            p.times = try std.math.add(i128, p.times, times);
            return;
        };
        try parts.append(g.arena, .{ .text = text, .times = times });
    }

    fn number(g: *const Guesses, node: Node.Index) ?i128 {
        const tree = g.tree;
        if (tree.nodeTag(node) == .negation) return -(g.number(tree.nodeData(node).node) orelse return null);
        if (tree.nodeTag(node) != .number_literal) return null;
        return std.fmt.parseInt(i128, tree.tokenSlice(tree.nodeMainToken(node)), 0) catch null;
    }
};

const testing = std.testing;

fn expectGuesses(expected: []const []const u8, solved: ?[]const u8, source: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const found = try guesses(arena.allocator(), solved, source);
    try testing.expectEqualDeep(expected, found);
}

test "a sum is compared without adding" {
    try expectGuesses(&.{ "a <= 255 - b", "b <= 255 and a <= 255 - b", "a + b <= 255" }, "a + b <= 255", "a + b <= 255");
    try expectGuesses(&.{ "i < xs.len - n", "n <= xs.len and i < xs.len - n", "i + n < xs.len" }, null, "i + n < xs.len");
    try expectGuesses(&.{ "i <= xs.len - 4", "xs.len >= 4 and i <= xs.len - 4", "i + 4 <= xs.len" }, null, "i + 4 <= xs.len");
}

test "a difference is compared without subtracting" {
    try expectGuesses(&.{ "b <= a", "a - b >= 0" }, null, "a - b >= 0");
    try expectGuesses(&.{ "xs.len > 0", "xs.len - 1 >= 0" }, null, "xs.len - 1 >= 0");
    try expectGuesses(&.{ "xs.len >= 2", "xs.len - 1 > 0" }, null, "xs.len - 1 > 0");
    try expectGuesses(&.{ "n <= xs.len", "n - 1 < xs.len" }, null, "n - 1 < xs.len");
}

test "a bound on a multiple is divided" {
    try expectGuesses(&.{ "a <= 127", "2 * a <= 255" }, null, "2 * a <= 255");
    try expectGuesses(&.{ "i <= xs.len / 4", "i * 4 <= xs.len" }, null, "i * 4 <= xs.len");
}

test "a sum of a value with itself is a multiple, and one without it says less" {
    try expectGuesses(&.{ "a <= 127", "a + a <= 255" }, null, "a + a <= 255");
    try expectGuesses(&.{ "b <= 3", "a + b <= a + 3" }, null, "a + b <= a + 3");
}

test "any other claim is guessed as it is, the one with the locals replaced first" {
    try expectGuesses(&.{"x != null"}, null, "x != null");
    try expectGuesses(&.{"u == .f"}, null, "u == .f");
    try expectGuesses(&.{ "p.len < p.max", "n < m" }, "p.len < p.max", "n < m");
    try expectGuesses(&.{"b != 0"}, "b != 0", "b != 0");
    try expectGuesses(&.{ "s.len < s.buf.len", "p.* > 0" }, "s.*.len < s.*.buf.len", "p.* > 0");
}

test "text that is no Zig expression gives no guess" {
    try expectGuesses(&.{"i < n"}, "len(?) < n", "i < n");
    try expectGuesses(&.{}, null, "this path is impossible");
}

test "a guess names only what the start of the function sees, and calls nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const annotations = @import("annotations.zig");
    const tree = try Ast.parse(arena,
        \\const limit = 8;
        \\//@ check
        \\fn f(xs: []const u8, i: usize) usize {
        \\    var j = i;
        \\    j += 1;
        \\    return j;
        \\}
        \\
    , .{});
    var messages: std.ArrayList(Message) = .empty;
    var units: translate.Units = .{ .arena = arena, .io = testing.io };
    try units.list.append(arena, .{ .tree = tree, .blocks = try annotations.scan(arena, tree, &messages), .containers = try translate.containersOf(arena, tree), .operators = try translate.operatorsOf(arena, tree) });
    var files = [_]translate.Checked{.{ .unit = 0, .messages = .empty }};
    try translate.checkFiles(testing.allocator, arena, &units, &files, .init(testing.io, 1, .zero));
    const again: Again = try .init(testing.allocator, arena, &units, &files, 1);
    defer again.deinit();
    for ([_][]const u8{ "i < xs.len", "i < limit", "xs.len > 0" }) |text| try testing.expect(try again.condition(arena, .{ .unit = 0, .function = 0 }, text) != null);
    for ([_][]const u8{ "j < xs.len", "f(xs, i) > 0", "i < n", "i <", "true); assert(false" }) |text| try testing.expect(try again.condition(arena, .{ .unit = 0, .function = 0 }, text) == null);
}

/// Expects that the claim at the `^` of `body` is made unless `expected`.
fn expectEscapes(expected: ?[]const u8, comptime body: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const mark = comptime std.mem.indexOf(u8, body, "^").?;
    const head = "fn f() void {";
    const tree = try Ast.parse(arena.allocator(), head ++ body[0..mark] ++ body[mark + 1 ..] ++ "}", .{});
    try testing.expectEqual(0, tree.errors.len);
    const found = try escapes(arena.allocator(), tree, tree.rootDecls()[0], head.len + mark);
    if (expected) |text| try testing.expectEqualStrings(text, (found orelse return error.TestUnexpectedNull).text) else try testing.expectEqual(null, found);
}

test "a claim that every call makes has no escape" {
    try expectEscapes("", "return ^x;");
    try expectEscapes("", "a(); while (^x) b(); return;");
    try expectEscapes("", "for (xs) |y| if (y) break; return ^x;");
    try expectEscapes("", "return try ^x();");
}

test "a claim behind a test is asked for only where the test leads to it" {
    try expectEscapes("n != 0 or ", "if (n == 0) ^x();");
    try expectEscapes("n == 0 or ", "if (n == 0) return; ^x();");
    try expectEscapes("a or !b or ", "if (a) { c(); return; } if (b) { ^x(); }");
    try expectEscapes("a or ", "if (a) b() else ^x();");
    try expectEscapes("i >= n or ", "_ = i < n and ^x;");
    try expectEscapes("!(a and b) or ", "if (a and b) ^x();");
    try expectEscapes("a == null or ", "if (a) |b| ^x(b);");
    try expectEscapes("a != null or ", "if (a) |b| return b; ^x();");
    try expectEscapes("a != null or ", "return a orelse ^x();");
    try expectEscapes("a == null or ", "const b = a orelse return; ^x();");
    try expectEscapes("a != .b or ", "switch (a) { .b => ^x(), else => {} }");
    try expectEscapes("a != 1 and a != 2 or ", "switch (a) { 0 => {}, 1, 2 => ^x(), else => {} }");
    try expectEscapes("a == .b or a == .c or ", "switch (a) { .b, .c => {}, else => ^x() }");
    try expectEscapes("!a or ", "while (a) ^x();");
    try expectEscapes("xs.len == 0 or ", "for (xs) |_| ^x();");
    try expectEscapes("0 >= n or b or ", "for (0..n) |_| { if (b) continue; ^x(); }");
}

test "a claim behind anything else has no condition" {
    try expectEscapes(null, "switch (a) { 0...9 => {}, else => ^x() }");
    try expectEscapes(null, "a() catch ^x();");
    try expectEscapes(null, "a() catch return; ^x();");
    try expectEscapes(null, "if (a) { if (b) return; } ^x();");
    try expectEscapes(null, "for (xs) |b| { if (b) { if (c) break; } ^x(); }");
    try expectEscapes(null, "defer ^x();");
}
