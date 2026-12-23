//! Core terms of the type theory that zct checks Zig code in (design D4).
//!
//! Terms live in one array, allocated from an arena, and refer to each other
//! by index. Variables are de Bruijn indices, so terms that differ only in
//! binder names are the same data; binders keep their names for printing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const recording = @import("inet/record.zig");

/// The integers zct computes with: wide enough for a comparison of any two
/// values of `u128` or `i128`, and for most products of them. A result that
/// does not fit is never a known one. Provisional name.
pub const Number = i256;

/// Index of a node in `Core.nodes`.
pub const Term = enum(u32) { _ };

/// `Type : Type1`, and `Type1` has no type, so the core is predicative.
pub const Sort = enum { type0, type1 };

/// Constants with a fixed type, given by the table in `check.zig`. An
/// application of one stays as it is unless a rule in `normalize.zig`
/// reduces it, such as `add` on two literals or `fst` on a `pair`. The
/// `...Const` variants carry the shared borrow tag; the checker ignores
/// tags, and only the ownership passes read them. `Bool`, `Option`,
/// `Result`, `Empty` and `absurd` have definitions in `normalize.zig` and
/// stand for them. Provisional names.
pub const Builtin = enum {
    Int,
    add,
    sub,
    mul,
    /// `div(x, d, p, q)` is `x` divided by `d`, rounded down, given proofs
    /// `p` of `0 <= x` and `q` of `0 < d`. Its type gives the quotient's
    /// bounds as a refinement, and no rule reduces it. Provisional name, as
    /// are the names of the refinement's fields.
    div,
    /// `floorDiv(x, d, q)` is `x` divided by `d`, rounded toward negative
    /// infinity, for any sign of `x`, given a proof `q` of `0 < d`. Its type
    /// gives only the `floor` and `ceil` bounds of `div`. Wrapping arithmetic
    /// and `>>` use it. Provisional name.
    floorDiv,
    /// `divTrunc`, `divFloor`, `shl` and `shr` take two integers and are
    /// opaque: no rule reduces them and their type says nothing about the
    /// result, so the checker knows only that equal arguments give equal
    /// results. Signed division and shifts by a run-time amount use them
    /// under `fit`. Provisional names.
    divTrunc,
    divFloor,
    shl,
    shr,
    /// `fit(lo, hi, v)` is some integer between `lo` and `hi`, or proof that
    /// the range is empty. It is not claimed equal to `v`, so it needs no
    /// precondition; `v` only keeps equal computations equal. It gives a
    /// result whose range zct knows but whose value it does not model, such
    /// as signed division. Provisional name, as are the names of its fields
    /// and variants.
    fit,
    /// `min(x, y)` and `max(x, y)` are the lesser and the greater of two
    /// integers. Their type says that the result is at most, or at least,
    /// each of them and equal to one of them, and no rule reduces them.
    /// `@min` and `@max` use them. Provisional names, as are the names of
    /// the refinement's fields and variants.
    min,
    max,
    /// `Float(bits)` is the type of Zig's `f32` or `f64`, by its number of
    /// bits. Floats are opaque: `fadd`, `fsub`, `fmul` and `fdiv` take the
    /// number of bits and two floats, and no rule reduces them, so the
    /// checker knows only that equal arguments give equal results.
    /// Provisional names.
    Float,
    fadd,
    fsub,
    fmul,
    fdiv,
    le,
    lt,
    Eq,
    refl,
    rewrite,
    Pair,
    pair,
    fst,
    snd,
    Subset,
    refine,
    value,
    proof,
    Slice,
    SliceConst,
    len,
    at,
    /// `slice(T, s, a, b, p, q, r)` is `s[a..b]`, given proofs `p` of
    /// `0 <= a`, `q` of `a <= b` and `r` of `b <= len(T, s)`. Its type says
    /// that the result's length is `b - a`; its contents are not modeled.
    /// Provisional name.
    slice,
    Array,
    /// `atArray(n, T, a, i, l, u)` reads element `i` of an array of `n`
    /// elements, given proofs `l` of `0 <= i` and `u` of `i < n`. Provisional
    /// name.
    atArray,
    Ptr,
    PtrConst,
    /// `load(T, p, m)` reads what pointer `p` points to, in the memory of
    /// type `T` at version `m`. A write to memory of type `T` gives it a new
    /// version, so a read before the write and one after are different
    /// terms. Provisional name.
    load,
    /// `addr(T, k)` is the address of a local, told apart from other
    /// addresses by the number `k`. Provisional name.
    addr,
    Bool,
    Option,
    Result,
    Empty,
    absurd,
    /// `decideLt(x, y)`, `decideLe(x, y)` and `decideEq(x, y)` compare two
    /// integers at run time: each is a `union(enum) { false, true }` whose
    /// payload proves the comparison or its negation, which is how a Zig
    /// condition becomes a fact on each path. No rule reduces them.
    /// Provisional names.
    decideLt,
    decideLe,
    decideEq,
};

/// How many times a binding may be used at run time (design D4). Specs and
/// ghost code bind at `zero`, so naming a resource in a spec does not use it
/// up; uses inside types never count. Resources bind at `one`, used exactly
/// once. `many` allows any number, and is what a binder without a
/// multiplicity gets. Provisional name.
pub const Multiplicity = enum { zero, one, many };

/// A field of a record, or a variant of a sum with its payload type.
pub const Field = struct { name: []const u8, term: Term };

/// A `switch` prong: the payload of variant `name` is bound to `binder` in
/// `body`.
pub const Branch = struct { name: []const u8, binder: []const u8, body: Term };

pub const Node = union(enum) {
    sort: Sort,
    /// De Bruijn index: 0 is the nearest enclosing binder.
    variable: u32,
    /// `(q name: domain) -> codomain`; the codomain is under the binder. A
    /// function of this type uses its argument as multiplicity `q` allows.
    pi: struct { multiplicity: Multiplicity, name: []const u8, domain: Term, codomain: Term },
    /// Checked against a function type, which gives the parameter its type.
    lambda: struct { name: []const u8, body: Term },
    app: struct { func: Term, arg: Term },
    /// `let q name = value; body`; the body is under the binder, which has
    /// multiplicity `q`.
    let: struct { multiplicity: Multiplicity, name: []const u8, value: Term, body: Term },
    /// `term` checked against `ty`.
    ann: struct { term: Term, ty: Term },
    /// A proof the checker must find. Holes are numbered in creation order.
    hole: u32,
    /// A recursive definition of type `ty`. `measure` takes the same
    /// parameters as `ty` and gives the value each recursive call must make
    /// smaller; a definition without one, as a loop without `decreases`
    /// becomes, may not terminate. Only `body` is under a binder, for the
    /// definition itself.
    rec: struct { name: []const u8, ty: Term, measure: ?Term, body: Term },
    /// An integer literal, of type `Int`.
    int: Number,
    builtin: Builtin,
    /// `struct { a: A, b: B }`. Field types do not refer to other fields.
    record_type: []const Field,
    /// `.{ .a = x, .b = y }`, checked against a record type with the same
    /// fields in the same order.
    record: []const Field,
    /// `r.a`
    field: struct { record: Term, name: []const u8 },
    /// `union(enum) { a: A, b: B }`. Payload types do not refer to each other.
    sum_type: []const Field,
    /// A type with a name of its own, by index in `Core.definitions`, as a
    /// Zig struct, enum or union is: equal only to itself and to its
    /// definition, a record or sum type, which may name it again behind a
    /// pointer. One with no definition is opaque. Provisional name.
    named: u32,
    /// `.a(x)`, checked against a sum type with a variant `a`.
    inject: struct { name: []const u8, payload: Term },
    /// `switch (q s, |x| M) { .a => |p| b }`. The motive `M`, under one binder,
    /// gives the result type for each value of `s`, so a branch can prove
    /// something about the variant it handles. The branches follow the order
    /// of the variants in the sum type of `s`. The switch uses `s` as
    /// multiplicity `q` allows, and its payloads bind at `q`.
    match: struct { multiplicity: Multiplicity, scrutinee: Term, motive_name: []const u8, motive: Term, branches: []const Branch },
};

/// The one term of each leaf that is met often: every sort and built-in, and
/// the first variables and natural numbers. Provisional name.
const Leaves = struct {
    sorts: std.EnumArray(Sort, ?Term) = .initFill(null),
    builtins: std.EnumArray(Builtin, ?Term) = .initFill(null),
    variables: [4096]?Term = @splat(null),
    ints: [257]?Term = @splat(null),

    /// Where the term of `node` is or goes, if it is such a leaf.
    fn place(l: *Leaves, node: Node) ?*?Term {
        return switch (node) {
            .sort => |s| l.sorts.getPtr(s),
            .builtin => |b| l.builtins.getPtr(b),
            .variable => |i| if (i < l.variables.len) &l.variables[i] else null,
            .int => |n| if (n >= 0 and n < l.ints.len) &l.ints[@intCast(n)] else null,
            else => null,
        };
    }
};

/// The last value of a term, and the environment it was evaluated in. The
/// value is null before the first. Provisional name.
pub const Evaluated = struct { env: ?*const anyopaque = null, value: ?*const anyopaque = null };

/// The facts of the last goal of the arithmetic procedure, by the atoms they
/// mention. The next goal shares most of them, so they are not read again
/// (design D8). Provisional name.
pub const FactIndex = struct {
    /// The type of each fact and what it says, as `Core.facts` has it.
    types: std.ArrayList(*const anyopaque) = .empty,
    facts: std.ArrayList(*const anyopaque) = .empty,
    /// How many of the first facts are known not to contradict each other,
    /// the claims of the program among them aside. Provisional name.
    consistent: usize = 0,
    /// The first and last link of each atom's list, in the order of the
    /// facts. An atom past the end has none.
    lists: std.ArrayList(?struct { first: u32, last: u32 }) = .empty,
    links: std.ArrayList(Link) = .empty,

    pub const Link = struct { fact: u32, atom: u32, previous: ?u32, next: ?u32 = null };
};

pub const Core = struct {
    /// Allocates the nodes; names are kept as given, not copied.
    arena: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    holes: u32 = 0,
    /// The definition of each `named` type, a closed term, or null for an
    /// opaque one. Provisional name.
    definitions: std.ArrayList(?Term) = .empty,
    /// The type of each built-in, read from its table entry on first use.
    builtin_types: std.EnumArray(Builtin, ?Term) = .initFill(null),
    /// The definition of each built-in that has one, read on first use.
    builtin_definitions: std.EnumArray(Builtin, ?Term) = .initFill(null),
    /// The checker's count of the uses of each binder in scope, by de Bruijn
    /// level.
    uses: std.ArrayList(Multiplicity) = .empty,
    /// The integer values that the arithmetic procedure met, and the number
    /// it gave each: convertible values have the same one. `like` holds one
    /// value of each number, by a key that convertible values share.
    /// Provisional names.
    numbered: std.AutoHashMapUnmanaged(*const anyopaque, u32) = .empty,
    like: std.AutoHashMapUnmanaged(u64, std.ArrayList(u32)) = .empty,
    /// The number of the product of the two values with these numbers, the
    /// lower first. Provisional name.
    monomials: std.AutoHashMapUnmanaged([2]u32, u32) = .empty,
    /// The first value of each number.
    atoms: std.ArrayList(*const anyopaque) = .empty,
    /// What each number's value has in common with those that differ from it
    /// only in integers, if it has such parts, and the numbers of each such
    /// group that the facts in `fact_index` mention, in order. Provisional
    /// names.
    forms: std.ArrayList(?u64) = .empty,
    alike: std.AutoHashMapUnmanaged(u64, std.ArrayList(u32)) = .empty,
    /// The key in `like` of each value met, and the linear form of each sum
    /// and difference. Provisional names.
    shapes: std.AutoHashMapUnmanaged(*const anyopaque, u64) = .empty,
    linear: std.AutoHashMapUnmanaged(*const anyopaque, *const anyopaque) = .empty,
    /// The value of each `let` whose binder has a name other than `_`, as the
    /// checker evaluated it, and that name. Provisional name.
    named_values: std.AutoHashMapUnmanaged(*const anyopaque, []const u8) = .empty,
    /// What the procedure read each fact it met as.
    facts: std.AutoHashMapUnmanaged(*const anyopaque, *const anyopaque) = .empty,
    fact_index: FactIndex = .{},
    /// Only for `zig build compare`.
    recorded: recording.Known = if (recording.enabled) .empty else {},
    /// The place of each atom among those related to the goal at hand, which
    /// is its column in the constraints, or null (design D2).
    columns: std.ArrayList(?u32) = .empty,
    /// What each term evaluated to last, where that takes work: the same
    /// environment gives the same value again (design D3).
    evaluated: std.ArrayList(Evaluated) = .empty,
    /// The one value of each built-in without a definition, and of the
    /// variable at each level. Provisional names.
    constants: std.EnumArray(Builtin, ?*const anyopaque) = .initFill(null),
    levels: std.ArrayList(*const anyopaque) = .empty,
    leaves: Leaves = .{},
    /// Allocates `nodes` and `evaluated`, whose old places an arena would
    /// keep each time they outgrow them (design D6). The arena if null.
    lists: ?Allocator = null,
    /// The holes that the checker records without trying to prove them.
    /// Provisional name.
    left: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// Holds what the arithmetic procedure allocates until it returns.
    scratch: ?*std.heap.ArenaAllocator = null,

    pub fn init(arena: Allocator) Core {
        return .{ .arena = arena };
    }

    pub fn get(c: *const Core, t: Term) Node {
        return c.nodes.items[@backingInt(t)];
    }

    pub fn add(c: *Core, node: Node) Allocator.Error!Term {
        const leaf = c.leaves.place(node);
        if (leaf) |place| if (place.*) |t| return t;
        const t: Term = @fromBackingInt(@intCast(c.nodes.items.len));
        try c.nodes.append(c.lists orelse c.arena, node);
        if (leaf) |place| place.* = t;
        return t;
    }

    pub fn sort(c: *Core, s: Sort) Allocator.Error!Term {
        return c.add(.{ .sort = s });
    }

    pub fn variable(c: *Core, index: u32) Allocator.Error!Term {
        return c.add(.{ .variable = index });
    }

    pub fn pi(c: *Core, multiplicity: Multiplicity, name: []const u8, domain: Term, codomain: Term) Allocator.Error!Term {
        return c.add(.{ .pi = .{ .multiplicity = multiplicity, .name = name, .domain = domain, .codomain = codomain } });
    }

    pub fn lambda(c: *Core, name: []const u8, body: Term) Allocator.Error!Term {
        return c.add(.{ .lambda = .{ .name = name, .body = body } });
    }

    pub fn app(c: *Core, func: Term, arg: Term) Allocator.Error!Term {
        return c.add(.{ .app = .{ .func = func, .arg = arg } });
    }

    pub fn let(c: *Core, multiplicity: Multiplicity, name: []const u8, value: Term, body: Term) Allocator.Error!Term {
        return c.add(.{ .let = .{ .multiplicity = multiplicity, .name = name, .value = value, .body = body } });
    }

    pub fn ann(c: *Core, term: Term, ty: Term) Allocator.Error!Term {
        return c.add(.{ .ann = .{ .term = term, .ty = ty } });
    }

    pub fn hole(c: *Core) Allocator.Error!Term {
        defer c.holes += 1;
        return c.add(.{ .hole = c.holes });
    }

    pub fn rec(c: *Core, name: []const u8, ty: Term, measure: ?Term, body: Term) Allocator.Error!Term {
        return c.add(.{ .rec = .{ .name = name, .ty = ty, .measure = measure, .body = body } });
    }

    pub fn int(c: *Core, n: Number) Allocator.Error!Term {
        return c.add(.{ .int = n });
    }

    pub fn builtin(c: *Core, b: Builtin) Allocator.Error!Term {
        return c.add(.{ .builtin = b });
    }

    pub fn recordType(c: *Core, fields: []const Field) Allocator.Error!Term {
        return c.add(.{ .record_type = fields });
    }

    pub fn record(c: *Core, fields: []const Field) Allocator.Error!Term {
        return c.add(.{ .record = fields });
    }

    pub fn field(c: *Core, target: Term, name: []const u8) Allocator.Error!Term {
        return c.add(.{ .field = .{ .record = target, .name = name } });
    }

    pub fn sumType(c: *Core, variants: []const Field) Allocator.Error!Term {
        return c.add(.{ .sum_type = variants });
    }

    /// A new type with a name of its own, opaque until `definitions` gives
    /// it a definition.
    pub fn newName(c: *Core) Allocator.Error!Term {
        try c.definitions.append(c.arena, null);
        return c.add(.{ .named = @intCast(c.definitions.items.len - 1) });
    }

    pub fn inject(c: *Core, name: []const u8, payload: Term) Allocator.Error!Term {
        return c.add(.{ .inject = .{ .name = name, .payload = payload } });
    }

    pub fn match(c: *Core, multiplicity: Multiplicity, scrutinee: Term, motive_name: []const u8, motive: Term, branches: []const Branch) Allocator.Error!Term {
        return c.add(.{ .match = .{ .multiplicity = multiplicity, .scrutinee = scrutinee, .motive_name = motive_name, .motive = motive, .branches = branches } });
    }

    /// Prints `t` in a Zig-like syntax: `(x: A) -> B`, `A -> B` when `B` does
    /// not use `x`, `|x| body`, `f(a, b)`, `let x = v; body`, `@as(T, t)`,
    /// `?0` for holes, `rec f: T decreases m = body` (`rec f: T = body`
    /// without a measure), `{x: A | P}` for
    /// `Subset(A, |x| P)`, and records, sums and `switch` as Zig writes them,
    /// with the motive after the scrutinee. A multiplicity other than `many`
    /// comes before its binder or scrutinee, as in `(1 x: A) -> B`,
    /// `let 0 x = v; body` and `switch (1 s, |x| M)`, so such a function type
    /// always names its binder, `_` when it has no name. A variant or
    /// injection whose payload is `struct {}` or `.{}` leaves it out, and so
    /// does a prong that does not use its payload. A binder whose name is
    /// already in scope, or names a sort, a keyword or a built-in, gets
    /// primes, so each name refers to one thing.
    /// A variable bound outside `t` prints as `#i`, its index past `t`'s binders.
    pub fn print(c: *const Core, gpa: Allocator, w: *Io.Writer, t: Term) (Io.Writer.Error || Allocator.Error)!void {
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        var p: Printer = .{ .core = c, .arena = scratch.allocator(), .w = w };
        try p.term(t, true);
    }

    /// Whether variable `index` occurs in `t`.
    fn mentions(c: *const Core, t: Term, index: u32) bool {
        return switch (c.get(t)) {
            .sort, .hole, .int, .builtin, .named => false,
            .variable => |i| i == index,
            .pi => |n| c.mentions(n.domain, index) or c.mentions(n.codomain, index + 1),
            .lambda => |n| c.mentions(n.body, index + 1),
            .app => |n| c.mentions(n.func, index) or c.mentions(n.arg, index),
            .let => |n| c.mentions(n.value, index) or c.mentions(n.body, index + 1),
            .ann => |n| c.mentions(n.term, index) or c.mentions(n.ty, index),
            .rec => |n| c.mentions(n.ty, index) or (if (n.measure) |m| c.mentions(m, index) else false) or
                c.mentions(n.body, index + 1),
            .record_type, .record, .sum_type => |fields| for (fields) |f| {
                if (c.mentions(f.term, index)) break true;
            } else false,
            .field => |n| c.mentions(n.record, index),
            .inject => |n| c.mentions(n.payload, index),
            .match => |n| c.mentions(n.scrutinee, index) or c.mentions(n.motive, index + 1) or
                for (n.branches) |b| {
                    if (c.mentions(b.body, index + 1)) break true;
                } else false,
        };
    }

    /// Whether `t` is `struct {}` or `.{}`, which payloads leave out.
    fn isEmpty(c: *const Core, t: Term, kind: std.meta.Tag(Node)) bool {
        const node = c.get(t);
        return switch (node) {
            .record_type, .record => |fields| node == kind and fields.len == 0,
            else => false,
        };
    }
};

const Printer = struct {
    core: *const Core,
    arena: Allocator,
    w: *Io.Writer,
    /// Names of the enclosing binders, innermost last.
    names: std.ArrayList([]const u8) = .empty,

    const Error = Io.Writer.Error || Allocator.Error;

    /// `open` says whether `t` may extend to the right without parentheses,
    /// as a function type, lambda, `let` or `rec` does.
    fn term(p: *Printer, t: Term, open: bool) Error!void {
        const node = p.core.get(t);
        const extends_right = switch (node) {
            .pi, .lambda, .let, .rec => true,
            else => false,
        };
        if (extends_right and !open) {
            try p.w.writeByte('(');
            try p.term(t, true);
            return p.w.writeByte(')');
        }
        switch (node) {
            .sort => |s| try p.w.writeAll(switch (s) {
                .type0 => "Type",
                .type1 => "Type1",
            }),
            .variable => |i| if (i < p.names.items.len)
                try p.w.writeAll(p.names.items[p.names.items.len - 1 - i])
            else
                try p.w.print("#{d}", .{i - p.names.items.len}),
            .pi => |n| {
                if (n.multiplicity != .many or p.core.mentions(n.codomain, 0)) {
                    const name = try p.fresh(if (n.name.len == 0) "_" else n.name);
                    try p.w.print("({s}{s}: ", .{ prefix(n.multiplicity), name });
                    try p.term(n.domain, true);
                    try p.w.writeAll(") -> ");
                    try p.under(name, n.codomain);
                } else {
                    try p.term(n.domain, false);
                    try p.w.writeAll(" -> ");
                    // Nothing refers to this binder, so its name cannot clash.
                    try p.under("", n.codomain);
                }
            },
            .lambda => |n| {
                const name = try p.fresh(n.name);
                try p.w.print("|{s}| ", .{name});
                try p.under(name, n.body);
            },
            .app => {
                var args: std.ArrayList(Term) = .empty;
                var head = t;
                while (p.core.get(head) == .app) : (head = p.core.get(head).app.func) {
                    try args.append(p.arena, p.core.get(head).app.arg);
                }
                const node_head = p.core.get(head);
                if (node_head == .builtin and node_head.builtin == .Subset and args.items.len == 2) {
                    if (p.core.get(args.items[0]) == .lambda) {
                        const property = p.core.get(args.items[0]).lambda;
                        const name = try p.fresh(property.name);
                        try p.w.print("{{{s}: ", .{name});
                        try p.term(args.items[1], true);
                        try p.w.writeAll(" | ");
                        try p.under(name, property.body);
                        return p.w.writeByte('}');
                    }
                }
                try p.term(head, false);
                try p.w.writeByte('(');
                var i = args.items.len;
                while (i > 0) {
                    i -= 1;
                    try p.term(args.items[i], true);
                    if (i > 0) try p.w.writeAll(", ");
                }
                try p.w.writeByte(')');
            },
            .let => |n| {
                const name = try p.fresh(n.name);
                try p.w.print("let {s}{s} = ", .{ prefix(n.multiplicity), name });
                try p.term(n.value, true);
                try p.w.writeAll("; ");
                try p.under(name, n.body);
            },
            .ann => |n| {
                try p.w.writeAll("@as(");
                try p.term(n.ty, true);
                try p.w.writeAll(", ");
                try p.term(n.term, true);
                try p.w.writeByte(')');
            },
            .hole => |id| try p.w.print("?{d}", .{id}),
            .rec => |n| {
                const name = try p.fresh(n.name);
                try p.w.print("rec {s}: ", .{name});
                try p.term(n.ty, true);
                if (n.measure) |m| {
                    try p.w.writeAll(" decreases ");
                    try p.term(m, true);
                }
                try p.w.writeAll(" = ");
                try p.under(name, n.body);
            },
            .int => |n| try p.w.print("{d}", .{n}),
            .builtin => |b| try p.w.writeAll(@tagName(b)),
            .named => |k| try p.w.print("Named{d}", .{k}),
            .record_type => |fields| {
                try p.w.writeAll("struct {");
                for (fields, 0..) |f, i| {
                    try p.w.print("{s} {s}: ", .{ if (i == 0) "" else ",", f.name });
                    try p.term(f.term, true);
                }
                try p.w.writeAll(if (fields.len == 0) "}" else " }");
            },
            .record => |fields| {
                try p.w.writeAll(".{");
                for (fields, 0..) |f, i| {
                    try p.w.print("{s} .{s} = ", .{ if (i == 0) "" else ",", f.name });
                    try p.term(f.term, true);
                }
                try p.w.writeAll(if (fields.len == 0) "}" else " }");
            },
            .field => |n| {
                try p.term(n.record, false);
                try p.w.print(".{s}", .{n.name});
            },
            .sum_type => |variants| {
                try p.w.writeAll("union(enum) {");
                for (variants, 0..) |v, i| {
                    try p.w.print("{s} {s}", .{ if (i == 0) "" else ",", v.name });
                    if (!p.core.isEmpty(v.term, .record_type)) {
                        try p.w.writeAll(": ");
                        try p.term(v.term, true);
                    }
                }
                try p.w.writeAll(if (variants.len == 0) "}" else " }");
            },
            .inject => |n| {
                try p.w.print(".{s}", .{n.name});
                if (!p.core.isEmpty(n.payload, .record)) {
                    try p.w.writeByte('(');
                    try p.term(n.payload, true);
                    try p.w.writeByte(')');
                }
            },
            .match => |n| {
                try p.w.print("switch ({s}", .{prefix(n.multiplicity)});
                try p.term(n.scrutinee, true);
                const motive_name = try p.fresh(n.motive_name);
                try p.w.print(", |{s}| ", .{motive_name});
                try p.under(motive_name, n.motive);
                try p.w.writeAll(") {");
                for (n.branches, 0..) |b, i| {
                    try p.w.print("{s} .{s} => ", .{ if (i == 0) "" else ",", b.name });
                    // A prong that ignores its payload leaves the capture
                    // out, unless its body is a lambda, which would read as
                    // one. A prong read without a capture has no name for it.
                    if (p.core.mentions(b.body, 0) or p.core.get(b.body) == .lambda) {
                        const name = try p.fresh(if (b.binder.len == 0) "_" else b.binder);
                        try p.w.print("|{s}| ", .{name});
                        try p.under(name, b.body);
                    } else {
                        try p.under("", b.body);
                    }
                }
                try p.w.writeAll(if (n.branches.len == 0) "}" else " }");
            },
        }
    }

    /// What comes before a binder or scrutinee to give its multiplicity.
    fn prefix(q: Multiplicity) []const u8 {
        return switch (q) {
            .zero => "0 ",
            .one => "1 ",
            .many => "",
        };
    }

    fn under(p: *Printer, name: []const u8, body: Term) Error!void {
        try p.names.append(p.arena, name);
        defer _ = p.names.pop();
        try p.term(body, true);
    }

    /// `name` with primes added until no enclosing binder, sort or built-in
    /// has it.
    fn fresh(p: *Printer, name: []const u8) Allocator.Error![]const u8 {
        var candidate = name;
        while (p.inScope(candidate) or reserved(candidate)) {
            candidate = try std.mem.concat(p.arena, u8, &.{ candidate, "'" });
        }
        return candidate;
    }

    /// Words the syntax reads as something other than a variable.
    fn reserved(name: []const u8) bool {
        const keywords = [_][]const u8{ "Type", "Type1", "let", "rec", "struct", "union", "switch" };
        for (keywords) |k| {
            if (std.mem.eql(u8, name, k)) return true;
        }
        return std.meta.stringToEnum(Builtin, name) != null;
    }

    fn inScope(p: *const Printer, name: []const u8) bool {
        for (p.names.items) |n| {
            if (std.mem.eql(u8, n, name)) return true;
        }
        return false;
    }
};
