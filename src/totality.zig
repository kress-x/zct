//! Which functions of a file are total (proofs spec, "Unfolding total
//! callees in claims"; design D5). Provisional name.
//!
//! A function is total when each of its loops has a `decreases` measure or
//! is a `for` loop over a range or slice, and each of its recursive calls
//! has a measure. The call graph is syntactic: a call `f(...)` names the
//! function `f` of the caller's container or of the file, as the translator
//! finds callees, and a call `x.f(...)` may be of any function `f` of the
//! file, unless `x` starts with the name of an `@import`. Functions that call each other in a cycle form a group,
//! and a group's recursion has a measure when each of its functions is
//! checked and has a `decreases`. A measure that does not decrease leaves
//! the function total here: the translator reports it as an error.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const annotations = @import("annotations.zig");
const Block = annotations.Block;

pub const Function = struct {
    node: Node.Index,
    name: []const u8,
    /// The members of the function's container.
    container: []const Node.Index,
    status: annotations.Status,
    /// The text of the function's first `decreases`, if it has one.
    measure: ?annotations.Text,
    /// Functions in a cycle of calls share a group; any other function has
    /// a group of its own.
    group: u32,
    /// Whether the function calls itself, directly or through its group.
    recursive: bool,
    total: bool,
    /// Whether it is a function of a container that another function
    /// returns, as `List(T)` does.
    in_returned: bool = false,
    /// Whether it is such a function, and does nothing else.
    returns_container: bool = false,
};

/// A call from one function of the file to another, by their indices in
/// `Classification.functions`.
pub const Call = struct { caller: u32, callee: u32, node: Node.Index };

pub const Classification = struct {
    /// In the order the translator checks them: each container's functions
    /// in source order, a nested container's after the declaration that
    /// holds it.
    functions: []const Function,
    /// The calls `f(...)` from a function to one of its own group.
    recursive_calls: []const Call,
    /// The index in `functions` of each function, by its node.
    by_node: std.AutoHashMapUnmanaged(Node.Index, u32),
};

/// Classifies the functions of `tree`, a file without parse errors whose
/// annotation blocks are `blocks`.
pub fn classify(arena: Allocator, tree: Ast, blocks: []const Block) Allocator.Error!Classification {
    var c: Classifier = .{ .arena = arena, .tree = tree, .blocks = blocks, .file_wide = annotations.fileWide(blocks) };
    try c.container(tree.rootDecls());
    const n = c.functions.items.len;

    // Which function each token of a body belongs to: a function nested in
    // another's body owns its own tokens.
    const none = std.math.maxInt(u32);
    const owner = try arena.alloc(u32, tree.tokens.len);
    @memset(owner, none);
    var bodies: std.ArrayList(Node.Index) = .empty;
    for (0..tree.nodes.len) |i| {
        const node: Node.Index = @fromBackingInt(@intCast(i));
        if (tree.nodeTag(node) == .fn_decl) try bodies.append(arena, node);
    }
    std.mem.sort(Node.Index, bodies.items, tree, struct {
        fn less(t: Ast, a: Node.Index, b: Node.Index) bool {
            return t.firstToken(a) < t.firstToken(b);
        }
    }.less);
    for (bodies.items) |node| {
        const body = tree.nodeData(node).node_and_node[1];
        @memset(owner[tree.firstToken(body) .. tree.lastToken(body) + 1], c.by_node.get(node) orelse none);
    }

    // The tokens a `decreases` annotates.
    var measured: std.AutoHashMapUnmanaged(Ast.TokenIndex, void) = .empty;
    for (blocks) |block| {
        if (block.word == .decreases) try measured.put(arena, block.token, {});
    }

    // Each function's unmeasured loops, and its calls.
    const unmeasured = try arena.alloc(bool, n);
    @memset(unmeasured, false);
    var calls: std.ArrayList(Call) = .empty;
    // The calls `x.f(...)`, each with every function it may call.
    var methods: std.ArrayList(Call) = .empty;
    var named: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty;
    for (c.functions.items, 0..) |f, i| {
        const entry = try named.getOrPutValue(arena, f.name, .empty);
        try entry.value_ptr.append(arena, @intCast(i));
    }
    for (0..tree.nodes.len) |i| {
        const node: Node.Index = @fromBackingInt(@intCast(i));
        switch (tree.nodeTag(node)) {
            .while_simple, .while_cont, .@"while", .for_simple, .@"for" => {
                const first = tree.firstToken(node);
                const caller = owner[first];
                if (caller == none or measured.contains(first)) continue;
                if (tree.fullFor(node)) |full| {
                    const bounded = for (full.ast.inputs) |input| {
                        if (tree.nodeTag(input) != .for_range or tree.nodeData(input).node_and_opt_node[1] != .none) break true;
                    } else false;
                    if (bounded) continue;
                }
                unmeasured[caller] = true;
            },
            .call_one, .call_one_comma, .call, .call_comma => {
                const caller = owner[tree.firstToken(node)];
                if (caller == none) continue;
                var buffer: [1]Node.Index = undefined;
                const fn_expr = tree.fullCall(&buffer, node).?.ast.fn_expr;
                if (tree.nodeTag(fn_expr) == .field_access) {
                    if (importedName(tree, fn_expr)) continue;
                    const name = tree.tokenSlice(tree.nodeData(fn_expr).node_and_token[1]);
                    const callees = named.get(name) orelse continue;
                    for (callees.items) |callee| try methods.append(arena, .{ .caller = caller, .callee = callee, .node = node });
                    continue;
                }
                if (tree.nodeTag(fn_expr) != .identifier) continue;
                const name = tree.tokenSlice(tree.nodeMainToken(fn_expr));
                const callee = c.find(c.functions.items[caller].container, name) orelse continue;
                try calls.append(arena, .{ .caller = caller, .callee = callee, .node = node });
            },
            else => {},
        }
    }

    // The groups, as the strongly connected components of the call graph.
    const edges = try arena.alloc(std.ArrayList(u32), n);
    @memset(edges, .empty);
    for ([_][]const Call{ calls.items, methods.items }) |list| {
        for (list) |call| try edges[call.caller].append(arena, call.callee);
    }
    var tarjan: Tarjan = .{
        .arena = arena,
        .edges = edges,
        .index = try arena.alloc(u32, n),
        .low = try arena.alloc(u32, n),
        .on_stack = try arena.alloc(bool, n),
        .group = try arena.alloc(u32, n),
    };
    @memset(tarjan.index, none);
    @memset(tarjan.on_stack, false);
    for (0..n) |v| {
        if (tarjan.index[v] == none) try tarjan.visit(@intCast(v));
    }

    // A group's recursion has a measure when each of its functions is
    // checked and has one.
    const size = try arena.alloc(u32, tarjan.groups);
    const measured_group = try arena.alloc(bool, tarjan.groups);
    @memset(size, 0);
    @memset(measured_group, true);
    for (c.functions.items, tarjan.group) |*f, g| {
        f.group = g;
        size[g] += 1;
        if (f.status != .checked or f.measure == null) measured_group[g] = false;
    }
    for ([_][]const Call{ calls.items, methods.items }) |list| {
        for (list) |call| if (call.caller == call.callee) {
            c.functions.items[call.caller].recursive = true;
        };
    }
    for (c.functions.items, unmeasured) |*f, loops| {
        if (size[f.group] > 1) f.recursive = true;
        f.total = !loops and (!f.recursive or measured_group[f.group]);
    }
    var recursive_calls: std.ArrayList(Call) = .empty;
    for (calls.items) |call| {
        if (tarjan.group[call.caller] == tarjan.group[call.callee]) try recursive_calls.append(arena, call);
    }
    return .{ .functions = c.functions.items, .recursive_calls = recursive_calls.items, .by_node = c.by_node };
}

/// Whether the callee `node`, such as `std.mem.eql`, starts with a name that
/// the file declares as an `@import`.
fn importedName(tree: Ast, node: Node.Index) bool {
    var root = node;
    while (tree.nodeTag(root) == .field_access) root = tree.nodeData(root).node_and_token[0];
    if (tree.nodeTag(root) != .identifier) return false;
    const name = tree.tokenSlice(tree.nodeMainToken(root));
    for (tree.rootDecls()) |member| {
        const decl = tree.fullVarDecl(member) orelse continue;
        if (!std.mem.eql(u8, tree.tokenSlice(decl.ast.mut_token + 1), name)) continue;
        const init = decl.ast.init_node.unwrap() orelse return false;
        return std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(init)), "@import");
    }
    return false;
}

/// The members of the container that the function `node` returns, if its
/// body is `return struct { ... };`.
fn returnedContainer(arena: Allocator, tree: Ast, node: Node.Index) Allocator.Error!?[]const Node.Index {
    var block: [2]Node.Index = undefined;
    const body = tree.blockStatements(&block, tree.nodeData(node).node_and_node[1]) orelse return null;
    if (body.len != 1 or tree.nodeTag(body[0]) != .@"return") return null;
    const value = tree.nodeData(body[0]).opt_node.unwrap() orelse return null;
    var buffer: [2]Node.Index = undefined;
    const decl = tree.fullContainerDecl(&buffer, value) orelse return null;
    return try arena.dupe(Node.Index, decl.ast.members);
}

const Classifier = struct {
    arena: Allocator,
    tree: Ast,
    blocks: []const Block,
    file_wide: bool,
    functions: std.ArrayList(Function) = .empty,
    by_node: std.AutoHashMapUnmanaged(Node.Index, u32) = .empty,
    in_returned: bool = false,

    /// Adds the functions among `members`, and those of the containers they
    /// declare, in the order the translator checks them.
    fn container(c: *Classifier, members: []const Node.Index) Allocator.Error!void {
        const tree = c.tree;
        for (members) |member| switch (tree.nodeTag(member)) {
            .fn_decl => {
                var buffer: [1]Node.Index = undefined;
                const proto = tree.fullFnProto(&buffer, member).?;
                const first = tree.firstToken(member);
                const measure = for (c.blocks) |block| {
                    if (block.token == first and block.word == .decreases) break block.text;
                } else null;
                try c.by_node.put(c.arena, member, @intCast(c.functions.items.len));
                try c.functions.append(c.arena, .{
                    .node = member,
                    .name = if (proto.name_token) |token| tree.tokenSlice(token) else "",
                    .container = members,
                    .status = annotations.status(tree, c.blocks, c.file_wide, member),
                    .measure = measure,
                    .group = undefined,
                    .recursive = false,
                    .total = undefined,
                    .in_returned = c.in_returned,
                });
                const decl = try returnedContainer(c.arena, tree, member) orelse continue;
                c.functions.items[c.functions.items.len - 1].returns_container = true;
                const outer = c.in_returned;
                c.in_returned = true;
                try c.container(decl);
                c.in_returned = outer;
            },
            .simple_var_decl, .aligned_var_decl, .local_var_decl, .global_var_decl => {
                const value = tree.fullVarDecl(member).?.ast.init_node.unwrap() orelse continue;
                var buffer: [2]Node.Index = undefined;
                const decl = tree.fullContainerDecl(&buffer, value) orelse continue;
                // `members` may point into `buffer`, which ends here.
                try c.container(try c.arena.dupe(Node.Index, decl.ast.members));
            },
            else => {},
        };
    }

    /// The function called `name` among `members` or at the top of the
    /// file.
    fn find(c: *Classifier, members: []const Node.Index, name: []const u8) ?u32 {
        const tree = c.tree;
        for ([_][]const Node.Index{ members, tree.rootDecls() }) |list| {
            for (list) |member| {
                if (tree.nodeTag(member) != .fn_decl) continue;
                var buffer: [1]Node.Index = undefined;
                const token = tree.fullFnProto(&buffer, member).?.name_token orelse continue;
                if (std.mem.eql(u8, tree.tokenSlice(token), name)) return c.by_node.get(member);
            }
        }
        return null;
    }
};

/// Tarjan's algorithm for the strongly connected components of a graph.
const Tarjan = struct {
    arena: Allocator,
    edges: []const std.ArrayList(u32),
    index: []u32,
    low: []u32,
    on_stack: []bool,
    group: []u32,
    stack: std.ArrayList(u32) = .empty,
    next: u32 = 0,
    groups: u32 = 0,

    fn visit(t: *Tarjan, v: u32) Allocator.Error!void {
        t.index[v] = t.next;
        t.low[v] = t.next;
        t.next += 1;
        try t.stack.append(t.arena, v);
        t.on_stack[v] = true;
        for (t.edges[v].items) |w| {
            if (t.index[w] == std.math.maxInt(u32)) {
                try t.visit(w);
                t.low[v] = @min(t.low[v], t.low[w]);
            } else if (t.on_stack[w]) {
                t.low[v] = @min(t.low[v], t.index[w]);
            }
        }
        if (t.low[v] != t.index[v]) return;
        while (true) {
            const w = t.stack.pop().?;
            t.on_stack[w] = false;
            t.group[w] = t.groups;
            if (w == v) break;
        }
        t.groups += 1;
    }
};
