//! Reads core terms in the syntax `Core.print` writes, so that tests and the
//! table of built-in types can be written as text. Provisional name: syntax.
//!
//! Names resolve to the nearest enclosing binder. Printing primes a binder
//! whose name is taken (`x'`), and a primed name is an ordinary name here, so
//! printing and reading back give the same term. A name no binder has may
//! name a built-in. Field and variant lists may end with a comma, as in Zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const Core = core.Core;
const Number = core.Number;
const Term = core.Term;

pub const Error = Allocator.Error || error{
    /// The text is not a term.
    SyntaxError,
    /// A name refers to no binder.
    UnknownName,
};

/// The term `source` spells. Names in the term point into `source`.
pub fn parse(c: *Core, source: []const u8) Error!Term {
    var p: Parser = .{ .core = c, .src = source };
    const t = try p.term();
    p.skipSpace();
    if (p.pos != p.src.len) return error.SyntaxError;
    return t;
}

//@ invariant |p| p.pos <= p.src.len
const Parser = struct {
    core: *Core,
    src: []const u8,
    pos: usize = 0,
    /// Names of the enclosing binders, innermost last.
    scope: std.ArrayList([]const u8) = .empty,

    fn term(p: *Parser) Error!Term {
        const c = p.core;
        if (p.eat("let")) {
            const q = p.multiplicity();
            const name = try p.ident();
            try p.expect("=");
            const value = try p.term();
            try p.expect(";");
            return c.let(q, name, value, try p.under(name));
        }
        if (p.eat("|")) {
            const name = try p.ident();
            try p.expect("|");
            return c.lambda(name, try p.under(name));
        }
        if (p.eat("rec")) {
            const name = try p.ident();
            try p.expect(":");
            const ty = try p.term();
            const measure = if (p.eat("decreases")) try p.term() else null;
            try p.expect("=");
            return c.rec(name, ty, measure, try p.under(name));
        }
        const start = p.pos;
        if (p.eat("(")) {
            const q = p.multiplicity();
            if (p.maybeIdent()) |name| {
                if (p.eat(":")) {
                    const domain = try p.term();
                    try p.expect(")");
                    try p.expect("->");
                    return c.pi(q, name, domain, try p.under(name));
                }
            }
            p.pos = start;
        }
        const left = try p.application();
        // Nothing can refer to the binder of `A -> B`.
        if (p.eat("->")) return c.pi(.many, "", left, try p.under(""));
        return left;
    }

    fn application(p: *Parser) Error!Term {
        var t = try p.atom();
        // Arguments and field names follow with no space, as printing writes them.
        while (p.pos < p.src.len) {
            switch (p.src[p.pos]) {
                '(' => {
                    p.pos += 1;
                    while (true) {
                        t = try p.core.app(t, try p.term());
                        if (p.eat(")")) break;
                        try p.expect(",");
                    }
                },
                '.' => {
                    p.pos += 1;
                    t = try p.core.field(t, try p.ident());
                },
                else => break,
            }
        }
        return t;
    }

    fn atom(p: *Parser) Error!Term {
        const c = p.core;
        if (p.eat("(")) {
            const t = try p.term();
            try p.expect(")");
            return t;
        }
        if (p.eat("@as")) {
            try p.expect("(");
            const ty = try p.term();
            try p.expect(",");
            const t = try p.term();
            try p.expect(")");
            return c.ann(t, ty);
        }
        if (p.eat("?")) {
            // Holes are numbered in creation order, so the number is not kept.
            _ = p.digits();
            return c.hole();
        }
        if (p.eat("#")) {
            const past = p.digits() orelse return error.SyntaxError;
            return c.variable(@intCast(p.scope.items.len + past));
        }
        if (p.eat("{")) {
            const name = try p.ident();
            try p.expect(":");
            const domain = try p.term();
            try p.expect("|");
            const property = try c.lambda(name, try p.under(name));
            try p.expect("}");
            return c.app(try c.app(try c.builtin(.Subset), domain), property);
        }
        if (p.eat("struct")) {
            try p.expect("{");
            return c.recordType(try p.list(core.Field, recordTypeField));
        }
        if (p.eat(".")) {
            if (p.eat("{")) return c.record(try p.list(core.Field, recordField));
            const name = try p.ident();
            // A payload follows with no space; without one it is `.{}`.
            if (p.pos < p.src.len and p.src[p.pos] == '(') {
                p.pos += 1;
                const payload = try p.term();
                try p.expect(")");
                return c.inject(name, payload);
            }
            return c.inject(name, try c.record(&.{}));
        }
        if (p.eat("union")) {
            try p.expect("(");
            try p.expect("enum");
            try p.expect(")");
            try p.expect("{");
            return c.sumType(try p.list(core.Field, variant));
        }
        if (p.eat("switch")) {
            try p.expect("(");
            const q = p.multiplicity();
            const scrutinee = try p.term();
            try p.expect(",");
            try p.expect("|");
            const motive_name = try p.ident();
            try p.expect("|");
            const motive = try p.under(motive_name);
            try p.expect(")");
            try p.expect("{");
            return c.match(q, scrutinee, motive_name, motive, try p.list(core.Branch, branch));
        }
        if (try p.integer()) |n| return c.int(n);
        const name = try p.ident();
        if (std.mem.eql(u8, name, "Type")) return c.sort(.type0);
        if (std.mem.eql(u8, name, "Type1")) return c.sort(.type1);
        const names = p.scope.items;
        for (0..names.len) |i| {
            if (std.mem.eql(u8, names[names.len - 1 - i], name)) return c.variable(@intCast(i));
        }
        if (std.meta.stringToEnum(core.Builtin, name)) |b| return c.builtin(b);
        return error.UnknownName;
    }

    /// Items separated by commas up to `}`, with an optional last comma.
    fn list(p: *Parser, comptime T: type, comptime item: fn (*Parser) Error!T) Error![]const T {
        var items: std.ArrayList(T) = .empty;
        while (!p.eat("}")) {
            try items.append(p.core.arena, try item(p));
            if (!p.eat(",")) {
                try p.expect("}");
                break;
            }
        }
        return items.items;
    }

    fn recordTypeField(p: *Parser) Error!core.Field {
        const name = try p.ident();
        try p.expect(":");
        return .{ .name = name, .term = try p.term() };
    }

    /// `a: A`, or `a` when the payload is `struct {}`.
    fn variant(p: *Parser) Error!core.Field {
        const name = try p.ident();
        if (!p.eat(":")) return .{ .name = name, .term = try p.core.recordType(&.{}) };
        return .{ .name = name, .term = try p.term() };
    }

    fn recordField(p: *Parser) Error!core.Field {
        try p.expect(".");
        const name = try p.ident();
        try p.expect("=");
        return .{ .name = name, .term = try p.term() };
    }

    /// `.a => |p| body`, or `.a => body` when the body ignores the payload.
    fn branch(p: *Parser) Error!core.Branch {
        try p.expect(".");
        const name = try p.ident();
        try p.expect("=>");
        var binder: []const u8 = "";
        if (p.eat("|")) {
            binder = try p.ident();
            try p.expect("|");
        }
        return .{ .name = name, .binder = binder, .body = try p.under(binder) };
    }

    /// The multiplicity `0` or `1` before a binder or scrutinee, or `many`
    /// when there is none. A `0` or `1` followed by `,` is a literal
    /// scrutinee instead.
    fn multiplicity(p: *Parser) core.Multiplicity {
        const start = p.pos;
        const q: core.Multiplicity = if (p.eat("0")) .zero else if (p.eat("1")) .one else return .many;
        p.skipSpace();
        if (p.pos < p.src.len and p.src[p.pos] == ',') {
            p.pos = start;
            return .many;
        }
        return q;
    }

    /// A decimal literal, with an optional `-`, if the text continues with one.
    fn integer(p: *Parser) Error!?Number {
        p.skipSpace();
        const start = p.pos;
        if (p.pos < p.src.len and p.src[p.pos] == '-') p.pos += 1;
        if (p.pos == p.src.len or !std.ascii.isDigit(p.src[p.pos])) {
            p.pos = start;
            return null;
        }
        while (p.pos < p.src.len and std.ascii.isDigit(p.src[p.pos])) p.pos += 1;
        return std.fmt.parseInt(Number, p.src[start..p.pos], 10) catch error.SyntaxError;
    }

    /// A term under one more binder, named `name`.
    fn under(p: *Parser, name: []const u8) Error!Term {
        try p.scope.append(p.core.arena, name);
        defer _ = p.scope.pop();
        return p.term();
    }

    fn skipSpace(p: *Parser) void {
        while (p.pos < p.src.len and std.ascii.isWhitespace(p.src[p.pos])) p.pos += 1;
    }

    /// Consumes `token` if the text continues with it. A word must end there,
    /// so `let` does not match the start of `letter`.
    fn eat(p: *Parser, token: []const u8) bool {
        p.skipSpace();
        const rest = p.src[p.pos..];
        if (!std.mem.startsWith(u8, rest, token)) return false;
        if (isNameChar(token[token.len - 1]) and rest.len > token.len and isNameChar(rest[token.len])) return false;
        p.pos += token.len;
        return true;
    }

    fn expect(p: *Parser, token: []const u8) Error!void {
        if (!p.eat(token)) return error.SyntaxError;
    }

    fn maybeIdent(p: *Parser) ?[]const u8 {
        p.skipSpace();
        const start = p.pos;
        if (start == p.src.len or !(std.ascii.isAlphabetic(p.src[start]) or p.src[start] == '_')) return null;
        while (p.pos < p.src.len and isNameChar(p.src[p.pos])) p.pos += 1;
        return p.src[start..p.pos];
    }

    fn ident(p: *Parser) Error![]const u8 {
        return p.maybeIdent() orelse error.SyntaxError;
    }

    fn digits(p: *Parser) ?u32 {
        const start = p.pos;
        while (p.pos < p.src.len and std.ascii.isDigit(p.src[p.pos])) p.pos += 1;
        return std.fmt.parseInt(u32, p.src[start..p.pos], 10) catch null;
    }

    fn isNameChar(ch: u8) bool {
        return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '\'';
    }
};
