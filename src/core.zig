//! Core terms of the type theory that zct checks Zig code in (design D4).
//!
//! Terms live in one array, allocated from an arena, and refer to each other
//! by index. Variables are de Bruijn indices, so terms that differ only in
//! binder names are the same data; binders keep their names for printing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// Index of a node in `Core.nodes`.
pub const Term = enum(u32) { _ };

/// `Type : Type1`, and `Type1` has no type, so the core is predicative.
pub const Sort = enum { type0, type1 };

/// Constants with a fixed type, given by the table in `check.zig`. An
/// application of one stays as it is unless a rule in `normalize.zig`
/// reduces it, such as `add` on two literals or `fst` on a `pair`. The
/// `...Const` variants carry the shared borrow tag; the checker ignores
/// tags, and only the ownership passes read them. Provisional names.
pub const Builtin = enum {
    Int,
    add,
    sub,
    mul,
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
    Array,
    Ptr,
    PtrConst,
};

pub const Node = union(enum) {
    sort: Sort,
    /// De Bruijn index: 0 is the nearest enclosing binder.
    variable: u32,
    /// `(name: domain) -> codomain`; the codomain is under the binder.
    pi: struct { name: []const u8, domain: Term, codomain: Term },
    /// Checked against a function type, which gives the parameter its type.
    lambda: struct { name: []const u8, body: Term },
    app: struct { func: Term, arg: Term },
    /// `let name = value; body`; the body is under the binder.
    let: struct { name: []const u8, value: Term, body: Term },
    /// `term` checked against `ty`.
    ann: struct { term: Term, ty: Term },
    /// A proof the checker must find. Holes are numbered in creation order.
    hole: u32,
    /// A recursive definition of type `ty`. `measure` takes the same
    /// parameters as `ty` and gives the value each recursive call must make
    /// smaller. Only `body` is under a binder, for the definition itself.
    rec: struct { name: []const u8, ty: Term, measure: Term, body: Term },
    /// An integer literal, of type `Int`.
    int: i128,
    builtin: Builtin,
};

pub const Core = struct {
    /// Allocates the nodes; names are kept as given, not copied.
    arena: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    holes: u32 = 0,
    /// The type of each built-in, read from its table entry on first use.
    builtin_types: std.EnumArray(Builtin, ?Term) = .initFill(null),

    pub fn init(arena: Allocator) Core {
        return .{ .arena = arena };
    }

    pub fn get(c: *const Core, t: Term) Node {
        return c.nodes.items[@backingInt(t)];
    }

    fn add(c: *Core, node: Node) Allocator.Error!Term {
        const t: Term = @fromBackingInt(@intCast(c.nodes.items.len));
        try c.nodes.append(c.arena, node);
        return t;
    }

    pub fn sort(c: *Core, s: Sort) Allocator.Error!Term {
        return c.add(.{ .sort = s });
    }

    pub fn variable(c: *Core, index: u32) Allocator.Error!Term {
        return c.add(.{ .variable = index });
    }

    pub fn pi(c: *Core, name: []const u8, domain: Term, codomain: Term) Allocator.Error!Term {
        return c.add(.{ .pi = .{ .name = name, .domain = domain, .codomain = codomain } });
    }

    pub fn lambda(c: *Core, name: []const u8, body: Term) Allocator.Error!Term {
        return c.add(.{ .lambda = .{ .name = name, .body = body } });
    }

    pub fn app(c: *Core, func: Term, arg: Term) Allocator.Error!Term {
        return c.add(.{ .app = .{ .func = func, .arg = arg } });
    }

    pub fn let(c: *Core, name: []const u8, value: Term, body: Term) Allocator.Error!Term {
        return c.add(.{ .let = .{ .name = name, .value = value, .body = body } });
    }

    pub fn ann(c: *Core, term: Term, ty: Term) Allocator.Error!Term {
        return c.add(.{ .ann = .{ .term = term, .ty = ty } });
    }

    pub fn hole(c: *Core) Allocator.Error!Term {
        defer c.holes += 1;
        return c.add(.{ .hole = c.holes });
    }

    pub fn rec(c: *Core, name: []const u8, ty: Term, measure: Term, body: Term) Allocator.Error!Term {
        return c.add(.{ .rec = .{ .name = name, .ty = ty, .measure = measure, .body = body } });
    }

    pub fn int(c: *Core, n: i128) Allocator.Error!Term {
        return c.add(.{ .int = n });
    }

    pub fn builtin(c: *Core, b: Builtin) Allocator.Error!Term {
        return c.add(.{ .builtin = b });
    }

    /// Prints `t` in a Zig-like syntax: `(x: A) -> B`, `A -> B` when `B` does
    /// not use `x`, `|x| body`, `f(a, b)`, `let x = v; body`, `@as(T, t)`,
    /// `?0` for holes, `rec f: T decreases m = body`, and `{x: A | P}` for
    /// `Subset(A, |x| P)`. A binder whose name is already in scope, or names
    /// a sort or a built-in, gets primes, so each name refers to one thing.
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
            .sort, .hole, .int, .builtin => false,
            .variable => |i| i == index,
            .pi => |n| c.mentions(n.domain, index) or c.mentions(n.codomain, index + 1),
            .lambda => |n| c.mentions(n.body, index + 1),
            .app => |n| c.mentions(n.func, index) or c.mentions(n.arg, index),
            .let => |n| c.mentions(n.value, index) or c.mentions(n.body, index + 1),
            .ann => |n| c.mentions(n.term, index) or c.mentions(n.ty, index),
            .rec => |n| c.mentions(n.ty, index) or c.mentions(n.measure, index) or
                c.mentions(n.body, index + 1),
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
                if (p.core.mentions(n.codomain, 0)) {
                    const name = try p.fresh(n.name);
                    try p.w.print("({s}: ", .{name});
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
                try p.w.print("let {s} = ", .{name});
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
                try p.w.writeAll(" decreases ");
                try p.term(n.measure, true);
                try p.w.writeAll(" = ");
                try p.under(name, n.body);
            },
            .int => |n| try p.w.print("{d}", .{n}),
            .builtin => |b| try p.w.writeAll(@tagName(b)),
        }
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

    fn reserved(name: []const u8) bool {
        return std.mem.eql(u8, name, "Type") or std.mem.eql(u8, name, "Type1") or
            std.meta.stringToEnum(Builtin, name) != null;
    }

    fn inScope(p: *const Printer, name: []const u8) bool {
        for (p.names.items) |n| {
            if (std.mem.eql(u8, n, name)) return true;
        }
        return false;
    }
};
