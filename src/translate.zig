//! Translates the checked functions of a Zig file into core terms and checks
//! them (design D3, steps 4 and 5, and D5). Provisional name.
//!
//! A function becomes a term annotated with its type: a lambda for each
//! parameter, followed for an integer parameter by two erased ones whose
//! types are its Zig type's bounds, and for a slice by two for its
//! length's, then a `let` for each value the body computes. Each operation
//! that can fail adds an erased `let` of a hole whose type claims it does
//! not fail. The checker records each hole the facts do not prove, and each
//! one is an error at its operation.
//!
//! So far a checked function may only return an expression of its
//! parameters, integer literals, `true` and `false`, with `+`, `/` and
//! `.len`. Any other construct is an error at it, and the first one ends
//! that function's translation.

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
            .fn_decl => try f.function(member),
            .simple_var_decl, .aligned_var_decl, .local_var_decl, .global_var_decl => {
                const value = f.tree.fullVarDecl(member).?.ast.init_node.unwrap() orelse continue;
                var buffer: [2]Node.Index = undefined;
                const decl = f.tree.fullContainerDecl(&buffer, value) orelse continue;
                try f.container(decl.ast.members);
            },
            else => {},
        };
    }

    /// Checks the function `node` if it is checked (annotations spec, "Which
    /// functions are checked"). A `trusted` function is not, whatever else
    /// annotates it, and neither is one with a malformed block before or in
    /// it, since its parse error is reported and what depends on it cannot
    /// be checked.
    fn function(f: File, node: Node.Index) Allocator.Error!void {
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
        var t: Translation = .{ .file = f, .c = &c, .node = node, .start = start, .end = end };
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

    const Float = struct { name: []const u8, bits: u8 };
    const Slice = struct { name: []const u8, elem: *const Type, mutable: bool };
    const Array = struct { name: []const u8, len: u64, elem: *const Type };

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
            inline .float, .slice, .array => |x| x.name,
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
    kind: enum { lambda, let },
    multiplicity: Multiplicity,
    name: []const u8,
    /// A lambda's parameter type, or a `let`'s value, at the binder's depth.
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

/// The translation of one function.
const Translation = struct {
    file: File,
    c: *Core,
    /// The function's `fn_decl`, and its byte range in the file.
    node: Node.Index,
    start: usize,
    end: usize,
    binders: std.ArrayList(Binder) = .empty,
    params: std.ArrayList(struct { name: []const u8, level: u32, ty: Type }) = .empty,
    /// What each hole claims, by hole number.
    obligations: std.ArrayList(Obligation) = .empty,

    /// `Unsupported` means the error is reported and the translation ends.
    const Error = Allocator.Error || error{Unsupported};

    fn run(t: *Translation) Error!void {
        const tree = t.file.tree;
        var proto_buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&proto_buffer, t.node).?;
        var params = proto.iterate(&tree);
        while (params.next()) |param| try t.parameter(param);
        const return_type = try t.returnType(proto);
        const body = tree.nodeData(t.node).node_and_node[1];
        var body_buffer: [2]Node.Index = undefined;
        var result: ?Value = null;
        for (tree.blockStatements(&body_buffer, body).?) |statement| {
            try t.noBlockAt(tree.firstToken(statement));
            if (tree.nodeTag(statement) != .@"return") return t.unsupported(statement);
            const operand = tree.nodeData(statement).opt_node.unwrap() orelse return t.unsupported(statement);
            const value = try t.expression(operand);
            if (!value.coerces(return_type)) return t.unsupportedAt(tree.nodeMainToken(statement), "'return' of '{s}' from a function returning '{s}'", .{ value.ty.name(), return_type.name() });
            result = value;
            break; // Zig rejects code after a `return`.
        }
        try t.noBlockAt(tree.lastToken(body));
        try t.finish(result orelse return t.unsupportedAt(proto.ast.fn_token, "function without 'return'", .{}), return_type);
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
        try t.params.append(t.c.arena, .{ .name = name, .level = level, .ty = ty });
        const x: Operand = .{ .level = level };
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
                if (std.mem.eql(u8, name, "f32")) return .{ .float = .{ .name = name, .bits = 32 } };
                if (std.mem.eql(u8, name, "f64")) return .{ .float = .{ .name = name, .bits = 64 } };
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
        };
    }

    fn expression(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.file.tree;
        switch (tree.nodeTag(node)) {
            .number_literal => switch (std.zig.parseNumberLiteral(tree.tokenSlice(tree.nodeMainToken(node)))) {
                .int => |n| return .{ .operand = .{ .int = n }, .ty = .comptime_int },
                else => return t.unsupported(node),
            },
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                for (t.params.items) |param| {
                    if (std.mem.eql(u8, param.name, name)) return .{ .operand = .{ .level = param.level }, .ty = param.ty };
                }
                if (std.mem.eql(u8, name, "true")) return .{ .operand = .{ .boolean = true }, .ty = .bool };
                if (std.mem.eql(u8, name, "false")) return .{ .operand = .{ .boolean = false }, .ty = .bool };
                return t.unsupported(node);
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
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
                return t.add(node, try t.expression(lhs), try t.expression(rhs));
            },
            .div => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                return t.divide(node, try t.expression(lhs), try t.expression(rhs));
            },
            else => return t.unsupported(node),
        }
    }

    /// `a + b`: the sum must fit its type, unless it is a float.
    fn add(t: *Translation, node: Node.Index, a: Value, b: Value) Error!Value {
        const ty = try t.peer(node, a.ty, b.ty);
        if (ty == .float) return t.floatOp(.fadd, ty, a, b);
        const sum: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.add, &.{ try t.ref(a.operand), try t.ref(b.operand) })) };
        switch (ty) {
            .comptime_int => {},
            .bool, .float, .slice, .array => unreachable,
            .int => |int| {
                const kind = try std.fmt.allocPrint(t.file.arena, "{s} overflow", .{int.name});
                try t.obligation(node, try t.call(.le, &.{ try t.ref(sum), try t.c.int(int.max) }), "{s} <= {d}", .{ t.text(node), int.max }, kind);
                if (int.min < 0) try t.obligation(node, try t.call(.le, &.{ try t.c.int(int.min), try t.ref(sum) }), "{s} >= {d}", .{ t.text(node), int.min }, kind);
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
        if (ty == .int and ty.int.min < 0) return t.unsupportedAt(tree.nodeMainToken(node), "'/' on signed integers", .{});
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
            .bool, .slice, .array => t.mismatch(node, a, b),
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
        std.debug.assert(t.obligations.items.len == t.c.holes);
        try t.obligations.append(t.c.arena, .{
            .offset = t.file.tree.tokenStart(t.file.tree.nodeMainToken(node)),
            .claim = try std.fmt.allocPrint(t.file.arena, claim, args),
            .kind = kind,
        });
        return t.c.hole();
    }

    /// Wraps the binders around `result`, checks the term, and reports
    /// each hole the facts do not prove.
    fn finish(t: *Translation, result: Value, return_type: Type) Allocator.Error!void {
        var term = try t.ref(result.operand);
        var ty = try t.coreType(return_type);
        var i = t.binders.items.len;
        while (i > 0) {
            i -= 1;
            const b = t.binders.items[i];
            switch (b.kind) {
                .let => term = try t.c.let(b.multiplicity, b.name, b.term, term),
                .lambda => {
                    term = try t.c.lambda(b.name, term);
                    ty = try t.c.pi(b.multiplicity, b.name, b.term, ty);
                },
            }
        }
        var unfilled: std.ArrayList(check.Unfilled) = .empty;
        _ = check.infer(t.c, .{ .unfilled = &unfilled }, try t.c.ann(term, ty)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return t.file.fail(t.file.tree.tokenStart(t.file.tree.nodeMainToken(t.node)), "internal error: the translation does not check: {s}", .{@errorName(err)}),
        };
        for (unfilled.items) |u| {
            const o = t.obligations.items[u.hole];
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
};
