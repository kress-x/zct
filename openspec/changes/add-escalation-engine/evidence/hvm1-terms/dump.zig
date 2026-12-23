//! Compares the checker's normalizer with the interaction-net evaluator on
//! every term that the normalizer got while the tests and the benchmark ran
//! (design D12), for `zig build compare`. Provisional name.
//!
//! usage: compare clean <folder>
//!        compare run <results> <limit in milliseconds> <recorded tests> <recorded benchmark>
//!        compare report <results> <report>
//!
//! `run` exits with 0 even when the evaluators differ; the report says so.
//! The results hold everything the report needs, so the same results give
//! the same report.

const std = @import("std");
const zct = @import("zct");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Core = zct.core.Core;
const Term = zct.core.Term;
const record = zct.inet.record;
const Store = record.Store;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const cwd = Io.Dir.cwd();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len == 3 and std.mem.eql(u8, args[1], "clean")) {
        try cwd.deleteTree(io, args[2]);
        return 0;
    }
    if (args.len == 6 and std.mem.eql(u8, args[1], "run")) {
        const limit: Io.Duration = .fromMilliseconds(try std.fmt.parseInt(i64, args[3], 10));
        var recorded: Recorded = .{ .store = .init(arena) };
        for (args[4..], 0..) |folder, source| try recorded.load(io, arena, folder, @fromBackingInt(@intCast(source)));
        for (std.enums.values(Source)) |source| {
            const calls = recorded.calls.get(source);
            if (calls == recorded.counted.get(source) and calls > 0) continue;
            std.debug.print("compare: error: the recordings of {s} hold {d} calls of the normalizer, which counted {d}\n", .{ args[4..][@backingInt(source)], calls, recorded.counted.get(source) });
            return 1;
        }
        const results = try compareAll(io, arena, &recorded, limit);
        var out: Io.Writer.Allocating = .init(arena);
        try results.write(&out.writer);
        try cwd.writeFile(io, .{ .sub_path = args[2], .data = out.written() });
        return 0;
    }
    if (args.len >= 5 and std.mem.eql(u8, args[1], "dump")) {
        var recorded: Recorded = .{ .store = .init(arena) };
        for (args[3..5], 0..) |folder, source| try recorded.load(io, arena, folder, @fromBackingInt(@intCast(source)));
        const big = try std.Thread.spawn(.{ .stack_size = 4 << 30 }, dumpOrDie, .{ io, arena, &recorded, args[2], args[5..] });
        big.join();
        return 0;
    }
    if (args.len == 4 and std.mem.eql(u8, args[1], "report")) {
        const results: Results = try .read(arena, try cwd.readFileAlloc(io, args[2], arena, .unlimited));
        var out: Io.Writer.Allocating = .init(arena);
        try results.report(arena, &out.writer);
        if (std.fs.path.dirname(args[3])) |folder| try cwd.createDirPath(io, folder);
        try cwd.writeFile(io, .{ .sub_path = args[3], .data = out.written() });
        return 0;
    }
    std.debug.print("usage: compare clean|run|report <paths...>\n", .{});
    return 2;
}

/// Where a term comes from.
const Source = enum(u1) { tests, bench };
const Counts = std.EnumArray(Source, u64);

/// The distinct terms of a set of recordings.
const Recorded = struct {
    store: Store,
    terms: std.AutoArrayHashMapUnmanaged(Term, Counts) = .empty,
    /// The calls that the recordings hold, and those that the normalizer
    /// counted.
    calls: Counts = .initFill(0),
    counted: Counts = .initFill(0),
    /// Whether each term mentions its context, once known.
    open: std.AutoHashMapUnmanaged(Term, bool) = .empty,
    shapes: std.AutoHashMapUnmanaged(Term, Shape) = .empty,

    fn load(r: *Recorded, io: Io, arena: Allocator, folder: []const u8, source: Source) !void {
        var dir = try Io.Dir.cwd().openDir(io, folder, .{ .iterate = true });
        defer dir.close(io);
        // In the order of their contents, since their names are random.
        var files: std.ArrayList([]const u8) = .empty;
        var iterator = dir.iterate();
        while (try iterator.next(io)) |entry| {
            if (std.mem.endsWith(u8, entry.name, ".terms")) {
                try files.append(arena, try dir.readFileAlloc(io, entry.name, arena, .unlimited));
            }
        }
        std.mem.sort([]const u8, files.items, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.before);
        for (files.items) |bytes| try r.read(arena, bytes, source);
    }

    fn read(r: *Recorded, arena: Allocator, bytes: []const u8, source: Source) !void {
        var reader: Io.Reader = .fixed(bytes);
        var terms: std.ArrayList(Term) = .empty;
        var calls: std.AutoArrayHashMapUnmanaged(Term, u64) = .empty;
        var counted: u32 = 0;
        while (reader.seek < reader.end) {
            const entry: record.Entry = @fromBackingInt(@intCast(try reader.takeByte()));
            switch (entry) {
                .node => {
                    _ = try reader.takeInt(u32, .little);
                    const node = try record.read(&reader, arena);
                    try terms.append(arena, (try r.store.intern(try record.mapped(arena, node, Renumbered{ .terms = terms.items }, 0))).term);
                },
                .call => {
                    counted = try reader.takeInt(u32, .little);
                    const term = terms.items[try reader.takeInt(u32, .little)];
                    const count = try calls.getOrPutValue(arena, term, 0);
                    count.value_ptr.* += 1;
                    r.calls.getPtr(source).* += 1;
                },
            }
        }
        r.counted.getPtr(source).* += counted;
        for (calls.keys(), calls.values()) |term, count| {
            const total = try r.terms.getOrPutValue(arena, try r.shared(arena, try r.closed(arena, term)), .initFill(0));
            total.value_ptr.getPtr(source).* += count;
        }
    }

    const Renumbered = struct {
        terms: []const Term,

        pub fn copy(s: Renumbered, t: Term, _: u32) anyerror!Term {
            return s.terms[@backingInt(t)];
        }
    };

    fn shapeOf(r: *Recorded, arena: Allocator, t: Term) anyerror!Shape {
        if (r.shapes.get(t)) |shape| return shape;
        const node = r.store.core.get(t);
        var measurer: Measurer = .{ .recorded = r, .arena = arena };
        if (node == .variable) measurer.shape.free = node.variable + 1 else _ = try record.mapped(arena, node, &measurer, 0);
        try r.shapes.put(arena, t, measurer.shape);
        return measurer.shape;
    }

    const Measurer = struct {
        recorded: *Recorded,
        arena: Allocator,
        shape: Shape = .{},

        pub fn copy(m: *Measurer, t: Term, depth: u32) anyerror!Term {
            const part = try m.recorded.shapeOf(m.arena, t);
            m.shape.free = @max(m.shape.free, part.free -| depth);
            m.shape.size +|= part.size;
            return t;
        }
    };

    /// `t` with the variables of the context numbered in the order in which
    /// it mentions them. They become holes: like a variable, a hole stands
    /// for itself, and `t` is then a closed term.
    fn closed(r: *Recorded, arena: Allocator, t: Term) !Term {
        var closer: Closer = .{ .recorded = r, .arena = arena };
        return closer.copy(t, 0);
    }

    /// `t`, which is closed, with a `let` for each value it uses more than
    /// once. The checker's scopes share such values, and a term that repeats
    /// them can be too large to evaluate, or even to write down.
    fn shared(r: *Recorded, arena: Allocator, t: Term) !Term {
        var sharer: Sharer = .{ .recorded = r, .arena = arena };
        try sharer.count(t);
        try sharer.order(t);
        const values = sharer.values.keys();
        const lets = try arena.alloc(Term, values.len);
        for (values, lets, 0..) |value, *let, i| let.* = try sharer.build(value, i);
        var body = try sharer.build(t, values.len);
        var i = lets.len;
        while (i > 0) {
            i -= 1;
            body = (try r.store.intern(.{ .let = .{ .multiplicity = .many, .name = "v", .value = lets[i], .body = body } })).term;
        }
        return body;
    }
};

const Sharer = struct {
    recorded: *Recorded,
    arena: Allocator,
    /// How often each term occurs in another.
    uses: std.AutoHashMapUnmanaged(Term, u32) = .empty,
    /// The terms that get a `let`, each after those it uses.
    values: std.AutoArrayHashMapUnmanaged(Term, void) = .empty,
    ordered: std.AutoHashMapUnmanaged(Term, void) = .empty,
    /// The `let`s around the term being built.
    around: usize = 0,
    root: Term = undefined,
    copies: std.AutoHashMapUnmanaged(struct { Term, u32 }, Term) = .empty,

    fn count(s: *Sharer, t: Term) anyerror!void {
        const entry = try s.uses.getOrPutValue(s.arena, t, 0);
        entry.value_ptr.* += 1;
        if (entry.value_ptr.* == 1) try s.visit(.count, t);
    }

    fn order(s: *Sharer, t: Term) anyerror!void {
        if ((try s.ordered.getOrPut(s.arena, t)).found_existing) return;
        try s.visit(.order, t);
        if (s.uses.get(t).? == 1) return;
        const shape = try s.recorded.shapeOf(s.arena, t);
        // A `let` for something small would cost more than it saves.
        if (shape.free == 0 and shape.size > 8) try s.values.put(s.arena, t, {});
    }

    fn visit(s: *Sharer, pass: Pass, t: Term) anyerror!void {
        _ = try record.mapped(s.arena, s.recorded.store.core.get(t), Visitor{ .sharer = s, .pass = pass }, 0);
    }

    const Pass = enum { count, order };
    const Visitor = struct {
        sharer: *Sharer,
        pass: Pass,

        pub fn copy(v: Visitor, t: Term, _: u32) anyerror!Term {
            switch (v.pass) {
                .count => try v.sharer.count(t),
                .order => try v.sharer.order(t),
            }
            return t;
        }
    };

    /// `t` as it stands under the first `around` of the `let`s.
    fn build(s: *Sharer, t: Term, around: usize) !Term {
        s.around = around;
        s.root = t;
        s.copies.clearRetainingCapacity();
        return s.copy(t, 0);
    }

    pub fn copy(s: *Sharer, t: Term, depth: u32) anyerror!Term {
        const store = &s.recorded.store;
        if (t != s.root or depth > 0) {
            if (s.values.getIndex(t)) |i| return (try store.intern(.{ .variable = @intCast(depth + s.around - 1 - i) })).term;
        }
        const node = store.core.get(t);
        if (node == .variable) return t;
        if (s.copies.get(.{ t, depth })) |same| return same;
        const new = (try store.intern(try record.mapped(s.arena, node, s, depth))).term;
        try s.copies.put(s.arena, .{ t, depth }, new);
        return new;
    }
};

/// How many binders around a term its variables reach, and how many nodes
/// it has with each repetition written out.
const Shape = struct { free: u32 = 0, size: u64 = 1 };

const Closer = struct {
    recorded: *Recorded,
    arena: Allocator,
    levels: std.AutoArrayHashMapUnmanaged(u32, void) = .empty,
    copies: std.AutoHashMapUnmanaged(Term, Term) = .empty,

    pub fn copy(s: *Closer, t: Term, _: u32) anyerror!Term {
        if (!try s.isOpen(t)) return t;
        if (s.copies.get(t)) |same| return same;
        const store = &s.recorded.store;
        const node = store.core.get(t);
        const new = (try store.intern(if (node == .variable)
            .{ .hole = record.context + @as(u32, @intCast((try s.levels.getOrPut(s.arena, node.variable)).index)) }
        else
            try record.mapped(s.arena, node, s, 0))).term;
        try s.copies.put(s.arena, t, new);
        return new;
    }

    fn isOpen(s: *Closer, t: Term) anyerror!bool {
        if (s.recorded.open.get(t)) |open| return open;
        const node = s.recorded.store.core.get(t);
        var inquirer: Inquirer = .{ .closer = s };
        if (node == .variable) {
            inquirer.open = node.variable >= record.context;
        } else {
            _ = try record.mapped(s.arena, node, &inquirer, 0);
        }
        try s.recorded.open.put(s.arena, t, inquirer.open);
        return inquirer.open;
    }

    const Inquirer = struct {
        closer: *Closer,
        open: bool = false,

        pub fn copy(v: *Inquirer, t: Term, _: u32) anyerror!Term {
            if (try v.closer.isOpen(t)) v.open = true;
            return t;
        }
    };
};

const Outcome = enum {
    /// Both evaluators give the same normal form.
    same,
    different,
    /// The interaction-net evaluator gave no result in time, ran past its
    /// size limit, or came to a net that spells no term.
    net_timed_out,
    net_too_large,
    net_broken,
    /// The normalizer gave none in time.
    normalizer_timed_out,
    /// Neither gave one.
    both_failed,

    /// Whether the net fails on a term that the normalizer handles.
    fn wrong(o: Outcome) bool {
        return switch (o) {
            .different, .net_timed_out, .net_too_large, .net_broken => true,
            .same, .normalizer_timed_out, .both_failed => false,
        };
    }

    fn text(o: Outcome) []const u8 {
        return switch (o) {
            .same => "same normal form",
            .different => "interaction net gives another normal form",
            .net_timed_out => "interaction net runs out of time",
            .net_too_large => "interaction net grows past its limit",
            .net_broken => "interaction net spells no term",
            .normalizer_timed_out => "normalizer runs out of time, interaction net does not",
            .both_failed => "neither gives a normal form in time",
        };
    }
};

const Result = struct {
    outcome: Outcome,
    calls: Counts,
    /// Nanoseconds, for the normal form and for its head alone.
    normalizer: u64 = 0,
    net: u64 = 0,
    normalizer_head: u64 = 0,
    net_head: u64 = 0,
    /// The pairs of nodes that the net rewrote.
    rewrites: u64 = 0,
    /// The term, cut short, where the report shows it.
    text: []const u8 = "",
};

/// Fails each request once the deadline has passed, which stops an evaluator
/// that has no limit of its own: it always asks for more in the end.
const Deadline = struct {
    io: Io,
    at: Io.Timestamp = .zero,
    child: Allocator,

    fn passed(d: *const Deadline) bool {
        return Io.Clock.awake.now(d.io).nanoseconds > d.at.nanoseconds;
    }

    fn allocator(d: *Deadline) Allocator {
        return .{ .ptr = d, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const d: *Deadline = @ptrCast(@alignCast(context));
        return if (d.passed()) null else d.child.rawAlloc(len, alignment, ret);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) bool {
        const d: *Deadline = @ptrCast(@alignCast(context));
        return d.child.rawResize(memory, alignment, len, ret);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) ?[*]u8 {
        const d: *Deadline = @ptrCast(@alignCast(context));
        return d.child.rawRemap(memory, alignment, len, ret);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const d: *Deadline = @ptrCast(@alignCast(context));
        d.child.rawFree(memory, alignment, ret);
    }
};

const Comparison = struct {
    io: Io,
    limit: Io.Duration,
    /// For the normalizer, which has no limit of its own.
    deadline: Deadline,
    limited: std.heap.ArenaAllocator,
    arena: std.heap.ArenaAllocator,

    fn init(c: *Comparison, io: Io, gpa: Allocator, limit: Io.Duration) void {
        c.* = .{
            .io = io,
            .limit = limit,
            .deadline = .{ .io = io, .child = gpa },
            .limited = undefined,
            .arena = .init(gpa),
        };
        c.limited = .init(c.deadline.allocator());
    }

    fn deinit(c: *Comparison) void {
        c.limited.deinit();
        c.arena.deinit();
    }

    /// Normalizes `t`, a closed term of `from`, with both evaluators.
    fn compare(c: *Comparison, from: *const Core, t: Term) !Result {
        var best: ?Result = null;
        // The best of three, unless they take long.
        for (0..3) |_| {
            const result = try c.once(from, t);
            if (best) |*b| {
                b.normalizer = @min(b.normalizer, result.normalizer);
                b.net = @min(b.net, result.net);
                b.normalizer_head = @min(b.normalizer_head, result.normalizer_head);
                b.net_head = @min(b.net_head, result.net_head);
            } else best = result;
            if (result.normalizer + result.net > 10 * std.time.ns_per_ms) break;
        }
        return best.?;
    }

    fn once(c: *Comparison, from: *const Core, t: Term) !Result {
        _ = c.limited.reset(.{ .retain_with_limit = 1 << 24 });
        _ = c.arena.reset(.{ .retain_with_limit = 1 << 24 });
        const arena = c.arena.allocator();
        // A core of its own, so that no term finds the memory another left.
        var core: Core = .init(arena);
        var copier: Copier = .{ .from = from, .to = &core };
        const term = try copier.copy(t, 0);
        // The checker reads these definitions once.
        for (std.enums.values(zct.core.Builtin)) |b| _ = try zct.normalize.builtinDefinition(&core, b);

        var result: Result = .{ .outcome = .same, .calls = .initFill(0) };
        const start = Io.Clock.awake.now(c.io);
        c.deadline.at = start.addDuration(c.limit);
        core.arena = c.limited.allocator();
        var head: ?Io.Timestamp = null;
        const normal: ?Term = normal: {
            const value = zct.normalize.eval(&core, null, term) catch |err| break :normal try c.late(err);
            head = Io.Clock.awake.now(c.io);
            break :normal zct.normalize.quote(&core, 0, value) catch |err| try c.late(err);
        };
        const middle = Io.Clock.awake.now(c.io);
        // It asks for memory in ever larger pieces, so it may end late.
        const in_time = normal != null and start.durationTo(middle).nanoseconds <= c.limit.nanoseconds;
        core.arena = arena;
        var budget: zct.inet.net.Budget = .init(c.io, c.limit);
        const other: zct.inet.net.Error!Term = zct.inet.terms.normalize(&core, arena, term, &budget);
        const stop = Io.Clock.awake.now(c.io);
        result.normalizer = @intCast(start.durationTo(middle).nanoseconds);
        result.net = @intCast(middle.durationTo(stop).nanoseconds);
        result.normalizer_head = @intCast(start.durationTo(head orelse middle).nanoseconds);
        result.net_head = @intCast(middle.durationTo(budget.head orelse stop).nanoseconds);
        result.rewrites = budget.rewrites;
        if (!in_time) {
            result.outcome = if (other) |_| .normalizer_timed_out else |_| .both_failed;
        } else if (other) |o| {
            if (!zct.inet.terms.same(&core, normal.?, o)) result.outcome = .different;
        } else |err| result.outcome = switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TimedOut => .net_timed_out,
            error.TooLarge => .net_too_large,
            error.BrokenNet => .net_broken,
        };
        return result;
    }

    /// Null for the normalizer's result if `err` says it is out of time.
    fn late(c: *Comparison, err: Allocator.Error) Allocator.Error!?Term {
        return if (c.deadline.passed()) null else err;
    }
};

/// Copies a term to another core, keeping what it shares.
const Copier = struct {
    from: *const Core,
    to: *Core,
    copies: std.AutoHashMapUnmanaged(Term, Term) = .empty,

    pub fn copy(s: *Copier, t: Term, _: u32) anyerror!Term {
        if (s.copies.get(t)) |same| return same;
        const new = try s.to.add(try record.mapped(s.to.arena, s.from.get(t), s, 0));
        try s.copies.put(s.to.arena, t, new);
        return new;
    }
};

/// How many of the slowest terms of each evaluator the report shows, and of
/// the terms on which they differ.
const shown = 10;
const shown_differences = 100;

fn compareAll(io: Io, arena: Allocator, recorded: *const Recorded, limit: Io.Duration) !Results {
    var comparison: Comparison = undefined;
    comparison.init(io, std.heap.smp_allocator, limit);
    defer comparison.deinit();
    const list = try arena.alloc(Result, recorded.terms.count());
    for (recorded.terms.keys(), recorded.terms.values(), list) |term, calls, *result| {
        result.* = try comparison.compare(&recorded.store.core, term);
        result.calls = calls;
    }
    const results: Results = .{
        .limit = @intCast(@divTrunc(limit.nanoseconds, std.time.ns_per_ms)),
        .calls = recorded.calls,
        .counted = recorded.counted,
        .list = list,
    };
    // Only what the report shows needs its text.
    for (list, 0..) |*result, i| {
        if (result.outcome != .same) result.text = try textOf(arena, &recorded.store.core, recorded.terms.keys()[i]);
    }
    for ([_]Evaluator{ .normalizer, .net }) |evaluator| {
        for (try results.slowest(arena, evaluator)) |i| {
            if (list[i].text.len == 0) list[i].text = try textOf(arena, &recorded.store.core, recorded.terms.keys()[i]);
        }
    }
    return results;
}

fn textOf(arena: Allocator, core: *const Core, t: Term) ![]const u8 {
    var buffer: [400]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    var cut = false;
    core.print(arena, &out, t) catch |err| switch (err) {
        error.WriteFailed => cut = true,
        error.OutOfMemory => return err,
    };
    // `#0` and so on, as `print` shows other variables bound outside.
    var text: std.ArrayList(u8) = .empty;
    var rest: []const u8 = out.buffered();
    while (std.mem.indexOfScalar(u8, rest, '?')) |at| {
        const digits = for (rest[at + 1 ..], 0..) |byte, i| {
            if (!std.ascii.isDigit(byte)) break i;
        } else rest.len - at - 1;
        const hole = std.fmt.parseInt(u32, rest[at + 1 ..][0..digits], 10) catch 0;
        try text.appendSlice(arena, rest[0..at]);
        if (hole >= record.context) try text.print(arena, "#{d}", .{hole - record.context}) else try text.print(arena, "?{d}", .{hole});
        rest = rest[at + 1 + digits ..];
    }
    try text.appendSlice(arena, rest);
    if (cut or text.items.len > 200) {
        text.shrinkRetainingCapacity(@min(text.items.len, 197));
        try text.appendSlice(arena, "...");
    }
    return text.items;
}

const Evaluator = enum { normalizer, net };

const Results = struct {
    /// Milliseconds for each term and evaluator.
    limit: u64,
    calls: Counts,
    counted: Counts,
    list: []Result,

    fn write(r: Results, w: *Io.Writer) !void {
        try w.print("{d}\t{d}\t{d}\t{d}\t{d}\n", .{ r.limit, r.calls.get(.tests), r.calls.get(.bench), r.counted.get(.tests), r.counted.get(.bench) });
        for (r.list) |x| {
            try w.print("{t}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{s}\n", .{ x.outcome, x.calls.get(.tests), x.calls.get(.bench), x.normalizer, x.net, x.normalizer_head, x.net_head, x.rewrites, x.text });
        }
    }

    fn read(arena: Allocator, bytes: []const u8) !Results {
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        var head = std.mem.splitScalar(u8, lines.next() orelse return error.InvalidResults, '\t');
        var numbers: [5]u64 = undefined;
        for (&numbers) |*n| n.* = try nextNumber(&head);
        var list: std.ArrayList(Result) = .empty;
        while (lines.next()) |line| {
            var parts = std.mem.splitScalar(u8, line, '\t');
            const outcome = std.meta.stringToEnum(Outcome, parts.next().?) orelse return error.InvalidResults;
            var n: [7]u64 = undefined;
            for (&n) |*x| x.* = try nextNumber(&parts);
            try list.append(arena, .{
                .outcome = outcome,
                .calls = .init(.{ .tests = n[0], .bench = n[1] }),
                .normalizer = n[2],
                .net = n[3],
                .normalizer_head = n[4],
                .net_head = n[5],
                .rewrites = n[6],
                .text = parts.rest(),
            });
        }
        return .{
            .limit = numbers[0],
            .calls = .init(.{ .tests = numbers[1], .bench = numbers[2] }),
            .counted = .init(.{ .tests = numbers[3], .bench = numbers[4] }),
            .list = list.items,
        };
    }

    fn nextNumber(parts: *std.mem.SplitIterator(u8, .scalar)) !u64 {
        return std.fmt.parseInt(u64, parts.next() orelse return error.InvalidResults, 10);
    }

    /// The indices of the terms that took `evaluator` longest.
    fn slowest(r: Results, arena: Allocator, evaluator: Evaluator) ![]const usize {
        const order = try arena.alloc(usize, r.list.len);
        for (order, 0..) |*o, i| o.* = i;
        std.mem.sort(usize, order, Slower{ .list = r.list, .evaluator = evaluator }, Slower.before);
        return order[0..@min(shown, order.len)];
    }

    const Slower = struct {
        list: []const Result,
        evaluator: Evaluator,

        fn before(s: Slower, a: usize, b: usize) bool {
            return time(s.list[a], s.evaluator) > time(s.list[b], s.evaluator);
        }
    };

    fn time(x: Result, evaluator: Evaluator) u64 {
        return switch (evaluator) {
            .normalizer => x.normalizer,
            .net => x.net,
        };
    }

    const Total = struct { terms: u64 = 0, normalizer: u64 = 0, net: u64 = 0, normalizer_head: u64 = 0, net_head: u64 = 0 };

    /// The time of each call from `source`, or of each term once if null, on
    /// the terms that both evaluators finish.
    fn total(r: Results, source: ?Source) Total {
        var t: Total = .{};
        for (r.list) |x| {
            const calls = if (source) |s| x.calls.get(s) else 1;
            t.terms += @intFromBool(calls > 0);
            if (x.outcome != .same and x.outcome != .different) continue;
            t.normalizer += x.normalizer * calls;
            t.net += x.net * calls;
            t.normalizer_head += x.normalizer_head * calls;
            t.net_head += x.net_head * calls;
        }
        return t;
    }

    /// Whether the checker should switch, by the rule of the
    /// evaluator-comparison spec: faster on the benchmark, with no wrong
    /// result and no failure on a term the normalizer handles.
    fn switches(r: Results) bool {
        for (r.list) |x| if (x.outcome.wrong()) return false;
        const bench = r.total(.bench);
        return bench.net < bench.normalizer and bench.net_head < bench.normalizer_head;
    }

    fn report(r: Results, arena: Allocator, w: *Io.Writer) !void {
        try w.writeAll(
            \\<!-- covers: src/inet/ src/normalize.zig bench/compare.zig -->
            \\
            \\# The normalizer and an interaction-net evaluator
            \\
            \\<!-- `zig build compare` writes this file. Do not edit it. -->
            \\
            \\zct normalizes core terms with its own evaluator, `src/normalize.zig`. `src/inet/` holds another one, ported from Victor Taelin's abstract-algorithm, which reduces terms as interaction nets. This report compares them on every term that the normalizer got while `zig build test` runs the files in `tests/` and `examples/bugs/`, and while the benchmark runs.
            \\
            \\
        );
        var failures: std.EnumArray(Outcome, u64) = .initFill(0);
        for (r.list) |x| failures.getPtr(x.outcome).* += 1;
        var wrong: usize = 0;
        for (r.list) |x| wrong += @intFromBool(x.outcome.wrong());
        const bench = r.total(.bench);
        try w.writeAll("## Conclusion\n\n");
        try w.print("{s} On the benchmark's terms the interaction net takes ", .{
            if (r.switches()) "The checker should switch to the interaction-net evaluator." else "The checker keeps its normalizer.",
        });
        try ratio(w, bench.net, bench.normalizer);
        try w.writeAll(" the normalizer's time for a normal form and ");
        try ratio(w, bench.net_head, bench.normalizer_head);
        try w.print(" for its head alone. It fails on {d} of all {d} terms where the normalizer does not. The rule is to switch only for an evaluator that is faster on the benchmark and right on every term.\n\n", .{ wrong, r.list.len });

        try w.writeAll("## Terms\n\n| | Calls | Calls recorded | Different terms |\n|---|---:|---:|---:|\n");
        for (std.enums.values(Source)) |source| {
            try w.print("| {s} | {d} | {d} | {d} |\n", .{ label(source), r.counted.get(source), r.calls.get(source), r.total(source).terms });
        }
        try w.print("\nTerms that differ only in the variables around them count as one. A value that a term uses more than once is a `let`, as the checker's scopes share it, and `#0`, `#1` and so on are the variables around the term. Each evaluator gets {d} ms for a term.\n\n", .{r.limit});

        try w.writeAll("## Results\n\n| Result | Terms |\n|---|---:|\n");
        for (std.enums.values(Outcome)) |outcome| try w.print("| {s} | {d} |\n", .{ outcome.text(), failures.get(outcome) });
        try w.writeAll("\n");

        try w.writeAll("## Time\n\n| | Normalizer | Interaction net | Ratio |\n|---|---:|---:|---:|\n");
        for ([_]struct { []const u8, ?Source }{ .{ "Each term once", null }, .{ "Tests, each call", .tests }, .{ "Benchmark, each call", .bench } }) |row| {
            const t = r.total(row[1]);
            for ([_]struct { []const u8, u64, u64 }{ .{ "normal form", t.normalizer, t.net }, .{ "head only", t.normalizer_head, t.net_head } }) |times| {
                try w.print("| {s}, {s} | ", .{ row[0], times[0] });
                try duration(w, times[1]);
                try w.writeAll(" | ");
                try duration(w, times[2]);
                try w.writeAll(" | ");
                try ratio(w, times[2], times[1]);
                try w.writeAll(" |\n");
            }
        }
        try w.writeAll(
            \\
            \\These are the terms that both evaluators finish. The checker compares types from the head down and stops at the first difference, so it seldom needs a whole normal form: the times for the head alone are nearer to its use. The interaction net's time includes translating the term to a net and, for a normal form, reading it back.
            \\
            \\
        );

        if (wrong > 0) {
            try w.writeAll("## Terms that only the normalizer gets right\n\nThe number is the term's place in `zig-out/comparison.tsv`.\n\n");
            if (wrong > shown_differences) try w.print("The first {d}:\n\n", .{shown_differences});
            try w.writeAll("| Number | Result | Calls | Normalizer | Term |\n|---:|---|---:|---:|---|\n");
            var left: usize = shown_differences;
            for (r.list, 1..) |x, i| {
                if (!x.outcome.wrong() or left == 0) continue;
                left -= 1;
                try w.print("| {d} | {s} | {d} | ", .{ i, x.outcome.text(), x.calls.get(.tests) + x.calls.get(.bench) });
                try duration(w, x.normalizer);
                try w.writeAll(" | ");
                try code(w, x.text);
                try w.writeAll(" |\n");
            }
            try w.writeAll("\n");
        }
        for ([_]Evaluator{ .normalizer, .net }) |evaluator| {
            try w.print("## The {s}'s slowest terms\n\n| Normalizer | Interaction net | Rewrites | Term |\n|---:|---:|---:|---|\n", .{switch (evaluator) {
                .normalizer => "normalizer",
                .net => "interaction net",
            }});
            for (try r.slowest(arena, evaluator)) |i| {
                const x = r.list[i];
                try w.writeAll("| ");
                try duration(w, x.normalizer);
                try w.writeAll(" | ");
                try duration(w, x.net);
                try w.print(" | {d} | ", .{x.rewrites});
                try code(w, x.text);
                try w.writeAll(" |\n");
            }
            if (evaluator == .normalizer) try w.writeAll("\n");
        }
    }

    fn label(source: Source) []const u8 {
        return switch (source) {
            .tests => "Tests",
            .bench => "Benchmark",
        };
    }

    fn duration(w: *Io.Writer, ns: u64) !void {
        if (ns >= 100 * std.time.ns_per_ms) return w.print("{d:.2} s", .{@as(f64, @floatFromInt(ns)) / std.time.ns_per_s});
        if (ns >= 100 * std.time.ns_per_us) return w.print("{d:.2} ms", .{@as(f64, @floatFromInt(ns)) / std.time.ns_per_ms});
        return w.print("{d:.2} µs", .{@as(f64, @floatFromInt(ns)) / std.time.ns_per_us});
    }

    fn ratio(w: *Io.Writer, a: u64, b: u64) !void {
        if (b == 0) return w.writeAll("no");
        try w.print("{d:.1}x", .{@as(f64, @floatFromInt(a)) / @as(f64, @floatFromInt(b))});
    }

    /// A term in a cell of a Markdown table, where `|` would end it.
    fn code(w: *Io.Writer, text: []const u8) !void {
        try w.writeByte('`');
        for (text) |byte| {
            if (byte == '|') try w.writeByte('\\');
            try w.writeByte(byte);
        }
        try w.writeByte('`');
    }
};

/// Records `sources`, as if a test had normalized each.
fn recordedFrom(arena: Allocator, sources: []const []const u8) !Recorded {
    var recorded: Recorded = .{ .store = .init(arena) };
    var parsed: Core = .init(arena);
    for (sources) |source| {
        const term = try zct.syntax.parse(&parsed, source);
        var copier: Interner = .{ .from = &parsed, .store = &recorded.store };
        try recorded.terms.put(arena, try copier.copy(term, 0), .init(.{ .tests = 1, .bench = 0 }));
    }
    return recorded;
}

const Interner = struct {
    from: *const Core,
    store: *Store,

    pub fn copy(s: *Interner, t: Term, _: u32) anyerror!Term {
        return (try s.store.intern(try record.mapped(s.store.core.arena, s.from.get(t), s, 0))).term;
    }
};

test "a term that copies a copy of itself is recorded as a failure, and the run goes on" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const recorded = try recordedFrom(arena, &.{
        "(|x| x(x))(|s| |z| s(s(z)))",
        "(|x| x(x))(|x| x)",
        "add(1, 2)",
    });
    const results = try compareAll(std.testing.io, arena, &recorded, .fromMilliseconds(100));
    try std.testing.expect(results.list[0].outcome != .same);
    try std.testing.expectEqual(.same, results.list[1].outcome);
    try std.testing.expectEqual(.same, results.list[2].outcome);
    try std.testing.expect(!results.switches());
}

test "a normalizer that takes too long runs out of time" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // With no time at all, its first request for memory comes too late.
    const recorded = try recordedFrom(arena, &.{"(|x| 3)(1)"});
    var comparison: Comparison = undefined;
    comparison.init(std.testing.io, std.testing.allocator, .fromMilliseconds(0));
    defer comparison.deinit();
    const result = try comparison.compare(&recorded.store.core, recorded.terms.keys()[0]);
    try std.testing.expectEqual(.normalizer_timed_out, result.outcome);
}

test "the same results give the same report, also after they are written and read" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const recorded = try recordedFrom(arena, &.{ "(|x| x(x))(|s| |z| s(s(z)))", "add(1, 2)" });
    const results = try compareAll(std.testing.io, arena, &recorded, .fromMilliseconds(100));
    var first: Io.Writer.Allocating = .init(arena);
    try results.report(arena, &first.writer);
    var written: Io.Writer.Allocating = .init(arena);
    try results.write(&written.writer);
    var second: Io.Writer.Allocating = .init(arena);
    try (try Results.read(arena, written.written())).report(arena, &second.writer);
    try std.testing.expectEqualStrings(first.written(), second.written());
    try std.testing.expect(std.mem.indexOf(u8, first.written(), "The checker keeps its normalizer.") != null);
}

test "a value used twice gets a let, outside the values that use it" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const large = "struct { a: le(0, 1), b: le(1, 2) }";
    const larger = "struct { a: " ++ large ++ ", b: " ++ large ++ " }";
    var recorded = try recordedFrom(arena, &.{"|x| .{ .a = " ++ larger ++ ", .b = |y| " ++ larger ++ ", .c = x }"});
    const t = try recorded.shared(arena, recorded.terms.keys()[0]);
    try std.testing.expectEqualStrings(
        "let v = " ++ large ++ "; let v' = struct { a: v, b: v }; |x| .{ .a = v', .b = |y| v', .c = x }",
        try textOf(arena, &recorded.store.core, t),
    );
}

test "a repeated value that uses a variable of the term stays where it is" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source = "|x| .{ .a = struct { a: le(x, 1), b: le(1, x) }, .b = struct { a: le(x, 1), b: le(1, x) } }";
    var recorded = try recordedFrom(arena, &.{source});
    const t = try recorded.shared(arena, recorded.terms.keys()[0]);
    try std.testing.expectEqualStrings(source, try textOf(arena, &recorded.store.core, t));
}

test "the checker switches only for an evaluator that is faster and never fails" {
    var list = [_]Result{
        .{ .outcome = .same, .calls = .init(.{ .tests = 1, .bench = 1 }), .normalizer = 20, .normalizer_head = 10, .net = 10, .net_head = 5 },
        .{ .outcome = .both_failed, .calls = .init(.{ .tests = 1, .bench = 0 }) },
    };
    const results: Results = .{ .limit = 1, .calls = .initFill(2), .counted = .initFill(2), .list = &list };
    try std.testing.expect(results.switches());
    for ([_]Outcome{ .different, .net_timed_out, .net_too_large, .net_broken }) |outcome| {
        list[1].outcome = outcome;
        try std.testing.expect(!results.switches());
    }
    list[1].outcome = .same;
    list[0].net_head = 11;
    try std.testing.expect(!results.switches());
}

test "terms that differ only in their context are one" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var recorded: Recorded = .{ .store = .init(arena) };
    const s = &recorded.store;
    var closed: [2]Term = undefined;
    for ([_][2]u32{ .{ 0, 1 }, .{ 5, 2 } }, &closed) |levels, *t| {
        const f = (try s.intern(.{ .variable = record.context + levels[0] })).term;
        const x = (try s.intern(.{ .variable = record.context + levels[1] })).term;
        t.* = try recorded.closed(arena, (try s.intern(.{ .app = .{ .func = f, .arg = x } })).term);
    }
    try std.testing.expectEqual(closed[0], closed[1]);
    try std.testing.expectEqualStrings("#0(#1)", try textOf(arena, &s.core, closed[0]));
}


// --- POC: terms, normal forms and times for HVM1 ---

const L = zct.inet.lambda.Lambda;
const Printer = struct {
    w: *Io.Writer,
    arena: Allocator,
    fits: bool = true,
    levels: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    depth: u32 = 0,
    written: usize = 0,

    const small: i256 = 1 << 59;

    fn opText(o: anytype) []const u8 {
        return switch (o) {
            .add => "+",
            .sub => "-",
            .mul => "*",
        };
    }
    fn int(p: *Printer, n: i256) !void {
        if (n >= small or n < -small) p.fits = false;
        const m: u64 = @intCast(@mod(n, 1 << 60));
        try p.w.print("{d}", .{m});
    }
    /// HVM1 source.
    fn source(p: *Printer, t: *const L) anyerror!void {
        switch (t.*) {
            .variable => |b| try p.w.print("x{d}", .{b}),
            .lambda => |l| {
                try p.w.print("λx{d} ", .{l.binder});
                try p.source(l.body);
            },
            .apply => |a| {
                if (a.function.* == .apply and a.function.apply.function.* == .constant and a.function.apply.function.constant == .operation) {
                    try p.w.print("({s} ", .{opText(a.function.apply.function.constant.operation)});
                    try p.source(a.function.apply.argument);
                } else {
                    try p.w.writeAll("(");
                    try p.source(a.function);
                }
                try p.w.writeAll(" ");
                try p.source(a.argument);
                try p.w.writeAll(")");
            },
            .constant => |k| switch (k) {
                .int => |n| try p.int(n),
                .symbol => |s| try p.w.print("(S{d})", .{s}),
                .operation => |o| try p.w.print("λya λyb ({s} ya yb)", .{opText(o)}),
                .partial => unreachable,
            },
            .recursive => |r| {
                try p.w.writeAll("(Rec ");
                try p.source(r.folded);
                try p.w.writeAll(" ");
                try p.source(r.unfolded);
                try p.w.writeAll(")");
            },
        }
    }
    /// The normal form with variables by level, which no name changes.
    fn canonical(p: *Printer, t: *const L) anyerror!void {
        p.written += 1;
        if (p.written > 20_000_000) return error.TooLong;
        switch (t.*) {
            .variable => |b| try p.w.print("v{d}", .{p.levels.get(b).?}),
            .lambda => |l| {
                try p.w.writeAll("\\");
                try p.levels.put(p.arena, l.binder, p.depth);
                p.depth += 1;
                defer p.depth -= 1;
                try p.canonical(l.body);
            },
            .apply => |a| {
                const f = a.function;
                if (f.* == .constant and f.constant == .operation) {
                    try p.w.print("\\({s} ", .{opText(f.constant.operation)});
                    p.depth += 1;
                    defer p.depth -= 1;
                    try p.canonical(a.argument);
                    return p.w.print(" v{d})", .{p.depth - 1});
                }
                if (f.* == .constant and f.constant == .partial) {
                    try p.w.print("({s} ", .{opText(f.constant.partial.operation)});
                    try p.int(f.constant.partial.first);
                } else if (f.* == .apply and f.apply.function.* == .constant and f.apply.function.constant == .operation) {
                    try p.w.print("({s} ", .{opText(f.apply.function.constant.operation)});
                    try p.canonical(f.apply.argument);
                } else {
                    try p.w.writeAll("(");
                    try p.canonical(f);
                }
                try p.w.writeAll(" ");
                try p.canonical(a.argument);
                try p.w.writeAll(")");
            },
            .constant => |k| switch (k) {
                .int => |n| try p.int(n),
                .symbol => |s| try p.w.print("S{d}", .{s}),
                .operation => |o| try p.w.print("\\\\({s} v{d} v{d})", .{ opText(o), p.depth, p.depth + 1 }),
                .partial => |x| {
                    try p.w.print("\\({s} ", .{opText(x.operation)});
                    try p.int(x.first);
                    try p.w.print(" v{d})", .{p.depth});
                },
            },
            .recursive => return error.BrokenNet,
        }
    }
};

fn heavy(c: *Core, which: usize) !Term {
    const v0 = try c.variable(0);
    const v1 = try c.variable(1);
    const v2 = try c.variable(2);
    const two = try c.lambda("f", try c.lambda("x", try c.app(v1, try c.app(v1, v0))));
    const add = try c.builtin(.add);
    const one = try c.int(1);
    switch (which) {
        0 => { // add 1, 2^20 times
            var g = try c.lambda("x", try c.app(try c.app(add, v0), one));
            for (0..20) |_| g = try c.app(two, g);
            return c.app(g, try c.int(0));
        },
        1 => { // Church `not`, 2^20 times
            var g = try c.lambda("b", try c.lambda("t", try c.lambda("e", try c.app(try c.app(v2, v0), v1))));
            for (0..20) |_| g = try c.app(two, g);
            return c.app(g, try c.lambda("t", try c.lambda("e", v1)));
        },
        3, 4, 5 => { // a copy that copies a copy: let c = two; c(c) ...
            const inc = try c.lambda("x", try c.app(try c.app(add, v0), one));
            var body = try c.app(v0, v0);
            if (which == 5) body = try c.app(body, v0);
            if (which != 4) body = try c.app(try c.app(body, inc), try c.int(0));
            return c.app(try c.lambda("c", body), two);
        },
        else => { // a tree of 2^20 additions
            var g = try c.lambda("u", try c.app(try c.app(add, v0), one));
            for (0..20) |_| {
                const both = try c.app(try c.app(add, try c.app(v1, v0)), try c.app(v1, v0));
                g = try c.app(try c.lambda("h", try c.lambda("u", both)), g);
            }
            return c.app(g, try c.int(2));
        },
    }
}

fn dump(io: Io, arena: Allocator, recorded: *const Recorded, folder: []const u8, extras: []const [:0]const u8) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, folder);
    var sources: Io.Writer.Allocating = .init(arena);
    var forms: Io.Writer.Allocating = .init(arena);
    var times: Io.Writer.Allocating = .init(arena);
    var c: Comparison = undefined;
    const count = recorded.terms.count();
    for (0..count + 6) |i| {
        const synthetic = i >= count;
        const calls: u64 = if (synthetic) 0 else recorded.terms.values()[i].get(.bench);
        var extra = synthetic;
        const all = extras.len > 0 and std.mem.eql(u8, extras[0], "all");
        for (extras) |e| {
            if (all) break;
            if (try std.fmt.parseInt(usize, e, 10) == i) extra = true;
        }
        if (all != (calls == 0 and !synthetic) and !extra) continue;
        if (all and synthetic) continue;
        const kind: u8 = if (synthetic) 'H' else if (extra) 'X' else if (all) 'T' else 'B';
        const limit: Io.Duration = .fromMilliseconds(if (extra) 2_000 else 100);
        c.init(io, std.heap.smp_allocator, limit);
        defer c.deinit();
        const id = if (synthetic) 900000 + i - count else i;
        try times.writer.print("{d}\t{c}\t{d}", .{ id, kind, calls });
        for (0..if (all) 1 else 5) |round| {
            _ = c.limited.reset(.{ .retain_with_limit = 1 << 24 });
            _ = c.arena.reset(.{ .retain_with_limit = 1 << 24 });
            const a = c.arena.allocator();
            var core: Core = .init(a);
            var term: Term = undefined;
            if (synthetic) term = try heavy(&core, i - count) else {
                var copier: Copier = .{ .from = &recorded.store.core, .to = &core };
                term = try copier.copy(recorded.terms.keys()[i], 0);
            }
            for (std.enums.values(zct.core.Builtin)) |b| _ = try zct.normalize.builtinDefinition(&core, b);
            // As many fresh cores as `batch`, evaluated in one timed region,
            // since most terms take less than the clock's 42 ns tick.
            const batch: usize = if (kind == 'B') 20 else 1;
            const cores = try a.alloc(Core, batch);
            const terms = try a.alloc(Term, batch);
            const values = try a.alloc(*const zct.normalize.Value, batch);
            for (cores, terms, 0..) |*k, *t, n| {
                if (batch == 1) {
                    k.* = core;
                    t.* = term;
                } else {
                    k.* = .init(a);
                    var copier: Copier = .{ .from = &core, .to = k };
                    t.* = try copier.copy(term, 0);
                    for (std.enums.values(zct.core.Builtin)) |b| _ = try zct.normalize.builtinDefinition(k, b);
                }
                _ = n;
                k.arena = c.limited.allocator();
            }
            const start = Io.Clock.awake.now(io);
            c.deadline.at = start.addDuration(limit);
            var head: Io.Timestamp = start;
            const ok = ok: {
                for (cores, terms, values) |*k, t, *v| v.* = zct.normalize.eval(k, null, t) catch break :ok false;
                head = Io.Clock.awake.now(io);
                for (cores, values) |*k, v| _ = zct.normalize.quote(k, 0, v) catch break :ok false;
                break :ok true;
            };
            const stop = Io.Clock.awake.now(io);
            if (batch == 1) core = cores[0];
            core.arena = a;
            try times.writer.print("\t{d}\t{d}\t{d}", .{ @intFromBool(ok), start.durationTo(head).nanoseconds, start.durationTo(stop).nanoseconds });
            if (round > 0) continue;
            var budget: zct.inet.net.Budget = .init(io, limit);
            var e: zct.inet.terms.Encoder = .{ .core = &core, .arena = a, .budget = &budget };
            try e.collect(term);
            const encoded = try e.encode(term);
            var p: Printer = .{ .w = &sources.writer, .arena = a };
            try p.w.print("{d}\t{c}\t{d}\t", .{ id, kind, calls });
            try p.source(encoded);
            try p.w.print("\t{d}\n", .{@intFromBool(p.fits)});
            budget = .init(io, limit);
            const mark = forms.writer.end;
            var q: Printer = .{ .w = &forms.writer, .arena = a };
            try q.w.print("{d}\t", .{id});
            failed: {
                const normal = zct.inet.lambda.normalize(a, encoded, &budget) catch |err| {
                    try q.w.print("FAIL {t}", .{err});
                    break :failed;
                };
                q.canonical(normal) catch |err| {
                    forms.writer.end = mark;
                    try q.w.print("{d}\tFAIL {t}", .{ id, err });
                };
            }
            try q.w.print("\t{d}\n", .{@intFromBool(q.fits)});
        }
        try times.writer.writeAll("\n");
    }
    var dir = try cwd.openDir(io, folder, .{});
    defer dir.close(io);
    try dir.writeFile(io, .{ .sub_path = "terms.hvm", .data = sources.written() });
    try dir.writeFile(io, .{ .sub_path = "forms.txt", .data = forms.written() });
    try dir.writeFile(io, .{ .sub_path = "times.tsv", .data = times.written() });
}

fn dumpOrDie(io: Io, arena: Allocator, recorded: *const Recorded, folder: []const u8, extras: []const [:0]const u8) void {
    dump(io, arena, recorded, folder, extras) catch |err| std.debug.panic("{t}", .{err});
}
