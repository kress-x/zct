//! What the call graph of a run says of its functions: which are total
//! (proofs spec, "Unfolding total callees in claims"; design D5), which
//! compute their result from their arguments alone, and which calls zct
//! cannot prove to end. Provisional name.
//!
//! A function is total when each of its loops has a `decreases` measure or
//! is a `for` loop over a range or slice, no `continue` names a labeled
//! `switch`, and each of its recursive calls has a measure. The call graph
//! is syntactic, and spans the files of the run: a call `f(...)` names the function `f` of the caller's container or
//! of the file, as the translator finds callees, `util.f(...)` one of the
//! file that `util` imports, and any other call `x.f(...)` may be of each
//! function `f` of the file and of those it imports. Functions that call
//! each other in a cycle form a group, and a group's recursion has a
//! measure when each of its functions is checked and has a `decreases`. A
//! measure that does not decrease leaves the function total here: the
//! translator reports it as an error.
//!
//! Ghost code calls laws, and a law assumes that the functions it calls
//! meet their contracts, so a cycle through a law or through ghost code
//! would let a proof assume itself. Each function of such a group needs a
//! measure, whether or not real calls close the cycle.
//!
//! A function is pure when the same arguments, in the same memory, give the
//! same result: it names no `var` outside it and nothing `undefined`, and it
//! calls only pure functions and builtins. Whether it may write through its
//! parameters is for the translator to tell, which knows their types.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const annotations = @import("annotations.zig");
const Block = annotations.Block;

/// What a function is for (proofs spec): code, or a proof or a function
/// for specs, as its annotation says. Provisional name.
pub const Kind = enum {
    code,
    law,
    lemma,
    spec,

    pub fn proof(kind: Kind) bool {
        return kind == .law or kind == .lemma;
    }
};

/// The kind that `blocks` gives the function `node` of `tree`.
pub fn kindOf(tree: Ast, blocks: []const Block, node: Node.Index) Kind {
    const first = tree.firstToken(node);
    for (blocks) |block| {
        if (block.token == first) switch (block.word orelse continue) {
            .law => return .law,
            .lemma => return .lemma,
            .spec => return .spec,
            else => {},
        };
    }
    return .code;
}

pub const Function = struct {
    node: Node.Index,
    name: []const u8,
    kind: Kind,
    /// The members of the function's container.
    container: []const Node.Index,
    status: annotations.Status,
    /// The text of the function's first `decreases`, if it has one.
    measure: ?annotations.Text,
    /// Functions in a cycle of calls share a group, in the whole run; any
    /// other function has a group of its own.
    group: u32 = undefined,
    /// Whether the function calls itself, directly or through its group.
    recursive: bool = false,
    /// Whether its group holds a proof or a call in ghost code.
    /// Provisional name.
    proving: bool = false,
    total: bool = undefined,
    /// Whether it is total and so are the functions it calls, and theirs.
    /// Provisional name.
    ends: bool = undefined,
    /// Provisional name.
    pure: bool = undefined,
    /// Whether it is a function of a container that another function
    /// returns, as `List(T)` does.
    in_returned: bool = false,
    /// Whether it is such a function, and does nothing else.
    returns_container: bool = false,
};

/// A call of `callee` at `offset` whose recursion has no measure that zct
/// can check: `callee`, or the function that calls it, has none.
/// Provisional name.
pub const Endless = struct { offset: usize, unmeasured: Function };

pub const Classification = struct {
    /// In the order the translator checks them: each container's functions
    /// in source order, a nested container's after the declaration that
    /// holds it.
    functions: []const Function,
    /// The calls `f(...)` in the file's checked functions that zct cannot
    /// prove to end. Provisional name.
    endless: []const Endless,
    /// The index in `functions` of each function, by its node.
    by_node: std.AutoHashMapUnmanaged(Node.Index, u32),
};

/// What the argument of an `@import` in a file is, such as `util` or
/// `../lib/util.zig`, and the index of the file it resolves to, if zct has
/// it. Provisional name.
pub const Import = struct {
    name: []const u8,
    unit: ?u32,
};

/// A file without parse errors, with its annotation blocks. Provisional
/// name.
pub const Input = struct { tree: Ast, blocks: []const Block, imports: []const Import = &.{} };

/// Classifies the functions of one file on its own.
pub fn classify(arena: Allocator, tree: Ast, blocks: []const Block) Allocator.Error!Classification {
    return (try classifyAll(arena, &.{.{ .tree = tree, .blocks = blocks }}))[0];
}

/// Classifies the functions of the files `inputs`, whose imports are
/// indices into it.
pub fn classifyAll(arena: Allocator, inputs: []const Input) Allocator.Error![]const Classification {
    const files = try arena.alloc(Classifier, inputs.len);
    var n: u32 = 0;
    for (inputs, files) |input, *c| {
        c.* = .{ .arena = arena, .tree = input.tree, .blocks = input.blocks, .imports = input.imports, .file_wide = annotations.fileWide(input.blocks), .first = n };
        for (input.tree.rootDecls()) |node| {
            const decl = input.tree.fullVarDecl(node) orelse continue;
            const entry = try c.at_top.getOrPut(arena, input.tree.tokenSlice(decl.ast.mut_token + 1));
            // The first, as `declared` finds it.
            if (!entry.found_existing) entry.value_ptr.* = node;
        }
        try c.container(input.tree.rootDecls());
        n += @intCast(c.functions.items.len);
    }
    var g: Graph = .{
        .arena = arena,
        .files = files,
        .home = try arena.alloc(u32, n),
        .unmeasured = try arena.alloc(bool, n),
        .impure = try arena.alloc(bool, n),
    };
    @memset(g.unmeasured, false);
    @memset(g.impure, false);
    for (files, 0..) |*c, i| {
        @memset(g.home[c.first..][0..c.functions.items.len], @intCast(i));
        for (c.functions.items, 0..) |f, j| {
            const entry = try c.named.getOrPutValue(arena, f.name, .empty);
            try entry.value_ptr.append(arena, c.first + @as(u32, @intCast(j)));
        }
    }
    for (0..files.len) |i| try g.scan(@intCast(i));
    return g.classified();
}

/// A call in the graph, of `callee` by `caller`, both by their number in
/// the run. `named` tells the call `f(...)`, whose callee is known, from
/// one of a method, and `ghost` one in ghost code or a contract.
const Edge = struct { caller: u32, callee: u32, offset: usize, named: bool, ghost: bool };

const none = std.math.maxInt(u32);

const Graph = struct {
    arena: Allocator,
    files: []Classifier,
    /// The file of each function.
    home: []u32,
    /// Whether each function has a loop without a measure, and whether its
    /// own code may make it impure.
    unmeasured: []bool,
    impure: []bool,
    edges: std.ArrayList(Edge) = .empty,

    fn function(g: *const Graph, number: u32) *Function {
        const c = &g.files[g.home[number]];
        return &c.functions.items[number - c.first];
    }

    /// Reads the bodies and annotations of the file `i`.
    fn scan(g: *Graph, i: u32) Allocator.Error!void {
        const arena = g.arena;
        const c = &g.files[i];
        const tree = c.tree;
        // Which function each token of a body belongs to: a function nested
        // in another's body owns its own tokens.
        const owner = try arena.alloc(u32, tree.tokens.len);
        @memset(owner, none);
        var bodies: std.ArrayList(Node.Index) = .empty;
        for (0..tree.nodes.len) |k| {
            const node: Node.Index = @fromBackingInt(@intCast(k));
            if (tree.nodeTag(node) == .fn_decl) try bodies.append(arena, node);
        }
        std.mem.sort(Node.Index, bodies.items, tree, struct {
            fn less(t: Ast, a: Node.Index, b: Node.Index) bool {
                return t.firstToken(a) < t.firstToken(b);
            }
        }.less);
        for (bodies.items) |node| {
            const body = tree.nodeData(node).node_and_node[1];
            @memset(owner[tree.firstToken(body) .. tree.lastToken(body) + 1], if (c.by_node.get(node)) |own| c.first + own else none);
        }

        // The tokens a `decreases` annotates.
        var measured: std.AutoHashMapUnmanaged(Ast.TokenIndex, void) = .empty;
        for (c.blocks) |block| {
            if (block.word == .decreases) try measured.put(arena, block.token, {});
        }
        for (0..tree.nodes.len) |k| {
            const node: Node.Index = @fromBackingInt(@intCast(k));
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
                    g.unmeasured[caller] = true;
                },
                .@"switch", .switch_comma => {
                    const caller = owner[tree.firstToken(node)];
                    if (caller != none and goesRound(tree, node)) g.unmeasured[caller] = true;
                },
                .call_one, .call_one_comma, .call, .call_comma => {
                    const caller = owner[tree.firstToken(node)];
                    if (caller != none) try g.call(i, caller, tree, 0, node, false);
                },
                // A variable of an imported file.
                .field_access => {
                    const caller = owner[tree.firstToken(node)];
                    if (caller == none) continue;
                    const path = try c.path(tree, node) orelse continue;
                    if (path.len != 2) continue;
                    const u = c.importedFile(path[0]) orelse continue;
                    if (g.files[u].isVariableAtTop(path[1])) g.impure[caller] = true;
                },
                else => {},
            }
        }
        for (owner, 0..) |caller, k| {
            if (caller == none) continue;
            const token: Ast.TokenIndex = @intCast(k);
            switch (tree.tokenTag(token)) {
                .builtin => if (!pure_builtins.has(tree.tokenSlice(token))) {
                    g.impure[caller] = true;
                },
                .keyword_asm => g.impure[caller] = true,
                .identifier => {
                    if (tree.tokenTag(token - 1) == .period) continue;
                    const name = tree.tokenSlice(token);
                    const members = g.function(caller).container;
                    if (std.mem.eql(u8, name, "undefined") or c.isVariableAtTop(name) or (members.ptr != tree.rootDecls().ptr and isVariable(tree, members, name))) g.impure[caller] = true;
                },
                else => {},
            }
        }

        // The calls in ghost code and contracts.
        for (c.blocks) |block| {
            const text = block.text orelse continue;
            const caller = if (owner[block.token] != none) owner[block.token] else for (c.functions.items, 0..) |f, j| {
                if (tree.firstToken(f.node) == block.token) break c.first + @as(u32, @intCast(j));
            } else continue;
            for (0..text.tree.nodes.len) |k| {
                const node: Node.Index = @fromBackingInt(@intCast(k));
                switch (text.tree.nodeTag(node)) {
                    .call_one, .call_one_comma, .call, .call_comma => try g.call(i, caller, text.tree, text.base, node, true),
                    else => {},
                }
            }
        }
    }

    /// Adds an edge for each function that the call `node` of `tree` may
    /// call, whose first byte is byte `base` of the file `i`.
    fn call(g: *Graph, i: u32, caller: u32, tree: Ast, base: usize, node: Node.Index, ghost: bool) Allocator.Error!void {
        const c = &g.files[i];
        var buffer: [1]Node.Index = undefined;
        const fn_expr = tree.fullCall(&buffer, node).?.ast.fn_expr;
        const edge: Edge = .{ .caller = caller, .callee = none, .offset = base + tree.tokenStart(tree.firstToken(node)), .named = true, .ghost = ghost };
        const path = try c.path(tree, fn_expr) orelse {
            if (!ghost) g.impure[caller] = true;
            // Such as `xs[0].f()`.
            if (tree.nodeTag(fn_expr) == .field_access) try g.anyNamed(i, edge, tree.tokenSlice(tree.nodeData(fn_expr).node_and_token[1]));
            return;
        };
        if (path.len == 1) {
            if (c.find(g.function(caller).container, path[0])) |callee| return g.add(edge, c.first + callee);
        } else if (std.mem.eql(u8, path[0], std_import)) {
            if (!ghost and !pureInStd(path[1..])) g.impure[caller] = true;
            return;
        } else if (path.len == 2) {
            if (c.importedFile(path[0])) |u| {
                const other = &g.files[u];
                if (other.find(&.{}, path[1])) |callee| return g.add(edge, other.first + callee);
            } else if (try c.methodOf(g.function(caller), path[0], path[1])) |callee| {
                var method = edge;
                method.named = false;
                return g.add(method, c.first + callee);
            }
        }
        if (!ghost) g.impure[caller] = true;
        if (path.len > 1) try g.anyNamed(i, edge, path[path.len - 1]);
    }

    fn add(g: *Graph, edge: Edge, callee: u32) Allocator.Error!void {
        var e = edge;
        e.callee = callee;
        try g.edges.append(g.arena, e);
    }

    /// Adds an edge to each function called `name` of the file `i` and of
    /// those it imports, and they import.
    fn anyNamed(g: *Graph, i: u32, edge: Edge, name: []const u8) Allocator.Error!void {
        var method = edge;
        method.named = false;
        for (try g.reached(i)) |u| {
            const callees = g.files[u].named.get(name) orelse continue;
            for (callees.items) |callee| try g.add(method, callee);
        }
    }

    /// The file `i` and those its imports lead to.
    fn reached(g: *Graph, i: u32) Allocator.Error![]const u32 {
        if (g.files[i].reached) |files| return files;
        var out: std.ArrayList(u32) = .empty;
        try out.append(g.arena, i);
        var next: usize = 0;
        while (next < out.items.len) : (next += 1) {
            for (g.files[out.items[next]].imports) |import| {
                const u = import.unit orelse continue;
                if (std.mem.indexOfScalar(u32, out.items, u) == null) try out.append(g.arena, u);
            }
        }
        g.files[i].reached = out.items;
        return out.items;
    }

    fn classified(g: *Graph) Allocator.Error![]const Classification {
        const arena = g.arena;
        const n = g.home.len;
        // The groups, as the strongly connected components of the graph.
        const next = try arena.alloc(std.ArrayList(u32), n);
        @memset(next, .empty);
        for (g.edges.items) |e| try next[e.caller].append(arena, e.callee);
        var tarjan: Tarjan = .{
            .arena = arena,
            .edges = next,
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
        const measured = try arena.alloc(bool, tarjan.groups);
        const proving = try arena.alloc(bool, tarjan.groups);
        @memset(size, 0);
        @memset(measured, true);
        @memset(proving, false);
        for (tarjan.group, 0..) |group, v| {
            const f = g.function(@intCast(v));
            f.group = group;
            size[group] += 1;
            if (f.status != .checked or f.measure == null) measured[group] = false;
            if (f.kind.proof()) proving[group] = true;
        }
        for (g.edges.items) |e| {
            if (e.caller == e.callee) g.function(e.caller).recursive = true;
            if (e.ghost and tarjan.group[e.caller] == tarjan.group[e.callee]) proving[tarjan.group[e.caller]] = true;
        }
        for (0..n) |v| {
            const f = g.function(@intCast(v));
            if (size[f.group] > 1) f.recursive = true;
            f.total = !g.unmeasured[v] and (!f.recursive or measured[f.group]);
            f.proving = proving[f.group];
            f.ends = f.total;
            f.pure = !g.impure[v];
        }
        var changed = true;
        while (changed) {
            changed = false;
            for (g.edges.items) |e| {
                if (e.ghost) continue;
                const caller = g.function(e.caller);
                const callee = g.function(e.callee);
                if (caller.pure and !callee.pure) {
                    caller.pure = false;
                    changed = true;
                }
                if (caller.ends and !callee.ends) {
                    caller.ends = false;
                    changed = true;
                }
            }
        }

        const endless = try arena.alloc(std.ArrayList(Endless), g.files.len);
        @memset(endless, .empty);
        for (g.edges.items) |e| {
            const caller = g.function(e.caller);
            const callee = g.function(e.callee);
            if (!e.named or caller.group != callee.group or caller.status != .checked) continue;
            const unmeasured = if (callee.status != .checked or callee.measure == null) callee else if (caller.measure == null) caller else continue;
            // The recursion of code may run forever, unless it says that it
            // does not.
            if (caller.measure == null and !caller.proving) continue;
            try endless[g.home[e.caller]].append(arena, .{ .offset = e.offset, .unmeasured = unmeasured.* });
        }
        const out = try arena.alloc(Classification, g.files.len);
        for (g.files, endless, out) |c, list, *o| o.* = .{ .functions = c.functions.items, .endless = list.items, .by_node = c.by_node };
        return out;
    }
};

/// Whether the `switch` `node` is a loop: it has a label that a `continue`
/// in it names.
pub fn goesRound(tree: Ast, node: Node.Index) bool {
    const label = tree.tokenSlice(tree.fullSwitch(node).?.label_token orelse return false);
    var token = tree.firstToken(node);
    const last = tree.lastToken(node);
    while (token + 2 < last) : (token += 1) {
        if (tree.tokenTag(token) == .keyword_continue and tree.tokenTag(token + 1) == .colon and std.mem.eql(u8, tree.tokenSlice(token + 2), label)) return true;
    }
    return false;
}

/// What stands for an import of the standard library in a path of names.
const std_import = "@import(\"std\")";

/// The builtins whose result depends on their arguments only, and which
/// change nothing. Provisional name.
const pure_builtins: std.StaticStringMap(void) = .initComptime(.{
    .{"@abs"},            .{"@addWithOverflow"}, .{"@alignOf"},     .{"@as"},              .{"@bitCast"},
    .{"@bitReverse"},     .{"@bitSizeOf"},       .{"@byteSwap"},    .{"@ceil"},            .{"@clz"},
    .{"@constCast"},      .{"@ctz"},             .{"@divExact"},    .{"@divFloor"},        .{"@divTrunc"},
    .{"@enumFromInt"},    .{"@errorName"},       .{"@exp"},         .{"@floatCast"},       .{"@floatFromInt"},
    .{"@floor"},          .{"@intCast"},         .{"@intFromBool"}, .{"@intFromEnum"},     .{"@intFromFloat"},
    .{"@log"},            .{"@max"},             .{"@memcpy"},      .{"@memmove"},         .{"@memset"},
    .{"@min"},            .{"@mod"},             .{"@mulAdd"},      .{"@mulWithOverflow"}, .{"@panic"},
    .{"@popCount"},       .{"@rem"},             .{"@round"},       .{"@shlExact"},        .{"@shlWithOverflow"},
    .{"@shrExact"},       .{"@sizeOf"},          .{"@sqrt"},        .{"@subWithOverflow"}, .{"@tagName"},
    .{"@This"},           .{"@trunc"},           .{"@truncate"},    .{"@TypeOf"},          .{"@backingInt"},
    .{"@fromBackingInt"},
});

/// The functions of `std` that zct knows to compute their results from their
/// arguments and the memory they lead to alone. Provisional name.
pub const pure_std = [_][2][]const u8{
    .{ "debug", "assert" },         .{ "debug", "panic" },       .{ "math", "maxInt" },
    .{ "math", "minInt" },          .{ "mem", "eql" },           .{ "mem", "indexOfScalar" },
    .{ "mem", "startsWith" },       .{ "mem", "endsWith" },      .{ "mem", "lastIndexOfScalar" },
    .{ "mem", "indexOfScalarPos" }, .{ "mem", "count" },         .{ "math", "add" },
    .{ "math", "sub" },             .{ "math", "mul" },          .{ "math", "cast" },
    .{ "mem", "findScalar" },       .{ "mem", "findScalarPos" }, .{ "mem", "findScalarLast" },
    .{ "mem", "find" },             .{ "mem", "findPos" },       .{ "mem", "indexOf" },
    .{ "mem", "indexOfPos" },       .{ "mem", "trim" },          .{ "mem", "trimStart" },
    .{ "mem", "trimEnd" },
};

/// Whether the function at `path` from `std` is one of `pure_std`.
fn pureInStd(path: []const []const u8) bool {
    if (path.len != 2) return false;
    for (pure_std) |k| if (std.mem.eql(u8, k[0], path[0]) and std.mem.eql(u8, k[1], path[1])) return true;
    return false;
}

/// Whether `members` declare a `var` called `name`.
fn isVariable(tree: Ast, members: []const Node.Index, name: []const u8) bool {
    const decl = declared(tree, members, name) orelse return false;
    return tree.tokenTag(decl.ast.mut_token) == .keyword_var;
}

fn declared(tree: Ast, members: []const Node.Index, name: []const u8) ?Ast.full.VarDecl {
    for (members) |member| {
        const decl = tree.fullVarDecl(member) orelse continue;
        if (std.mem.eql(u8, tree.tokenSlice(decl.ast.mut_token + 1), name)) return decl;
    }
    return null;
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
    imports: []const Import,
    file_wide: bool,
    /// The number of its first function in the run.
    first: u32,
    functions: std.ArrayList(Function) = .empty,
    by_node: std.AutoHashMapUnmanaged(Node.Index, u32) = .empty,
    in_returned: bool = false,
    /// The declarations with `const` or `var` at the top of the file, by
    /// their name.
    at_top: std.StringHashMapUnmanaged(Node.Index) = .empty,
    /// The functions of each name, by their number.
    named: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
    /// See `Graph.reached`.
    reached: ?[]const u32 = null,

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
                    .kind = kindOf(tree, c.blocks, member),
                    .container = members,
                    .status = annotations.status(tree, c.blocks, c.file_wide, member),
                    .measure = measure,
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

    /// Whether the file declares a `var` called `name` at its top.
    fn isVariableAtTop(c: *const Classifier, name: []const u8) bool {
        const node = c.at_top.get(name) orelse return false;
        return c.tree.tokenTag(c.tree.fullVarDecl(node).?.ast.mut_token) == .keyword_var;
    }

    /// The function called `name` among `members` or at the top of the
    /// file.
    fn find(c: *Classifier, members: []const Node.Index, name: []const u8) ?u32 {
        return c.among(members, name) orelse c.among(c.tree.rootDecls(), name);
    }

    /// The names in the callee or value `node` of `tree`, such as `std`,
    /// `mem` and `eql`, where a constant of the file that stands for such a
    /// path, or for an import, gives way to it. Null for other code.
    fn path(c: *Classifier, tree: Ast, node: Node.Index) Allocator.Error!?[]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        if (!try dotted(c.arena, tree, node, &names)) return null;
        // A constant may stand for another, but not for itself.
        for (0..8) |_| {
            const decl = c.tree.fullVarDecl(c.at_top.get(names.items[0]) orelse break).?;
            if (c.tree.tokenTag(decl.ast.mut_token) != .keyword_const) break;
            var prefix: std.ArrayList([]const u8) = .empty;
            if (!try dotted(c.arena, c.tree, decl.ast.init_node.unwrap() orelse break, &prefix)) break;
            try prefix.appendSlice(c.arena, names.items[1..]);
            names = prefix;
        }
        return names.items;
    }

    /// The file that `import` is, if it is an import, as `path` gives it.
    fn importedFile(c: *const Classifier, import: []const u8) ?u32 {
        if (!std.mem.startsWith(u8, import, "@import(\"")) return null;
        const name = import["@import(\"".len .. import.len - "\")".len];
        for (c.imports) |i| if (std.mem.eql(u8, i.name, name)) return i.unit;
        return null;
    }

    /// The function `name` of the type that `of` is or has in the function
    /// `f`: a container of the file, `Self`, or a parameter of such a type
    /// or a pointer to one.
    fn methodOf(c: *Classifier, f: *const Function, of: []const u8, name: []const u8) Allocator.Error!?u32 {
        const tree = c.tree;
        const members = c.membersOf(f, of) orelse members: {
            var buffer: [1]Node.Index = undefined;
            var it = tree.fullFnProto(&buffer, f.node).?.iterate(&tree);
            while (it.next()) |param| {
                const token = param.name_token orelse continue;
                if (!std.mem.eql(u8, tree.tokenSlice(token), of)) continue;
                var ty = param.type_expr orelse return null;
                if (tree.fullPtrType(ty)) |pointer| if (pointer.size == .one) {
                    ty = pointer.ast.child_type;
                };
                if (isThis(tree, ty)) break :members f.container;
                if (tree.nodeTag(ty) != .identifier) return null;
                break :members c.membersOf(f, tree.tokenSlice(tree.nodeMainToken(ty))) orelse return null;
            }
            return null;
        };
        return c.among(members, name);
    }

    /// The members of the container of the file called `name` in `f`.
    fn membersOf(c: *Classifier, f: *const Function, name: []const u8) ?[]const Node.Index {
        const tree = c.tree;
        const decl = declared(tree, f.container, name) orelse tree.fullVarDecl(c.at_top.get(name) orelse return null).?;
        const value = decl.ast.init_node.unwrap() orelse return null;
        if (isThis(tree, value)) return f.container;
        var buffer: [2]Node.Index = undefined;
        const full = tree.fullContainerDecl(&buffer, value) orelse return null;
        return c.arena.dupe(Node.Index, full.ast.members) catch null;
    }

    /// The function called `name` among `members`.
    fn among(c: *Classifier, members: []const Node.Index, name: []const u8) ?u32 {
        const tree = c.tree;
        for (members) |m| {
            if (tree.nodeTag(m) != .fn_decl) continue;
            var buffer: [1]Node.Index = undefined;
            const token = tree.fullFnProto(&buffer, m).?.name_token orelse continue;
            if (std.mem.eql(u8, tree.tokenSlice(token), name)) return c.by_node.get(m);
        }
        return null;
    }
};

/// Whether `node` is `@This()`.
fn isThis(tree: Ast, node: Node.Index) bool {
    return tree.nodeTag(node) == .builtin_call_two and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@This");
}

/// The name that the identifier `slice` spells: Zig takes `@"check"` for
/// `check`, which ghost code writes where a word of zct starts a line.
/// Provisional name.
pub fn plainName(slice: []const u8) []const u8 {
    if (!std.mem.startsWith(u8, slice, "@\"") or slice.len < 4) return slice;
    const name = slice[2 .. slice.len - 1];
    for (name, 0..) |c, i| switch (c) {
        'a'...'z', 'A'...'Z', '_' => {},
        '0'...'9' => if (i == 0) return slice,
        else => return slice,
    };
    return name;
}

/// Appends to `names` those of `node`, such as `std.mem.eql`, whose first
/// may be an `@import`. False for other code.
fn dotted(arena: Allocator, tree: Ast, node: Node.Index, names: *std.ArrayList([]const u8)) Allocator.Error!bool {
    switch (tree.nodeTag(node)) {
        .identifier => try names.append(arena, plainName(tree.tokenSlice(tree.nodeMainToken(node)))),
        .field_access => {
            const lhs, const name = tree.nodeData(node).node_and_token;
            if (!try dotted(arena, tree, lhs, names)) return false;
            try names.append(arena, tree.tokenSlice(name));
        },
        .builtin_call_two, .builtin_call_two_comma => {
            if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@import")) return false;
            const argument = tree.nodeData(node).opt_node_and_opt_node[0].unwrap() orelse return false;
            if (tree.nodeTag(argument) != .string_literal) return false;
            try names.append(arena, try std.fmt.allocPrint(arena, "@import({s})", .{tree.tokenSlice(tree.nodeMainToken(argument))}));
        },
        else => return false,
    }
    return true;
}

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
            if (t.index[w] == none) {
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
