//! Translates the checked functions of a Zig file into core terms and checks
//! them (design D3, steps 4 and 5, and D5). Provisional name.
//!
//! A function becomes a term annotated with its type: a lambda for each
//! function it calls, typed by that function's signature, then one for each
//! parameter, followed for an integer parameter by two erased ones whose
//! types are its Zig type's bounds, and for a slice by two for its length's.
//! The body becomes a `let` for each value it computes. Each operation that
//! can fail adds an erased `let` of a hole whose type claims it does not
//! fail. The checker records each hole the facts do not prove, and each one
//! is an error at its operation.
//!
//! The body is translated in continuation-passing style: each statement
//! gets the statements after it, so a branch translates the rest of the
//! function on each of its paths, under that path's facts. A comparison
//! becomes a `switch` on `decideLt`, `decideLe` or `decideEq`, whose payload
//! proves the comparison or its negation, and `and`, `or` and `!` become
//! nested ones. A `var` names its latest value, so an assignment changes
//! only which value the name stands for. An `if` or `switch` that yields a
//! value joins its paths in a `Subset` of the value's type, whose proof
//! carries the type's range past the join.
//!
//! So far a checked function may use `const` and `var` declarations, `=`,
//! `+=`, `/=`, `if`, `switch` on integers, enums and bools, blocks, calls
//! to the file's functions and `return`, with expressions of parameters,
//! locals, integer, char, bool and enum literals, `+`, `/`, comparisons,
//! `and`, `or`, `!` and `.len`. A called function is any function of its
//! signature, since contracts come in a later task. Any other construct is
//! an error at it, and the first one ends that function's translation.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const core = @import("core.zig");
const Core = core.Core;
const Term = core.Term;
const Multiplicity = core.Multiplicity;
const check = @import("check.zig");
const annotations = @import("annotations.zig");
const Block = annotations.Block;
const Message = @import("source.zig").Message;

/// Checks the functions of `tree` that its annotation blocks `blocks`
/// select, and appends to `messages` an error for each claim zct cannot
/// prove and each construct it cannot translate. `gpa` backs an arena for
/// each function, freed when its check ends; the messages are allocated
/// from `arena`.
pub fn checkFile(gpa: Allocator, arena: Allocator, tree: Ast, blocks: []const Block, messages: *std.ArrayList(Message)) Allocator.Error!void {
    const file: File = .{
        .gpa = gpa,
        .arena = arena,
        .tree = tree,
        .blocks = blocks,
        .messages = messages,
        .file_wide = for (blocks) |block| {
            if (block.file_wide) break true;
        } else false,
    };
    try file.container(tree.rootDecls());
}

const File = struct {
    gpa: Allocator,
    arena: Allocator,
    tree: Ast,
    blocks: []const Block,
    messages: *std.ArrayList(Message),
    /// Whether the file starts with `//@ check`.
    file_wide: bool,

    /// Checks the functions among `members`, and those of the containers
    /// they declare.
    fn container(f: File, members: []const Node.Index) Allocator.Error!void {
        for (members) |member| switch (f.tree.nodeTag(member)) {
            .fn_decl => try f.function(member, members),
            .simple_var_decl, .aligned_var_decl, .local_var_decl, .global_var_decl => {
                const value = f.tree.fullVarDecl(member).?.ast.init_node.unwrap() orelse continue;
                var buffer: [2]Node.Index = undefined;
                const decl = f.tree.fullContainerDecl(&buffer, value) orelse continue;
                try f.container(decl.ast.members);
            },
            else => {},
        };
    }

    /// Checks the function `node`, a member of the container whose members
    /// are `members`, if it is checked (annotations spec, "Which functions
    /// are checked"). A `trusted` function is not, whatever else annotates
    /// it, and neither is one with a malformed block before or in it, since
    /// its parse error is reported and what depends on it cannot be checked.
    fn function(f: File, node: Node.Index, members: []const Node.Index) Allocator.Error!void {
        const first = f.tree.firstToken(node);
        const last = f.tree.lastToken(node);
        const start = f.tree.tokenStart(first);
        const end = f.tree.tokenStart(last) + f.tree.tokenSlice(last).len;
        var checked = f.file_wide;
        for (f.blocks) |block| {
            const attached = block.token == first;
            if (!attached and (block.start < start or block.start >= end)) continue;
            if (block.malformed) return;
            if (!attached) continue;
            if (block.word == .trusted) return;
            checked = true;
        }
        if (!checked) return;
        // The words that change how a function is checked come in later
        // tasks; until then each is an error, and a proof's body is not
        // checked as code.
        var proof = false;
        for (f.blocks) |block| {
            if (block.token != first) continue;
            const word = block.word orelse continue;
            switch (word) {
                .check => {},
                .trusted, .invariant => unreachable,
                .ensures, .decreases => try f.fail(wordOffset(f.tree.source, block.start), "unsupported construct: '{t}'", .{word}),
                .law, .lemma, .spec => {
                    try f.fail(wordOffset(f.tree.source, block.start), "unsupported construct: '{t}'", .{word});
                    proof = true;
                },
            }
        }
        if (proof) return;
        var function_arena = std.heap.ArenaAllocator.init(f.gpa);
        defer function_arena.deinit();
        var c: Core = .init(function_arena.allocator());
        var t: Translation = .{ .file = f, .c = &c, .node = node, .container = members, .start = start, .end = end };
        t.run() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported => {},
        };
    }

    fn fail(f: File, offset: usize, comptime format: []const u8, args: anytype) Allocator.Error!void {
        const text = try std.fmt.allocPrint(f.arena, format, args);
        try f.messages.append(f.arena, .{ .kind = .@"error", .offset = offset, .text = text });
    }
};

/// The offset of the text after the `//@` that starts at `start`.
fn wordOffset(text: []const u8, start: usize) usize {
    var i = start + 3;
    while (i < text.len and text[i] == ' ') i += 1;
    return i;
}

/// A Zig integer type, as the range of its values.
const Int = struct {
    /// As the source spells it, such as `u32` or `usize`.
    name: []const u8,
    min: i128,
    max: i128,

    /// The integer type called `name`, if it has at most 64 bits. `usize`
    /// and `isize` have 64.
    fn named(name: []const u8) ?Int {
        if (std.mem.eql(u8, name, "usize")) return .bits(name, false, 64);
        if (std.mem.eql(u8, name, "isize")) return .bits(name, true, 64);
        if (name.len < 2 or (name[0] != 'u' and name[0] != 'i')) return null;
        const n = std.fmt.parseInt(u7, name[1..], 10) catch return null;
        if (n == 0 or n > 64 or name[1] == '0') return null;
        return .bits(name, name[0] == 'i', n);
    }

    fn bits(name: []const u8, signed: bool, n: u7) Int {
        const one: i128 = 1;
        return if (signed)
            .{ .name = name, .min = -(one << (n - 1)), .max = (one << (n - 1)) - 1 }
        else
            .{ .name = name, .min = 0, .max = (one << n) - 1 };
    }

    /// Whether every value of `a` is a value of `b`.
    fn within(a: Int, b: Int) bool {
        return b.min <= a.min and a.max <= b.max;
    }
};

const usize_type: Int = .bits("usize", false, 64);

/// The Zig type of a value the body computes.
const Type = union(enum) {
    int: Int,
    comptime_int,
    bool,
    /// `f32` or `f64`, opaque.
    float: Float,
    /// `[]T` or `[]const T`.
    slice: Slice,
    /// `[n]T`, with `n` a literal.
    array: Array,
    void,
    /// An exhaustive `enum` the file declares, as a sum of unit variants.
    enumeration: Enum,

    const Float = struct { name: []const u8, bits: u8 };
    const Slice = struct { name: []const u8, elem: *const Type, mutable: bool };
    const Array = struct { name: []const u8, len: u64, elem: *const Type };
    /// `node` is the `enum` container, which tells enums apart.
    const Enum = struct { name: []const u8, node: Node.Index, variants: []const []const u8 };

    /// Whether Zig coerces a value of type `from` to type `to`, as far as
    /// the translation goes: a literal only to an integer type, and a float
    /// to no other width.
    fn coerces(from: Type, to: Type) bool {
        return switch (from) {
            .comptime_int => to == .comptime_int or to == .int,
            .int => |a| to == .int and a.within(to.int),
            .bool => to == .bool,
            .float => |a| to == .float and a.bits == to.float.bits,
            .slice => |a| to == .slice and (a.mutable or !to.slice.mutable) and a.elem.same(to.slice.elem.*),
            .array => |a| to == .array and a.len == to.array.len and a.elem.same(to.array.elem.*),
            .void => to == .void,
            .enumeration => |a| to == .enumeration and a.node == to.enumeration.node,
        };
    }

    /// Whether `a` and `b` have the same values, as the element types of
    /// slices or arrays that coerce must.
    fn same(a: Type, b: Type) bool {
        return a.coerces(b) and b.coerces(a);
    }

    fn name(ty: Type) []const u8 {
        return switch (ty) {
            .int => |int| int.name,
            .comptime_int => "comptime_int",
            .bool => "bool",
            .void => "void",
            inline .float, .slice, .array, .enumeration => |x| x.name,
        };
    }
};

/// A value the body computes: a literal, or the binder that holds it, by
/// de Bruijn level, so that it can be named at any depth.
const Operand = union(enum) { int: i128, boolean: bool, level: u32 };

const Value = struct {
    operand: Operand,
    ty: Type,

    /// Whether Zig coerces `v` to type `to`: by its type, or, for an
    /// integer Zig knows at compile time, such as an array's length, by
    /// its value.
    fn coerces(v: Value, to: Type) bool {
        if (v.operand == .int and to == .int) return to.int.min <= v.operand.int and v.operand.int <= to.int.max;
        return v.ty.coerces(to);
    }
};

/// A binder of the term, outermost first.
const Binder = struct {
    /// `branch` stands for the payload binder of a prong of a `switch` in
    /// the core, while the prong is translated.
    kind: enum { lambda, let, branch },
    multiplicity: Multiplicity,
    name: []const u8,
    /// A lambda's parameter type, or a `let`'s value, at the binder's depth.
    /// Undefined for a `branch`, which the `switch` binds itself.
    term: Term,
};

/// What a hole claims and where, for its error.
const Obligation = struct {
    /// The offset of the operation's token.
    offset: usize,
    /// The claim in Zig syntax, such as `a + b <= 255`.
    claim: []const u8,
    /// The kind of obligation, such as `u8 overflow`.
    kind: []const u8,
};

/// A parameter, `const` or `var` in scope, by the value it names now.
const Local = struct { name: []const u8, value: Value, mutable: bool };

/// A function of the file that the body calls, bound by a lambda of its
/// signature's type.
const Callee = struct { name: []const u8, level: u32, params: []const Type, ret: Type };

/// Statements left to translate: those of a block, then those after it.
const Frame = struct { statements: []const Node.Index, next: ?*const Frame };

/// What a path does once its condition is decided: run statements, decide
/// another condition, yield a value of an `if` or `switch`, or yield a bool.
const K = union(enum) {
    frame: Frame,
    cond: struct { cond: Cond, then: *const K, @"else": *const K },
    value: struct { node: Node.Index, ty: Type, mode: Mode },
    boolean: bool,
};

const k_true: K = .{ .boolean = true };
const k_false: K = .{ .boolean = false };

/// A condition: a Zig expression, a comparison of two integers, or all or
/// any of several, as a prong of a `switch` on an integer tests.
const Cond = union(enum) { expr: Node.Index, compare: Compare, all: []const Cond, any: []const Cond };

/// `decide(a, b)`, with its prongs swapped if `negate`.
const Compare = struct { decide: core.Builtin, a: Value, b: Value, negate: bool = false };

/// How a mismatched type is reported: plainly, or as a `return` at its
/// token.
const Mode = union(enum) { plain, @"return": Ast.TokenIndex };

/// What the prongs of an `if` or `switch` do: run statements and then
/// those of the frame, or yield a value of type `ty`.
const ArmMode = union(enum) { statement: *const Frame, value: struct { ty: Type, mode: Mode } };

/// A comparison: known, a decision on integers, or a bool to switch on.
const Comparison = union(enum) { known: bool, decide: Compare, boolean: struct { value: Value, negate: bool } };

/// The translation of one function.
const Translation = struct {
    file: File,
    c: *Core,
    /// The function's `fn_decl`, the members of its container, and its byte
    /// range in the file.
    node: Node.Index,
    container: []const Node.Index,
    start: usize,
    end: usize,
    fn_token: Ast.TokenIndex = undefined,
    return_type: Type = undefined,
    /// The core type of the return type, which each prong of a statement
    /// returns.
    return_motive: Term = undefined,
    binders: std.ArrayList(Binder) = .empty,
    /// Searched from the end, so that the latest declaration wins.
    locals: std.ArrayList(Local) = .empty,
    callees: std.ArrayList(Callee) = .empty,
    /// What each hole claims, by hole number.
    obligations: std.ArrayList(Obligation) = .empty,

    /// `Unsupported` means the error is reported and the translation ends.
    const Error = Allocator.Error || error{Unsupported};

    fn run(t: *Translation) Error!void {
        const tree = t.file.tree;
        var proto_buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&proto_buffer, t.node).?;
        t.fn_token = proto.ast.fn_token;
        const body = tree.nodeData(t.node).node_and_node[1];
        try t.scanCallees(body);
        var params = proto.iterate(&tree);
        while (params.next()) |param| try t.parameter(param);
        t.return_type = try t.returnType(proto);
        t.return_motive = try t.coreType(t.return_type);
        const term = try t.sequence(.{ .statements = try t.statements(body), .next = null });
        try t.noBlockAt(tree.lastToken(body));
        try t.finish(term);
    }

    /// Binds each function of the file that the body calls by name, if the
    /// translation supports its signature; a call to any other function is
    /// an error where it is made.
    fn scanCallees(t: *Translation, body: Node.Index) Allocator.Error!void {
        const tree = t.file.tree;
        var token = tree.firstToken(body);
        const last = tree.lastToken(body);
        while (token < last) : (token += 1) {
            if (tree.tokenTag(token) != .identifier or tree.tokenTag(token + 1) != .l_paren) continue;
            const before = tree.tokenTag(token - 1);
            if (before == .period or before == .keyword_fn) continue;
            const name = tree.tokenSlice(token);
            if (t.findCallee(name) != null) continue;
            const decl = t.findFunction(name) orelse continue;
            try t.callee(name, decl);
        }
    }

    fn callee(t: *Translation, name: []const u8, decl: Node.Index) Allocator.Error!void {
        const tree = t.file.tree;
        var buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, decl).?;
        var params: std.ArrayList(Type) = .empty;
        var it = proto.iterate(&tree);
        while (it.next()) |param| {
            if (param.comptime_noalias != null or param.anytype_ellipsis3 != null) return;
            const ty = try t.typeOf(param.type_expr orelse return) orelse return;
            try params.append(t.c.arena, ty);
        }
        const ret_node = proto.ast.return_type.unwrap() orelse return;
        if (tree.tokenTag(tree.firstToken(ret_node) - 1) == .bang) return;
        const ret = try t.typeOf(ret_node) orelse return;
        var ty = try t.refined(ret);
        var i = params.items.len;
        while (i > 0) {
            i -= 1;
            ty = try t.c.pi(.many, "_", try t.coreType(params.items[i]), ty);
        }
        const level = try t.bind(.lambda, .many, name, ty);
        try t.callees.append(t.c.arena, .{ .name = name, .level = level, .params = params.items, .ret = ret });
    }

    fn findCallee(t: *Translation, name: []const u8) ?Callee {
        for (t.callees.items) |c| {
            if (std.mem.eql(u8, c.name, name)) return c;
        }
        return null;
    }

    /// The function called `name` in the function's container or at the
    /// top of the file.
    fn findFunction(t: *Translation, name: []const u8) ?Node.Index {
        const tree = t.file.tree;
        for ([_][]const Node.Index{ t.container, tree.rootDecls() }) |members| {
            for (members) |member| {
                if (tree.nodeTag(member) != .fn_decl) continue;
                var buffer: [1]Node.Index = undefined;
                const token = tree.fullFnProto(&buffer, member).?.name_token orelse continue;
                if (std.mem.eql(u8, tree.tokenSlice(token), name)) return member;
            }
        }
        return null;
    }

    /// The exhaustive enum called `name` in the function's container or at
    /// the top of the file.
    fn findEnum(t: *Translation, name: []const u8) Allocator.Error!?Type.Enum {
        const tree = t.file.tree;
        for ([_][]const Node.Index{ t.container, tree.rootDecls() }) |members| {
            for (members) |member| {
                const decl = tree.fullVarDecl(member) orelse continue;
                if (!std.mem.eql(u8, tree.tokenSlice(decl.ast.mut_token + 1), name)) continue;
                const init = decl.ast.init_node.unwrap() orelse return null;
                var buffer: [2]Node.Index = undefined;
                const container = tree.fullContainerDecl(&buffer, init) orelse return null;
                if (tree.tokenTag(container.ast.main_token) != .keyword_enum) return null;
                var variants: std.ArrayList([]const u8) = .empty;
                for (container.ast.members) |m| {
                    const field = tree.fullContainerField(m) orelse continue;
                    const variant = tree.tokenSlice(field.ast.main_token);
                    if (std.mem.eql(u8, variant, "_")) return null;
                    try variants.append(t.c.arena, variant);
                }
                return .{ .name = name, .node = init, .variants = variants.items };
            }
        }
        return null;
    }

    /// Binds a parameter, followed by two erased ones whose types are the
    /// bounds of an integer's value or of a slice's length.
    fn parameter(t: *Translation, param: Ast.full.FnProto.Param) Error!void {
        const tree = t.file.tree;
        if (param.comptime_noalias) |token| return t.unsupportedAt(token, "'{s}' parameter", .{tree.tokenSlice(token)});
        if (param.anytype_ellipsis3) |token| return t.unsupportedAt(token, "'{s}' parameter", .{tree.tokenSlice(token)});
        const type_expr = param.type_expr.?;
        const ty = try t.typeOf(type_expr) orelse return t.unsupportedType(type_expr);
        const name = if (param.name_token) |token| tree.tokenSlice(token) else "_";
        const level = try t.bind(.lambda, .many, name, try t.coreType(ty));
        const x: Operand = .{ .level = level };
        try t.locals.append(t.c.arena, .{ .name = name, .value = .{ .operand = x, .ty = ty }, .mutable = false });
        const range: Int = switch (ty) {
            .int => |int| int,
            .slice => usize_type,
            else => return,
        };
        _ = try t.bind(.lambda, .zero, "_", try t.call(.le, &.{ try t.c.int(range.min), try t.bounded(x, ty) }));
        _ = try t.bind(.lambda, .zero, "_", try t.call(.le, &.{ try t.bounded(x, ty), try t.c.int(range.max) }));
    }

    /// The integer a parameter's range bounds, at the current depth: the
    /// parameter `x` itself, or the length of the slice `x`.
    fn bounded(t: *Translation, x: Operand, ty: Type) Allocator.Error!Term {
        return switch (ty) {
            .slice => |slice| t.call(.len, &.{ try t.coreType(slice.elem.*), try t.ref(x) }),
            else => t.ref(x),
        };
    }

    fn returnType(t: *Translation, proto: Ast.full.FnProto) Error!Type {
        const tree = t.file.tree;
        const node = proto.ast.return_type.unwrap().?;
        const before = tree.firstToken(node) - 1;
        if (tree.tokenTag(before) == .bang) return t.unsupportedAt(before, "type '!{s}'", .{t.text(node)});
        return try t.typeOf(node) orelse t.unsupportedType(node);
    }

    /// The type the type expression `node` names, if the translation
    /// supports it.
    fn typeOf(t: *Translation, node: Node.Index) Allocator.Error!?Type {
        const tree = t.file.tree;
        switch (tree.nodeTag(node)) {
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (Int.named(name)) |int| return .{ .int = int };
                if (std.mem.eql(u8, name, "bool")) return .bool;
                if (std.mem.eql(u8, name, "void")) return .void;
                if (std.mem.eql(u8, name, "f32")) return .{ .float = .{ .name = name, .bits = 32 } };
                if (std.mem.eql(u8, name, "f64")) return .{ .float = .{ .name = name, .bits = 64 } };
                if (try t.findEnum(name)) |e| return .{ .enumeration = e };
                return null;
            },
            .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range => {
                const ptr = tree.fullPtrType(node).?;
                if (ptr.size != .slice or ptr.ast.sentinel != .none or ptr.ast.align_node != .none or
                    ptr.ast.addrspace_node != .none or ptr.allowzero_token != null or ptr.volatile_token != null) return null;
                const elem = try t.typeOf(ptr.ast.child_type) orelse return null;
                return .{ .slice = .{ .name = t.text(node), .elem = try t.typePointer(elem), .mutable = ptr.const_token == null } };
            },
            .array_type, .array_type_sentinel => {
                const array = tree.fullArrayType(node).?;
                if (array.ast.sentinel != .none or tree.nodeTag(array.ast.elem_count) != .number_literal) return null;
                const len = switch (std.zig.parseNumberLiteral(tree.tokenSlice(tree.nodeMainToken(array.ast.elem_count)))) {
                    .int => |n| n,
                    else => return null,
                };
                const elem = try t.typeOf(array.ast.elem_type) orelse return null;
                return .{ .array = .{ .name = t.text(node), .len = len, .elem = try t.typePointer(elem) } };
            },
            else => return null,
        }
    }

    fn typePointer(t: *Translation, ty: Type) Allocator.Error!*const Type {
        const p = try t.c.arena.create(Type);
        p.* = ty;
        return p;
    }

    /// The core type of the values of `ty`, a closed term.
    fn coreType(t: *Translation, ty: Type) Allocator.Error!Term {
        return switch (ty) {
            .int, .comptime_int => t.c.builtin(.Int),
            .bool => t.c.builtin(.Bool),
            .float => |float| t.call(.Float, &.{try t.c.int(float.bits)}),
            .slice => |slice| t.call(if (slice.mutable) .Slice else .SliceConst, &.{try t.coreType(slice.elem.*)}),
            .array => |array| t.call(.Array, &.{ try t.c.int(array.len), try t.coreType(array.elem.*) }),
            .void => t.c.recordType(&.{}),
            .enumeration => |e| {
                const variants = try t.c.arena.alloc(core.Field, e.variants.len);
                for (e.variants, variants) |name, *v| v.* = .{ .name = name, .term = try t.c.recordType(&.{}) };
                return t.c.sumType(variants);
            },
        };
    }

    /// The property of the values of `ty` that a join keeps, a closed term:
    /// the range of an integer, or of a slice's length. Null if there is
    /// none.
    fn predicate(t: *Translation, ty: Type) Allocator.Error!?Term {
        const r = try t.c.variable(0);
        const x, const range = switch (ty) {
            .int => |int| .{ r, int },
            .slice => |slice| .{ try t.call(.len, &.{ try t.coreType(slice.elem.*), r }), usize_type },
            else => return null,
        };
        const fields = try t.c.arena.dupe(core.Field, &.{
            .{ .name = "low", .term = try t.call(.le, &.{ try t.c.int(range.min), x }) },
            .{ .name = "high", .term = try t.call(.le, &.{ x, try t.c.int(range.max) }) },
        });
        return try t.c.lambda("r", try t.c.recordType(fields));
    }

    /// The core type of a joined value of `ty`: a `Subset` by its
    /// predicate, if it has one.
    fn refined(t: *Translation, ty: Type) Allocator.Error!Term {
        const p = try t.predicate(ty) orelse return t.coreType(ty);
        return t.call(.Subset, &.{ try t.coreType(ty), p });
    }

    /// Binds `term`, of type `refined(ty)`, and its value and proof.
    fn unpack(t: *Translation, term: Term, ty: Type) Allocator.Error!Value {
        const s: Operand = .{ .level = try t.bind(.let, .many, "_", term) };
        const p = try t.predicate(ty) orelse return .{ .operand = s, .ty = ty };
        const a = try t.coreType(ty);
        _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ a, p, try t.ref(s) }));
        const v = try t.bind(.let, .many, "_", try t.call(.value, &.{ a, p, try t.ref(s) }));
        return .{ .operand = .{ .level = v }, .ty = ty };
    }

    /// Translates statements until one returns, and wraps the `let`s they
    /// bind around what it returns.
    fn sequence(t: *Translation, start: Frame) Error!Term {
        const mark = t.binders.items.len;
        var frame = start;
        while (true) {
            if (frame.statements.len == 0) {
                const next = frame.next orelse return t.close(mark, try t.fallOff());
                frame = next.*;
                continue;
            }
            const rest = try t.framePointer(.{ .statements = frame.statements[1..], .next = frame.next });
            if (try t.statement(frame.statements[0], rest)) |term| return t.close(mark, term);
            frame = rest.*;
        }
    }

    /// The end of a function's body: the end of a `void` function returns.
    fn fallOff(t: *Translation) Error!Term {
        if (t.return_type == .void) return t.unit();
        return t.unsupportedAt(t.fn_token, "function without 'return'", .{});
    }

    fn unit(t: *Translation) Allocator.Error!Term {
        return t.c.ann(try t.c.record(&.{}), try t.c.recordType(&.{}));
    }

    /// Translates the statement `node`, followed by `rest`. Returns the
    /// rest of the function's term if the statement translates it, as a
    /// `return` or a branch does, or null to go on with `rest`.
    fn statement(t: *Translation, node: Node.Index, rest: *const Frame) Error!?Term {
        const tree = t.file.tree;
        try t.noBlockAt(tree.firstToken(node));
        switch (tree.nodeTag(node)) {
            .@"return" => {
                const operand = tree.nodeData(node).opt_node.unwrap() orelse {
                    if (t.return_type == .void) return try t.unit();
                    return t.unsupported(node);
                };
                const value = try t.expressionAs(operand, t.return_type, .{ .@"return" = tree.nodeMainToken(node) });
                return try t.ref(value.operand);
            },
            .simple_var_decl, .aligned_var_decl, .local_var_decl, .global_var_decl => {
                const decl = tree.fullVarDecl(node).?;
                if (decl.comptime_token) |token| return t.unsupportedAt(token, "'comptime' declaration", .{});
                if (decl.ast.align_node != .none or decl.ast.addrspace_node != .none or decl.ast.section_node != .none) return t.unsupported(node);
                const init = decl.ast.init_node.unwrap() orelse return t.unsupported(node);
                if (tree.nodeTag(init) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(init)), "undefined"))
                    return t.unsupportedAt(tree.nodeMainToken(init), "'undefined'", .{});
                const mutable = tree.tokenTag(decl.ast.mut_token) == .keyword_var;
                const value = if (decl.ast.type_node.unwrap()) |type_node| value: {
                    const ty = try t.typeOf(type_node) orelse return t.unsupportedType(type_node);
                    break :value try t.expressionAs(init, ty, .plain);
                } else try t.expression(init);
                if (mutable and value.ty == .comptime_int) return t.unsupportedAt(decl.ast.mut_token, "'var' of type 'comptime_int'", .{});
                try t.locals.append(t.c.arena, .{ .name = tree.tokenSlice(decl.ast.mut_token + 1), .value = value, .mutable = mutable });
                return null;
            },
            .assign => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                if (tree.nodeTag(lhs) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), "_")) {
                    _ = try t.expression(rhs);
                    return null;
                }
                const index = try t.assignee(lhs);
                const value = try t.expressionAs(rhs, t.locals.items[index].value.ty, .plain);
                t.locals.items[index].value = value;
                return null;
            },
            .assign_add, .assign_div => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const index = try t.assignee(lhs);
                const old = t.locals.items[index].value;
                const operand = try t.expression(rhs);
                const result = if (tree.nodeTag(node) == .assign_add)
                    try t.add(node, old, operand, try std.fmt.allocPrint(t.file.arena, "{s} + {s}", .{ t.text(lhs), t.text(rhs) }))
                else
                    try t.divide(node, old, operand);
                if (!result.coerces(old.ty)) return t.unsupportedAt(tree.nodeMainToken(node), "'{s}' where '{s}' is expected", .{ result.ty.name(), old.ty.name() });
                t.locals.items[index].value = .{ .operand = result.operand, .ty = old.ty };
                return null;
            },
            .if_simple, .@"if" => {
                const full = tree.fullIf(node).?;
                if (full.payload_token orelse full.error_token) |token| return t.unsupportedAt(token, "capture", .{});
                const yes = try t.kPointer(.{ .frame = .{ .statements = try t.one(full.ast.then_expr), .next = rest } });
                const else_statements = if (full.ast.else_expr.unwrap()) |e| try t.one(e) else &.{};
                const no = try t.kPointer(.{ .frame = .{ .statements = else_statements, .next = rest } });
                return try t.branch(.{ .expr = full.ast.cond_expr }, yes, no, t.return_motive);
            },
            .@"switch", .switch_comma => return try t.switchNode(node, .{ .statement = rest }),
            .call_one, .call_one_comma, .call, .call_comma => {
                _ = try t.callExpression(node);
                return null;
            },
            .block_two, .block_two_semicolon, .block, .block_semicolon => {
                const lbrace = tree.nodeMainToken(node);
                if (tree.tokenTag(lbrace - 1) == .colon) return t.unsupportedAt(lbrace - 2, "labeled block", .{});
                try t.noBlockAt(tree.lastToken(node));
                return try t.sequence(.{ .statements = try t.statements(node), .next = rest });
            },
            else => return t.unsupported(node),
        }
    }

    /// The index of the local that `node` assigns to.
    fn assignee(t: *Translation, node: Node.Index) Error!usize {
        const tree = t.file.tree;
        if (tree.nodeTag(node) != .identifier) return t.unsupported(node);
        const name = tree.tokenSlice(tree.nodeMainToken(node));
        const index = t.localIndex(name) orelse return t.unsupported(node);
        if (!t.locals.items[index].mutable) return t.unsupportedAt(tree.nodeMainToken(node), "assignment to '{s}'", .{name});
        return index;
    }

    fn localIndex(t: *Translation, name: []const u8) ?usize {
        var i = t.locals.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, t.locals.items[i].name, name)) return i;
        }
        return null;
    }

    /// Decides `cond`, then goes on with `yes` or `no`, each in a prong
    /// whose type is `motive`.
    fn branch(t: *Translation, cond: Cond, yes: *const K, no: *const K, motive: Term) Error!Term {
        switch (cond) {
            .expr => |node| return t.branchExpr(node, yes, no, motive),
            .compare => |cmp| return t.decide(cmp, yes, no, motive),
            .all => |conds| {
                if (conds.len == 0) return t.runK(yes, motive);
                if (conds.len == 1) return t.branch(conds[0], yes, no, motive);
                const rest = try t.kPointer(.{ .cond = .{ .cond = .{ .all = conds[1..] }, .then = yes, .@"else" = no } });
                return t.branch(conds[0], rest, no, motive);
            },
            .any => |conds| {
                if (conds.len == 0) return t.runK(no, motive);
                if (conds.len == 1) return t.branch(conds[0], yes, no, motive);
                const rest = try t.kPointer(.{ .cond = .{ .cond = .{ .any = conds[1..] }, .then = yes, .@"else" = no } });
                return t.branch(conds[0], yes, rest, motive);
            },
        }
    }

    fn branchExpr(t: *Translation, node: Node.Index, yes: *const K, no: *const K, motive: Term) Error!Term {
        const tree = t.file.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.branchExpr(tree.nodeData(node).node_and_token[0], yes, no, motive),
            .bool_not => return t.branchExpr(tree.nodeData(node).node, no, yes, motive),
            .bool_and => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const k = try t.kPointer(.{ .cond = .{ .cond = .{ .expr = rhs }, .then = yes, .@"else" = no } });
                return t.branchExpr(lhs, k, no, motive);
            },
            .bool_or => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const k = try t.kPointer(.{ .cond = .{ .cond = .{ .expr = rhs }, .then = yes, .@"else" = no } });
                return t.branchExpr(lhs, yes, k, motive);
            },
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal => {
                const mark = t.binders.items.len;
                const term = switch (try t.comparison(node)) {
                    .known => |holds| try t.runK(if (holds) yes else no, motive),
                    .decide => |cmp| try t.decide(cmp, yes, no, motive),
                    .boolean => |b| if (b.negate) try t.branchBool(b.value, no, yes, motive) else try t.branchBool(b.value, yes, no, motive),
                };
                return t.close(mark, term);
            },
            else => {
                const mark = t.binders.items.len;
                const value = try t.expressionAs(node, .bool, .plain);
                return t.close(mark, try t.branchBool(value, yes, no, motive));
            },
        }
    }

    /// Translates the operands of the comparison `node`.
    fn comparison(t: *Translation, node: Node.Index) Error!Comparison {
        const tree = t.file.tree;
        const tag = tree.nodeTag(node);
        const lhs, const rhs = tree.nodeData(node).node_and_node;
        const lhs_literal = tree.nodeTag(lhs) == .enum_literal;
        const rhs_literal = tree.nodeTag(rhs) == .enum_literal;
        var a: Value = undefined;
        var b: Value = undefined;
        if (lhs_literal and rhs_literal) {
            return t.unsupportedAt(tree.nodeMainToken(node), "'{s}' on two enum literals", .{tree.tokenSlice(tree.nodeMainToken(node))});
        } else if (lhs_literal) {
            b = try t.expression(rhs);
            a = try t.expressionAs(lhs, b.ty, .plain);
        } else if (rhs_literal) {
            a = try t.expression(lhs);
            b = try t.expressionAs(rhs, a.ty, .plain);
        } else {
            a = try t.expression(lhs);
            b = try t.expression(rhs);
        }
        const numeric = (a.ty == .int or a.ty == .comptime_int) and (b.ty == .int or b.ty == .comptime_int);
        if (numeric) return .{ .decide = switch (tag) {
            .less_than => .{ .decide = .decideLt, .a = a, .b = b },
            .less_or_equal => .{ .decide = .decideLe, .a = a, .b = b },
            .greater_than => .{ .decide = .decideLt, .a = b, .b = a },
            .greater_or_equal => .{ .decide = .decideLe, .a = b, .b = a },
            .equal_equal => .{ .decide = .decideEq, .a = a, .b = b },
            .bang_equal => .{ .decide = .decideEq, .a = a, .b = b, .negate = true },
            else => unreachable,
        } };
        if (tag != .equal_equal and tag != .bang_equal) return t.mismatch(node, a.ty, b.ty);
        const negate = tag == .bang_equal;
        if (a.ty == .bool and b.ty == .bool) {
            if (a.operand == .boolean and b.operand == .boolean) return .{ .known = (a.operand.boolean == b.operand.boolean) != negate };
            return .{ .boolean = .{ .value = try t.sumEquality(a, b, &.{ "false", "true" }), .negate = negate } };
        }
        if (a.ty == .enumeration and a.ty.coerces(b.ty))
            return .{ .boolean = .{ .value = try t.sumEquality(a, b, a.ty.enumeration.variants), .negate = negate } };
        return t.mismatch(node, a.ty, b.ty);
    }

    /// Whether `a` and `b`, of a sum type with unit variants `variants`, are
    /// the same variant, as a bound bool.
    fn sumEquality(t: *Translation, a: Value, b: Value, variants: []const []const u8) Allocator.Error!Value {
        const bool_type = try t.c.builtin(.Bool);
        const outer = try t.c.arena.alloc(core.Branch, variants.len);
        for (variants, outer, 0..) |va, *ob, i| {
            _ = try t.bind(.branch, .many, "_", undefined);
            const inner = try t.c.arena.alloc(core.Branch, variants.len);
            for (variants, inner, 0..) |vb, *ib, j| ib.* = .{ .name = vb, .binder = "_", .body = try t.ref(.{ .boolean = i == j }) };
            ob.* = .{ .name = va, .binder = "_", .body = try t.c.match(.many, try t.ref(b.operand), "_", bool_type, inner) };
            t.pop();
        }
        const level = try t.bind(.let, .many, "_", try t.c.match(.many, try t.ref(a.operand), "_", bool_type, outer));
        return .{ .operand = .{ .level = level }, .ty = .bool };
    }

    /// Decides `cmp` with a `switch` on its decision, so that each prong
    /// has a proof of the comparison or of its negation.
    fn decide(t: *Translation, cmp: Compare, yes: *const K, no: *const K, motive: Term) Error!Term {
        const holds, const fails = if (cmp.negate) .{ no, yes } else .{ yes, no };
        if (cmp.a.operand == .int and cmp.b.operand == .int) {
            const x = cmp.a.operand.int;
            const y = cmp.b.operand.int;
            const known = switch (cmp.decide) {
                .decideLt => x < y,
                .decideLe => x <= y,
                .decideEq => x == y,
                else => unreachable,
            };
            return t.runK(if (known) holds else fails, motive);
        }
        const decision = try t.call(cmp.decide, &.{ try t.ref(cmp.a.operand), try t.ref(cmp.b.operand) });
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "false", .binder = "_", .body = try t.arm(fails, motive) },
            .{ .name = "true", .binder = "_", .body = try t.arm(holds, motive) },
        });
        return t.c.match(.many, decision, "_", motive, branches);
    }

    fn branchBool(t: *Translation, value: Value, yes: *const K, no: *const K, motive: Term) Error!Term {
        if (value.operand == .boolean) return t.runK(if (value.operand.boolean) yes else no, motive);
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "false", .binder = "_", .body = try t.arm(no, motive) },
            .{ .name = "true", .binder = "_", .body = try t.arm(yes, motive) },
        });
        return t.c.match(.many, try t.ref(value.operand), "_", motive, branches);
    }

    /// The prong of a `switch` in the core that goes on with `k`. A prong's
    /// assignments stay in it.
    fn arm(t: *Translation, k: *const K, motive: Term) Error!Term {
        const locals = try t.c.arena.dupe(Local, t.locals.items);
        _ = try t.bind(.branch, .many, "_", undefined);
        const body = try t.runK(k, motive);
        t.pop();
        t.locals.clearRetainingCapacity();
        try t.locals.appendSlice(t.c.arena, locals);
        return body;
    }

    fn runK(t: *Translation, k: *const K, motive: Term) Error!Term {
        return switch (k.*) {
            .frame => |frame| t.sequence(frame),
            .cond => |c| t.branch(c.cond, c.then, c.@"else", motive),
            .value => |v| t.joinArm(v.node, v.ty, v.mode),
            .boolean => |b| t.ref(.{ .boolean = b }),
        };
    }

    /// The `if` or `switch` `node`, or a prong of one, as a value of type
    /// `refined(ty)`.
    fn joinArm(t: *Translation, node: Node.Index, ty: Type, mode: Mode) Error!Term {
        const tree = t.file.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.joinArm(tree.nodeData(node).node_and_token[0], ty, mode),
            .@"if" => {
                const full = tree.fullIf(node).?;
                if (full.payload_token orelse full.error_token) |token| return t.unsupportedAt(token, "capture", .{});
                const yes = try t.kPointer(.{ .value = .{ .node = full.ast.then_expr, .ty = ty, .mode = mode } });
                const no = try t.kPointer(.{ .value = .{ .node = full.ast.else_expr.unwrap().?, .ty = ty, .mode = mode } });
                return t.branch(.{ .expr = full.ast.cond_expr }, yes, no, try t.refined(ty));
            },
            .if_simple => return t.unsupported(node),
            .@"switch", .switch_comma => return t.switchNode(node, .{ .value = .{ .ty = ty, .mode = mode } }),
            else => {
                const mark = t.binders.items.len;
                const value = try t.expressionAs(node, ty, mode);
                return t.close(mark, try t.refineValue(node, value, ty));
            },
        }
    }

    /// `value`, the prong `node` of a join, as a value of type
    /// `refined(ty)`, with a hole that claims its predicate.
    fn refineValue(t: *Translation, node: Node.Index, value: Value, ty: Type) Allocator.Error!Term {
        const p = try t.predicate(ty) orelse return t.ref(value.operand);
        const token = t.file.tree.firstToken(node);
        const kind = try std.fmt.allocPrint(t.file.arena, "{s} range", .{ty.name()});
        const proof = switch (ty) {
            .int => |int| try t.holeAt(token, "{d} <= {s} <= {d}", .{ int.min, t.text(node), int.max }, kind),
            .slice => try t.holeAt(token, "0 <= {s}.len <= {d}", .{ t.text(node), usize_type.max }, kind),
            else => unreachable,
        };
        return t.call(.refine, &.{ try t.coreType(ty), p, try t.ref(value.operand), proof });
    }

    /// `node` as a value of type `ty`, which Zig must coerce it to.
    fn expressionAs(t: *Translation, node: Node.Index, ty: Type, mode: Mode) Error!Value {
        const tree = t.file.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.expressionAs(tree.nodeData(node).node_and_token[0], ty, mode),
            .@"if", .if_simple, .@"switch", .switch_comma => return t.unpack(try t.joinArm(node, ty, mode), ty),
            .enum_literal => {
                if (ty != .enumeration) return t.unsupported(node);
                return t.enumValue(node, ty.enumeration, tree.tokenSlice(tree.nodeMainToken(node)));
            },
            else => {},
        }
        const value = try t.expression(node);
        if (!value.coerces(ty)) return switch (mode) {
            .plain => t.unsupportedAt(tree.firstToken(node), "'{s}' where '{s}' is expected", .{ value.ty.name(), ty.name() }),
            .@"return" => |token| t.unsupportedAt(token, "'return' of '{s}' from a function returning '{s}'", .{ value.ty.name(), ty.name() }),
        };
        return .{ .operand = value.operand, .ty = ty };
    }

    fn expression(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.file.tree;
        switch (tree.nodeTag(node)) {
            .number_literal, .char_literal => return t.literal(node),
            .negation => switch (tree.nodeTag(tree.nodeData(node).node)) {
                .number_literal, .char_literal => return t.literal(node),
                else => return t.unsupported(node),
            },
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (t.localIndex(name)) |index| return t.locals.items[index].value;
                if (std.mem.eql(u8, name, "true")) return .{ .operand = .{ .boolean = true }, .ty = .bool };
                if (std.mem.eql(u8, name, "false")) return .{ .operand = .{ .boolean = false }, .ty = .bool };
                return t.unsupported(node);
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                if (tree.nodeTag(lhs) == .identifier) {
                    const name = tree.tokenSlice(tree.nodeMainToken(lhs));
                    if (t.localIndex(name) == null) {
                        if (try t.findEnum(name)) |e| return t.enumValue(node, e, tree.tokenSlice(field));
                    }
                }
                if (!std.mem.eql(u8, tree.tokenSlice(field), "len")) return t.unsupported(node);
                const value = try t.expression(lhs);
                switch (value.ty) {
                    .slice => |slice| {
                        const len = try t.bind(.let, .many, "_", try t.call(.len, &.{ try t.coreType(slice.elem.*), try t.ref(value.operand) }));
                        return .{ .operand = .{ .level = len }, .ty = .{ .int = usize_type } };
                    },
                    // Zig knows an array's length at compile time.
                    .array => |array| return .{ .operand = .{ .int = array.len }, .ty = .{ .int = usize_type } },
                    else => return t.unsupported(node),
                }
            },
            .grouped_expression => return t.expression(tree.nodeData(node).node_and_token[0]),
            .add => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                return t.add(node, try t.expression(lhs), try t.expression(rhs), t.text(node));
            },
            .div => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                return t.divide(node, try t.expression(lhs), try t.expression(rhs));
            },
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or, .bool_not => {
                const term = try t.branch(.{ .expr = node }, &k_true, &k_false, try t.c.builtin(.Bool));
                return .{ .operand = .{ .level = try t.bind(.let, .many, "_", term) }, .ty = .bool };
            },
            .@"if", .if_simple, .@"switch", .switch_comma => return t.expressionAs(node, try t.joinTypeOf(node), .plain),
            .call_one, .call_one_comma, .call, .call_comma => return t.callExpression(node),
            else => return t.unsupported(node),
        }
    }

    /// The integer literal `node`: a number, a char, or a negated one.
    fn literalInt(t: *Translation, node: Node.Index) Error!i128 {
        const tree = t.file.tree;
        const slice = tree.tokenSlice(tree.nodeMainToken(node));
        switch (tree.nodeTag(node)) {
            .number_literal => switch (std.zig.parseNumberLiteral(slice)) {
                .int => |n| return n,
                else => {},
            },
            .char_literal => switch (std.zig.parseCharLiteral(slice)) {
                .success => |c| return c,
                .failure => {},
            },
            .negation => return -(try t.literalInt(tree.nodeData(node).node)),
            else => {},
        }
        return t.unsupported(node);
    }

    /// The variant `variant` of the enum `e`.
    fn enumValue(t: *Translation, node: Node.Index, e: Type.Enum, variant: []const u8) Error!Value {
        for (e.variants) |v| {
            if (std.mem.eql(u8, v, variant)) break;
        } else return t.unsupported(node);
        const ty: Type = .{ .enumeration = e };
        const injected = try t.c.ann(try t.c.inject(variant, try t.c.record(&.{})), try t.coreType(ty));
        return .{ .operand = .{ .level = try t.bind(.let, .many, "_", injected) }, .ty = ty };
    }

    /// The type of the `if` or `switch` `node` by Zig's peer type
    /// resolution of its prongs.
    fn joinTypeOf(t: *Translation, node: Node.Index) Error!Type {
        const ty = try t.joinOf(node) orelse return t.unsupported(node);
        if (ty == .comptime_int) {
            const main = t.file.tree.nodeMainToken(node);
            return t.unsupportedAt(main, "'{s}' of type 'comptime_int'", .{t.file.tree.tokenSlice(main)});
        }
        return ty;
    }

    fn joinOf(t: *Translation, node: Node.Index) Error!?Type {
        const tree = t.file.tree;
        var prongs: std.ArrayList(Node.Index) = .empty;
        switch (tree.nodeTag(node)) {
            .@"if" => {
                const full = tree.fullIf(node).?;
                try prongs.appendSlice(t.c.arena, &.{ full.ast.then_expr, full.ast.else_expr.unwrap().? });
            },
            .@"switch", .switch_comma => for (tree.fullSwitch(node).?.ast.cases) |case| {
                try prongs.append(t.c.arena, tree.fullSwitchCase(case).?.ast.target_expr);
            },
            else => return t.unsupported(node),
        }
        var joined: ?Type = null;
        for (prongs.items) |prong| {
            const ty = try t.prongType(prong) orelse continue;
            const j = joined orelse {
                joined = ty;
                continue;
            };
            joined = if (ty.coerces(j)) j else if (j.coerces(ty)) ty else return t.mismatch(node, j, ty);
        }
        return joined;
    }

    /// The type of the prong `node` on its own, or null if it takes the
    /// type of the others, as an enum literal does. Translates it and then
    /// drops what that bound.
    fn prongType(t: *Translation, node: Node.Index) Error!?Type {
        const tree = t.file.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.prongType(tree.nodeData(node).node_and_token[0]),
            .enum_literal => return null,
            .@"if", .if_simple, .@"switch", .switch_comma => return t.joinOf(node),
            else => {},
        }
        const binders = t.binders.items.len;
        const obligations = t.obligations.items.len;
        const holes = t.c.holes;
        const value = try t.expression(node);
        t.binders.shrinkRetainingCapacity(binders);
        t.obligations.shrinkRetainingCapacity(obligations);
        t.c.holes = holes;
        return value.ty;
    }

    /// The `switch` `node`, whose prongs are statements or values as
    /// `arm_mode` says.
    fn switchNode(t: *Translation, node: Node.Index, arm_mode: ArmMode) Error!Term {
        const tree = t.file.tree;
        const full = tree.fullSwitch(node).?;
        if (full.label_token) |token| return t.unsupportedAt(token, "labeled switch", .{});
        const cases = try t.c.arena.alloc(Ast.full.SwitchCase, full.ast.cases.len);
        var default: ?Node.Index = null;
        for (full.ast.cases, cases) |case_node, *case| {
            case.* = tree.fullSwitchCase(case_node).?;
            if (case.inline_token) |token| return t.unsupportedAt(token, "'inline' prong", .{});
            if (case.payload_token) |token| return t.unsupportedAt(token, "capture", .{});
            if (case.ast.values.len == 0) default = case.ast.target_expr;
        }
        const motive = switch (arm_mode) {
            .statement => t.return_motive,
            .value => |v| try t.refined(v.ty),
        };
        const mark = t.binders.items.len;
        const scrutinee = try t.expression(full.ast.condition);
        const term = switch (scrutinee.ty) {
            .enumeration => |e| term: {
                const branches = try t.c.arena.alloc(core.Branch, e.variants.len);
                for (e.variants, branches) |variant, *b| {
                    const target = try t.enumProng(cases, e, variant) orelse default orelse
                        return t.unsupportedAt(full.ast.switch_token, "'switch' without a prong for '.{s}'", .{variant});
                    b.* = .{ .name = variant, .binder = "_", .body = try t.arm(try t.prongK(target, arm_mode), motive) };
                }
                break :term try t.c.match(.many, try t.ref(scrutinee.operand), "_", motive, branches);
            },
            .bool => term: {
                const yes = try t.boolProng(cases, true) orelse default orelse return t.unsupported(node);
                const no = try t.boolProng(cases, false) orelse default orelse return t.unsupported(node);
                break :term try t.branchBool(scrutinee, try t.prongK(yes, arm_mode), try t.prongK(no, arm_mode), motive);
            },
            .int, .comptime_int => try t.switchInt(node, scrutinee, cases, default, arm_mode, motive),
            else => return t.unsupportedAt(full.ast.switch_token, "'switch' on '{s}'", .{scrutinee.ty.name()}),
        };
        return t.close(mark, term);
    }

    /// Tests the prongs of a `switch` on an integer in order. Without an
    /// `else` prong, the last prong is what is left.
    fn switchInt(t: *Translation, node: Node.Index, scrutinee: Value, cases: []const Ast.full.SwitchCase, default: ?Node.Index, arm_mode: ArmMode, motive: Term) Error!Term {
        var tested: std.ArrayList(Ast.full.SwitchCase) = .empty;
        for (cases) |case| {
            if (case.ast.values.len > 0) try tested.append(t.c.arena, case);
        }
        const last = if (default) |target| target else (tested.pop() orelse return t.unsupported(node)).ast.target_expr;
        var k = try t.prongK(last, arm_mode);
        var i = tested.items.len;
        while (i > 0) {
            i -= 1;
            const case = tested.items[i];
            const conds = try t.c.arena.alloc(Cond, case.ast.values.len);
            for (case.ast.values, conds) |item, *cond| cond.* = try t.itemCond(scrutinee, item);
            k = try t.kPointer(.{ .cond = .{ .cond = .{ .any = conds }, .then = try t.prongK(case.ast.target_expr, arm_mode), .@"else" = k } });
        }
        return t.runK(k, motive);
    }

    /// Whether `scrutinee` matches the item `item` of a prong.
    fn itemCond(t: *Translation, scrutinee: Value, item: Node.Index) Error!Cond {
        const tree = t.file.tree;
        if (tree.nodeTag(item) == .switch_range) {
            const low, const high = tree.nodeData(item).node_and_node;
            return .{ .all = try t.c.arena.dupe(Cond, &.{
                .{ .compare = .{ .decide = .decideLe, .a = try t.literal(low), .b = scrutinee } },
                .{ .compare = .{ .decide = .decideLe, .a = scrutinee, .b = try t.literal(high) } },
            }) };
        }
        return .{ .compare = .{ .decide = .decideEq, .a = scrutinee, .b = try t.literal(item) } };
    }

    fn literal(t: *Translation, node: Node.Index) Error!Value {
        return .{ .operand = .{ .int = try t.literalInt(node) }, .ty = .comptime_int };
    }

    /// The target of the prong that names `variant` of the enum `e`.
    fn enumProng(t: *Translation, cases: []const Ast.full.SwitchCase, e: Type.Enum, variant: []const u8) Error!?Node.Index {
        const tree = t.file.tree;
        for (cases) |case| {
            for (case.ast.values) |item| {
                const name = switch (tree.nodeTag(item)) {
                    .enum_literal => tree.tokenSlice(tree.nodeMainToken(item)),
                    .field_access => name: {
                        const lhs, const field = tree.nodeData(item).node_and_token;
                        if (tree.nodeTag(lhs) != .identifier or !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), e.name)) return t.unsupported(item);
                        break :name tree.tokenSlice(field);
                    },
                    else => return t.unsupported(item),
                };
                if (std.mem.eql(u8, name, variant)) return case.ast.target_expr;
            }
        }
        return null;
    }

    /// The target of the prong for `value` of a `switch` on a bool.
    fn boolProng(t: *Translation, cases: []const Ast.full.SwitchCase, value: bool) Error!?Node.Index {
        const tree = t.file.tree;
        for (cases) |case| {
            for (case.ast.values) |item| {
                if (tree.nodeTag(item) != .identifier) return t.unsupported(item);
                const name = tree.tokenSlice(tree.nodeMainToken(item));
                const named = if (std.mem.eql(u8, name, "true")) true else if (std.mem.eql(u8, name, "false")) false else return t.unsupported(item);
                if (named == value) return case.ast.target_expr;
            }
        }
        return null;
    }

    fn prongK(t: *Translation, target: Node.Index, arm_mode: ArmMode) Allocator.Error!*const K {
        return t.kPointer(switch (arm_mode) {
            .statement => |rest| .{ .frame = .{ .statements = try t.one(target), .next = rest } },
            .value => |v| .{ .value = .{ .node = target, .ty = v.ty, .mode = v.mode } },
        });
    }

    /// The call `node` of a function of the file: any value of its return
    /// type, since its contract comes in a later task.
    fn callExpression(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.file.tree;
        var buffer: [1]Node.Index = undefined;
        const full = tree.fullCall(&buffer, node).?;
        if (tree.nodeTag(full.ast.fn_expr) != .identifier) return t.unsupported(node);
        const f = t.findCallee(tree.tokenSlice(tree.nodeMainToken(full.ast.fn_expr))) orelse return t.unsupported(node);
        if (full.ast.params.len != f.params.len) return t.unsupported(node);
        const args = try t.c.arena.alloc(Value, f.params.len);
        for (full.ast.params, f.params, args) |arg, ty, *value| value.* = try t.expressionAs(arg, ty, .plain);
        var term = try t.ref(.{ .level = f.level });
        for (args) |value| term = try t.c.app(term, try t.ref(value.operand));
        return t.unpack(term, f.ret);
    }

    /// `a + b`, which the claim `claim` spells: the sum must fit its type,
    /// unless it is a float.
    fn add(t: *Translation, node: Node.Index, a: Value, b: Value, claim: []const u8) Error!Value {
        const ty = try t.peer(node, a.ty, b.ty);
        if (ty == .float) return t.floatOp(.fadd, ty, a, b);
        const sum: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.add, &.{ try t.ref(a.operand), try t.ref(b.operand) })) };
        switch (ty) {
            .comptime_int => {},
            .bool, .float, .slice, .array, .void, .enumeration => unreachable,
            .int => |int| {
                const kind = try std.fmt.allocPrint(t.file.arena, "{s} overflow", .{int.name});
                try t.obligation(node, try t.call(.le, &.{ try t.ref(sum), try t.c.int(int.max) }), "{s} <= {d}", .{ claim, int.max }, kind);
                if (int.min < 0) try t.obligation(node, try t.call(.le, &.{ try t.c.int(int.min), try t.ref(sum) }), "{s} >= {d}", .{ claim, int.min }, kind);
            },
        }
        return .{ .operand = sum, .ty = ty };
    }

    /// `x / d` on unsigned integers, as `div(x, d, p, q)`: `d` must not be
    /// 0. The quotient's bounds come from the type of `div` as an erased
    /// `let` of its proof.
    fn divide(t: *Translation, node: Node.Index, x: Value, d: Value) Error!Value {
        const tree = t.file.tree;
        const ty = try t.peer(node, x.ty, d.ty);
        // Zig's default float mode defines division by zero.
        if (ty == .float) return t.floatOp(.fdiv, ty, x, d);
        const main = tree.nodeMainToken(node);
        if (ty == .int and ty.int.min < 0) return t.unsupportedAt(main, "'{s}' on signed integers", .{tree.tokenSlice(main)});
        const lhs, const rhs = tree.nodeData(node).node_and_node;
        const p = try t.hole(node, "{s} >= 0", .{t.text(lhs)}, "negative dividend");
        const q = try t.hole(node, "{s} != 0", .{t.text(rhs)}, "division by zero");
        const r: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.div, &.{ try t.ref(x.operand), try t.ref(d.operand), p, q })) };
        _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ try t.c.builtin(.Int), try t.quotientBounds(x.operand, d.operand), try t.ref(r) }));
        const quotient = try t.bind(.let, .many, "_", try t.call(.value, &.{ try t.c.builtin(.Int), try t.quotientBounds(x.operand, d.operand), try t.ref(r) }));
        return .{ .operand = .{ .level = quotient }, .ty = ty };
    }

    /// The property in the type of `div(x, d, ...)`, at the current depth.
    fn quotientBounds(t: *Translation, x: Operand, d: Operand) Allocator.Error!Term {
        const inner = t.depth() + 1;
        const r = try t.c.variable(0);
        const x_term = try t.refAt(x, inner);
        const d_term = try t.refAt(d, inner);
        const product = try t.call(.mul, &.{ r, d_term });
        const fields = try t.c.arena.dupe(core.Field, &.{
            .{ .name = "low", .term = try t.call(.le, &.{ try t.c.int(0), r }) },
            .{ .name = "high", .term = try t.call(.le, &.{ r, x_term }) },
            .{ .name = "floor", .term = try t.call(.le, &.{ product, x_term }) },
            .{ .name = "ceil", .term = try t.call(.lt, &.{ x_term, try t.call(.add, &.{ product, d_term }) }) },
        });
        return t.c.lambda("r", try t.c.recordType(fields));
    }

    /// The type of the arithmetic `a op b` by Zig's peer type resolution:
    /// an integer, `comptime_int` or float type.
    fn peer(t: *Translation, node: Node.Index, a: Type, b: Type) Error!Type {
        const ty = if (a.coerces(b)) b else if (b.coerces(a)) a else return t.mismatch(node, a, b);
        return switch (ty) {
            .int, .comptime_int, .float => ty,
            .bool, .slice, .array, .void, .enumeration => t.mismatch(node, a, b),
        };
    }

    fn mismatch(t: *Translation, node: Node.Index, a: Type, b: Type) Error {
        const main = t.file.tree.nodeMainToken(node);
        return t.unsupportedAt(main, "'{s}' on '{s}' and '{s}'", .{ t.file.tree.tokenSlice(main), a.name(), b.name() });
    }

    /// The float operation `op` on `a` and `b` of type `ty`: opaque, with no
    /// obligation.
    fn floatOp(t: *Translation, op: core.Builtin, ty: Type, a: Value, b: Value) Allocator.Error!Value {
        const level = try t.bind(.let, .many, "_", try t.call(op, &.{ try t.c.int(ty.float.bits), try t.ref(a.operand), try t.ref(b.operand) }));
        return .{ .operand = .{ .level = level }, .ty = ty };
    }

    /// A hole that claims `goal`, bound by an erased `let`.
    fn obligation(t: *Translation, node: Node.Index, goal: Term, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!void {
        const h = try t.hole(node, claim, args, kind);
        _ = try t.bind(.let, .zero, "_", try t.c.ann(h, goal));
    }

    /// A hole for an obligation of the operation `node`.
    fn hole(t: *Translation, node: Node.Index, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!Term {
        return t.holeAt(t.file.tree.nodeMainToken(node), claim, args, kind);
    }

    /// A hole for an obligation reported at `token`.
    fn holeAt(t: *Translation, token: Ast.TokenIndex, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!Term {
        std.debug.assert(t.obligations.items.len == t.c.holes);
        try t.obligations.append(t.c.arena, .{
            .offset = t.file.tree.tokenStart(token),
            .claim = try std.fmt.allocPrint(t.file.arena, claim, args),
            .kind = kind,
        });
        return t.c.hole();
    }

    /// Wraps the lambdas around `body`, checks the term, and reports each
    /// hole the facts do not prove, once for each place and claim, since a
    /// statement after a branch is translated on each path.
    fn finish(t: *Translation, body: Term) Allocator.Error!void {
        var term = body;
        var ty = t.return_motive;
        var i = t.binders.items.len;
        while (i > 0) {
            i -= 1;
            const b = t.binders.items[i];
            std.debug.assert(b.kind == .lambda);
            term = try t.c.lambda(b.name, term);
            ty = try t.c.pi(b.multiplicity, b.name, b.term, ty);
        }
        var unfilled: std.ArrayList(check.Unfilled) = .empty;
        _ = check.infer(t.c, .{ .unfilled = &unfilled }, try t.c.ann(term, ty)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return t.file.fail(t.file.tree.tokenStart(t.file.tree.nodeMainToken(t.node)), "internal error: the translation does not check: {s}", .{@errorName(err)}),
        };
        var reported: std.StringHashMapUnmanaged(void) = .empty;
        for (unfilled.items) |u| {
            const o = t.obligations.items[u.hole];
            const key = try std.fmt.allocPrint(t.c.arena, "{d}\x00{s}", .{ o.offset, o.claim });
            if ((try reported.getOrPut(t.c.arena, key)).found_existing) continue;
            if (u.why == null) {
                try t.file.fail(o.offset, "cannot prove {s} ({s}): the arithmetic procedure gave up", .{ o.claim, o.kind });
            } else {
                try t.file.fail(o.offset, "cannot prove {s} ({s})", .{ o.claim, o.kind });
            }
        }
    }

    /// Fails if a block annotates `token`: ghost code and words on
    /// statements come in later tasks.
    fn noBlockAt(t: *Translation, token: Ast.TokenIndex) Error!void {
        for (t.file.blocks) |block| {
            if (block.token != token or block.start < t.start or block.start >= t.end) continue;
            const offset = wordOffset(t.file.tree.source, block.start);
            if (block.word) |word| try t.file.fail(offset, "unsupported construct: '{t}'", .{word}) else try t.file.fail(offset, "unsupported construct: ghost code", .{});
            return error.Unsupported;
        }
    }

    fn unsupported(t: *Translation, node: Node.Index) Error {
        const tree = t.file.tree;
        const main = tree.nodeMainToken(node);
        const tag = tree.nodeTag(node);
        switch (tag) {
            .call_one, .call_one_comma, .call, .call_comma => return t.unsupportedAt(tree.firstToken(node), "call", .{}),
            .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => return t.unsupportedAt(main, "'{s}'", .{tree.tokenSlice(main)}),
            .simple_var_decl, .aligned_var_decl, .local_var_decl, .global_var_decl => return t.unsupportedAt(main, "'{s}' declaration", .{tree.tokenSlice(main)}),
            .while_simple, .while_cont, .@"while" => return t.unsupportedAt(main, "'while' loop", .{}),
            .for_simple, .@"for" => return t.unsupportedAt(main, "'for' loop", .{}),
            .identifier => return t.unsupportedAt(main, "name '{s}'", .{tree.tokenSlice(main)}),
            .number_literal => return t.unsupportedAt(main, "number '{s}'", .{tree.tokenSlice(main)}),
            .field_access => return t.unsupportedAt(main, "field access", .{}),
            .array_access => return t.unsupportedAt(main, "indexing", .{}),
            .slice_open, .slice, .slice_sentinel => return t.unsupportedAt(main, "slicing", .{}),
            else => {},
        }
        if (tree.tokenTag(main).lexeme()) |lexeme| return t.unsupportedAt(main, "'{s}'", .{lexeme});
        const name = try t.file.arena.dupe(u8, @tagName(tag));
        std.mem.replaceScalar(u8, name, '_', ' ');
        return t.unsupportedAt(main, "{s}", .{name});
    }

    fn unsupportedType(t: *Translation, node: Node.Index) Error {
        return t.unsupportedAt(t.file.tree.firstToken(node), "type '{s}'", .{t.text(node)});
    }

    fn unsupportedAt(t: *Translation, token: Ast.TokenIndex, comptime format: []const u8, args: anytype) Error {
        try t.file.fail(t.file.tree.tokenStart(token), "unsupported construct: " ++ format, args);
        return error.Unsupported;
    }

    /// The source of `node`.
    fn text(t: *Translation, node: Node.Index) []const u8 {
        const tree = t.file.tree;
        const last = tree.lastToken(node);
        return tree.source[tree.tokenStart(tree.firstToken(node)) .. tree.tokenStart(last) + tree.tokenSlice(last).len];
    }

    fn depth(t: *Translation) u32 {
        return @intCast(t.binders.items.len);
    }

    /// Adds a binder and returns its level.
    fn bind(t: *Translation, kind: @FieldType(Binder, "kind"), multiplicity: Multiplicity, name: []const u8, term: Term) Allocator.Error!u32 {
        const level = t.depth();
        try t.binders.append(t.c.arena, .{ .kind = kind, .multiplicity = multiplicity, .name = name, .term = term });
        return level;
    }

    /// Removes the binder of a prong.
    fn pop(t: *Translation) void {
        const b = t.binders.pop().?;
        std.debug.assert(b.kind == .branch);
    }

    /// Wraps the `let`s bound since there were `mark` binders around `body`,
    /// and removes them.
    fn close(t: *Translation, mark: usize, body: Term) Allocator.Error!Term {
        var term = body;
        var i = t.binders.items.len;
        while (i > mark) {
            i -= 1;
            const b = t.binders.items[i];
            std.debug.assert(b.kind == .let);
            term = try t.c.let(b.multiplicity, b.name, b.term, term);
        }
        t.binders.shrinkRetainingCapacity(mark);
        return term;
    }

    fn ref(t: *Translation, operand: Operand) Allocator.Error!Term {
        return t.refAt(operand, t.depth());
    }

    /// `operand` as a term under `binders` binders.
    fn refAt(t: *Translation, operand: Operand, binders: u32) Allocator.Error!Term {
        return switch (operand) {
            .int => |n| t.c.int(n),
            .boolean => |b| t.c.ann(try t.c.inject(if (b) "true" else "false", try t.c.record(&.{})), try t.c.builtin(.Bool)),
            .level => |level| t.c.variable(binders - 1 - level),
        };
    }

    /// The built-in `b` applied to `args`.
    fn call(t: *Translation, b: core.Builtin, args: []const Term) Allocator.Error!Term {
        var term = try t.c.builtin(b);
        for (args) |arg| term = try t.c.app(term, arg);
        return term;
    }

    /// The statements of the block `node`.
    fn statements(t: *Translation, node: Node.Index) Allocator.Error![]const Node.Index {
        var buffer: [2]Node.Index = undefined;
        return t.c.arena.dupe(Node.Index, t.file.tree.blockStatements(&buffer, node).?);
    }

    /// `node` as a list of one statement.
    fn one(t: *Translation, node: Node.Index) Allocator.Error![]const Node.Index {
        return t.c.arena.dupe(Node.Index, &.{node});
    }

    fn framePointer(t: *Translation, frame: Frame) Allocator.Error!*const Frame {
        const p = try t.c.arena.create(Frame);
        p.* = frame;
        return p;
    }

    fn kPointer(t: *Translation, k: K) Allocator.Error!*const K {
        const p = try t.c.arena.create(K);
        p.* = k;
        return p;
    }
};
