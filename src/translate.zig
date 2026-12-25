//! Translates the checked functions of a Zig file into core terms and
//! checks them (design D3, steps 4 and 5, and D5). Provisional name.
//!
//! A function becomes a term annotated with its type: a lambda for each
//! function it calls, typed by that function's signature and contract, then
//! one for each parameter, followed for an integer parameter by two erased
//! ones whose types are its Zig type's bounds, and for a slice by two for
//! its length's, then an erased one for each condition of its precondition.
//! The body becomes a `let` for each value it computes. Each operation that
//! can fail adds an erased `let` of a hole whose type claims it does not
//! fail. The checker records each hole the facts do not prove, and each one
//! is an error at its operation.
//!
//! A call claims the callee's precondition with the arguments put in, and
//! gives a new value of its return type, with the callee's postconditions
//! as facts about it. Each `return` claims the function's postconditions. A
//! contract is read with the arithmetic of the integers, since only the
//! checker evaluates it.
//!
//! The body is translated in continuation-passing style: each statement
//! gets the statements after it, so a branch translates the rest of the
//! function on each of its paths, under that path's facts. A comparison
//! becomes a `switch` on `decideLt`, `decideLe` or `decideEq`, whose
//! payload proves the comparison or its negation, and `and`, `or` and `!`
//! become nested ones. A `var` names its latest value, so an assignment
//! changes only which value the name stands for. An `if` or `switch` that
//! yields a value joins its paths in a `Subset` of the value's type, whose
//! proof carries the type's range past the join.
//!
//! Ghost code, the `//@` lines that are not a word, joins the statements
//! it sits among: a ghost block before a statement comes before it, and one
//! before a block's closing brace comes last. Its names are locals that
//! real code does not see. It may read real variables but not assign them,
//! write memory or return, since the compiled program never runs it, and a
//! ghost `switch` on an integer must cover every value, since Zig does not
//! check it.
//!
//! A `while` or `for` loop becomes a local recursive function whose
//! parameters are the variables the loop assigns, and the `for` loop's
//! counter, with the loop's invariant as its precondition and its
//! `decreases` measure, when it has one, as the recursion's. The function
//! holds one iteration followed by a call to itself, and the rest of the
//! enclosing function after the loop, once for each way out of it. Entry
//! and each back edge claim the invariant, and each back edge claims the
//! measure is at least zero and smaller than at the loop's head. A variable
//! the loop assigns keeps, inside the loop and after it, only its type's
//! range and the facts the invariant states.
//!
//! A function with a `decreases` measure claims, at each call into its own
//! cycle of recursive functions, that its measure is at least zero and that
//! the callee's measure, with the arguments put in, is smaller. A call from
//! a measured function to one in its cycle that zct does not check, or that
//! has no measure, is an error, since nothing then bounds the recursion.
//! `totality.zig` finds the cycles. A recursive function without a measure
//! is still checked, as partial.
//!
//! An optional is an `Option` and an error union a `Result`, whose errors
//! are opaque. `x.?` claims `x != null`, which a test, a capture or
//! `orelse` proves. A `try`, or a `catch` or `orelse` that leaves, at the
//! top of a statement becomes a `match` that translates the statement and
//! the rest once for the payload, and an `E!T` function's postconditions
//! hold of its success value, for its returns and for its callers.
//!
//! Wrapping arithmetic, `@truncate` and `<<` by a literal are exact modular
//! arithmetic: `x` wraps to `x - k * 2^n`, where `k` is the floor of `(x -
//! min) / 2^n`. Signed division and remainder, and shifts by a variable,
//! give some value of their type, with no more facts about it.
//!
//! So far a checked function may use `const` and `var` declarations, `=`,
//! compound assignments of the operators below, `if`, `switch` on integers,
//! enums and bools, blocks, `while` and `for` over slices and ranges, with
//! a continue expression, `else` and a label, `break` and `continue`,
//! calls to the file's functions, `assert`, `comptime assert` and
//! blocks, `@memcpy`, `@memmove`, `unreachable`, `return` and ghost code of `const`,
//! `if`, `switch`, blocks, `assert` and `unreachable`, with expressions
//! of parameters, locals, the file's integer constants, integer, char, bool and enum literals, `+`, `-`, `*`, their wrapping
//! forms, `/`, `%`, `<<`, `>>`, unary `-` and `-%`, `@divTrunc`,
//! `@divFloor`, `@rem`, `@mod`, `@intCast`, `@truncate`, indexing, slicing,
//! comparisons, `and`, `or`, `!` and `.len`. Any other construct is an
//! error at it and ends the paths that reach it.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const core = @import("core.zig");
const Core = core.Core;
const Number = core.Number;
const Term = core.Term;
const Multiplicity = core.Multiplicity;
const arith = @import("arith.zig");
const check = @import("check.zig");
const explain = @import("explain.zig");
const annotations = @import("annotations.zig");
const Block = annotations.Block;
const timing = @import("timing.zig");
const totality = @import("totality.zig");
const Message = @import("source.zig").Message;
const ownership = @import("ownership.zig");
const effects = @import("effects.zig");
const flow = @import("flow.zig");
const Escalation = @import("escalation.zig").Escalation;

/// A file of a run that parses, with its annotation blocks and what each
/// of its `@import`s resolves to (cli spec, "Imports and modules").
/// Provisional name.
pub const Unit = struct {
    tree: Ast,
    blocks: []const Block,
    /// The containers of `tree`, as `containersOf` finds them.
    containers: []const ContainerDecl,
    /// The call whose `(`, or the address whose `&`, each token of `tree`
    /// is, as `operatorsOf` finds them. zct translates no body of the
    /// standard library, whose files have none here. Provisional name.
    operators: []const Node.OptionalIndex = &.{},
    /// The rules of its structs, as `rulesIn` finds them.
    rules: []const StructRule = &.{},
    imports: []const Import = &.{},
    /// For a file of the standard library, its path from `lib/std`, such as
    /// `mem.zig`.
    library: ?[]const u8 = null,
};

/// Reads files of the standard library. Provisional name.
pub const Library = struct {
    context: *anyopaque,
    /// The text of the file at `path` from `lib/std`, or null if it cannot
    /// be read. It must outlive the run's units.
    read: *const fn (context: *anyopaque, path: []const u8) Allocator.Error!?[:0]const u8,
};

/// The files of a run that parse, and after them those of the standard
/// library, each read when code first names something it declares. Several
/// threads may read them at once, after the first has called `classify` and
/// `declared`. Provisional name.
pub const Units = struct {
    arena: Allocator,
    io: Io,
    /// The run's own files. None is added once a function is translated.
    list: std.ArrayList(Unit) = .empty,
    library: ?Library = null,
    /// Held while a thread reads or changes the two fields below.
    lock: Io.Mutex = .init,
    /// The index of each library file that was looked for, by its path, or
    /// null if zct cannot read it. It depends on which thread asked first,
    /// so nothing that zct prints may follow its order.
    by_path: std.StringHashMapUnmanaged(?u32) = .empty,
    opened: std.ArrayList(Unit) = .empty,
    /// The items of `opened`, for threads that do not hold the lock. The
    /// list moves as it grows, and what it leaves behind stays as it is.
    /// Provisional name.
    opened_at: std.atomic.Value([*]const Unit) = .init(&.{}),
    /// What the call graph of the run's own files says of their functions,
    /// by unit. The units of the standard library have none. Provisional
    /// name.
    classified: ?[]const totality.Classification = null,
    table: ?*const Table = null,
    /// What functions without a flow do, as code first calls each, and the
    /// lock for it. Provisional names.
    effects: effects.Known = .empty,
    effects_lock: Io.Mutex = .init,
    /// What the ownership passes analyze: a flow for each checked function
    /// that zct could translate. Provisional name.
    flows: std.ArrayList(ownership.Flow) = .empty,

    /// Reads the call graph of the run's own units.
    fn classify(units: *Units) Allocator.Error![]const totality.Classification {
        if (units.classified) |known| return known;
        const inputs = try units.arena.alloc(totality.Input, units.list.items.len);
        for (units.list.items, inputs) |unit, *input| input.* = .{ .tree = unit.tree, .blocks = unit.blocks, .imports = unit.imports };
        units.classified = try totality.classifyAll(units.arena, inputs);
        return units.classified.?;
    }

    /// The contracts that zct has for the standard library. Provisional
    /// name.
    fn declared(units: *Units) Allocator.Error!*const Table {
        if (units.table) |known| return known;
        const table = try units.arena.create(Table);
        table.* = try .parse(units.arena);
        units.table = table;
        return table;
    }

    /// The unit `u`, whose index `open` gave if it is not one of the run's
    /// own.
    fn at(units: *const Units, u: u32) Unit {
        const own = units.list.items;
        return if (u < own.len) own[u] else units.opened_at.load(.acquire)[u - own.len];
    }

    /// The index of the library file at `path` from `lib/std`.
    fn open(units: *Units, path: []const u8) Allocator.Error!?u32 {
        units.lock.lockUncancelable(units.io);
        defer units.lock.unlock(units.io);
        if (units.by_path.get(path)) |known| return known;
        const outer = timing.enter(.parse);
        defer timing.leave(outer);
        const own = try units.arena.dupe(u8, path);
        const index = try units.parse(own);
        try units.by_path.put(units.arena, own, index);
        return index;
    }

    fn parse(units: *Units, path: []const u8) Allocator.Error!?u32 {
        const library = units.library orelse return null;
        const text = try library.read(library.context, path) orelse return null;
        const tree = try Ast.parse(units.arena, text, .{});
        if (tree.errors.len > 0) return null;
        const opened = &units.opened;
        if (opened.items.len == opened.capacity) {
            // Not `ensureUnusedCapacity`, which frees the old items.
            var bigger: std.ArrayList(Unit) = try .initCapacity(units.arena, @max(16, 2 * opened.capacity));
            bigger.appendSliceAssumeCapacity(opened.items);
            opened.* = bigger;
        }
        opened.appendAssumeCapacity(.{ .tree = tree, .blocks = &.{}, .containers = try containersOf(units.arena, tree), .library = path });
        units.opened_at.store(opened.items.ptr, .release);
        return @intCast(units.list.items.len + opened.items.len - 1);
    }
};

/// A line `//@ invariant |s| P` before the struct `node`: what holds of
/// every value of it that code can see. Provisional name.
pub const StructRule = struct {
    node: Node.Index,
    name: []const u8,
    capture: []const u8,
    expr: Expr,
    /// The parts of the value that `expr` names, each as the fields to go
    /// through, such as `buf`, `len`.
    parts: []const []const []const u8,

    /// Whether an assignment to the field at the path `names` of a value may
    /// change whether the rule holds of it.
    fn names(rule: StructRule, path: []const []const u8) bool {
        for (rule.parts) |part| {
            const n = @min(part.len, path.len);
            for (part[0..n], path[0..n]) |a, b| {
                if (!std.mem.eql(u8, a, b)) break;
            } else return true;
        }
        return false;
    }
};

/// The rules of the structs of `tree`, the file `unit`, in source order.
/// Provisional name.
pub fn rulesIn(arena: Allocator, tree: Ast, blocks: []const Block, unit: u32) Allocator.Error![]const StructRule {
    var rules: std.ArrayList(StructRule) = .empty;
    for (blocks) |block| {
        if (block.word != .invariant) continue;
        const keyword = annotations.structAt(tree, block.token) orelse continue;
        const text = block.text orelse continue;
        const node = for (0..tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            var buffer: [2]Node.Index = undefined;
            const full = tree.fullContainerDecl(&buffer, node) orelse continue;
            if (node != .root and full.ast.main_token == keyword) break node;
        } else unreachable;
        const capture = totality.plainName(block.capture.?);
        var parts: std.ArrayList([]const []const u8) = .empty;
        const last = text.tree.lastToken(text.node);
        var token = text.tree.firstToken(text.node);
        while (token <= last) : (token += 1) {
            if (text.tree.tokenTag(token) != .identifier or !std.mem.eql(u8, totality.plainName(text.tree.tokenSlice(token)), capture)) continue;
            if (token > 0 and text.tree.tokenTag(token - 1) == .period) continue;
            var part: std.ArrayList([]const u8) = .empty;
            while (token + 2 <= last and text.tree.tokenTag(token + 1) == .period and text.tree.tokenTag(token + 2) == .identifier) {
                token += 2;
                try part.append(arena, text.tree.tokenSlice(token));
            }
            try parts.append(arena, part.items);
        }
        try rules.append(arena, .{
            .node = node,
            .name = tree.tokenSlice(keyword - @as(u32, if (tree.tokenTag(keyword - 1) == .equal) 2 else 3)),
            .capture = capture,
            .expr = .{ .tree = text.tree, .base = text.base, .node = text.node, .unit = unit },
            .parts = parts.items,
        });
    }
    return rules.items;
}

/// A struct, enum, union or opaque that a file declares. Provisional name.
pub const ContainerDecl = struct {
    node: Node.Index,
    /// For one in the body of a function, the names of the `comptime T: type`
    /// parameters of the functions around it, which its code may name.
    outer: ?[]const []const u8 = null,
    /// What each function, `const` and `var` that it declares is called.
    members: std.StringHashMapUnmanaged(Node.Index) = .empty,
};

/// The containers that `tree` declares, the file's own struct included,
/// allocated from `arena`.
pub fn containersOf(arena: Allocator, tree: Ast) Allocator.Error![]const ContainerDecl {
    var containers: std.ArrayList(ContainerDecl) = .empty;
    var functions: std.ArrayList(Node.Index) = .empty;
    for (0..tree.nodes.len) |i| {
        const node: Node.Index = @fromBackingInt(@intCast(i));
        var buffer: [2]Node.Index = undefined;
        if (tree.fullContainerDecl(&buffer, node)) |full| {
            var container: ContainerDecl = .{ .node = node };
            for (full.ast.members) |member| {
                _ = try container.members.getOrPutValue(arena, memberName(tree, member) orelse continue, member);
            }
            try containers.append(arena, container);
        }
        if (tree.nodeTag(node) == .fn_decl) try functions.append(arena, node);
    }
    for (containers.items) |*container| {
        if (container.node == .root) continue;
        const token = tree.firstToken(container.node);
        var names: std.ArrayList([]const u8) = .empty;
        var inside = false;
        for (functions.items) |function| {
            if (token < tree.firstToken(function) or tree.lastToken(function) < token) continue;
            inside = true;
            var buffer: [1]Node.Index = undefined;
            var it = tree.fullFnProto(&buffer, function).?.iterate(&tree);
            while (it.next()) |param| {
                if (typeParameter(tree, param)) try names.append(arena, tree.tokenSlice(param.name_token orelse continue));
            }
        }
        if (inside) container.outer = names.items;
    }
    return containers.items;
}

/// What an `@import` of a file names, other than `std`: the argument's
/// value, such as `util` or `../lib/util.zig`, and the index of the unit
/// it resolves to, if zct has it. Provisional name.
pub const Import = totality.Import;

/// Memory that the checks of a file's functions use one after another, so
/// that each writes where the one before did instead of in new pages (design
/// D5 and D6). Provisional name.
const Warm = struct {
    gpa: Allocator,
    function: std.heap.ArenaAllocator,
    scratch: std.heap.ArenaAllocator,
    nodes: std.ArrayList(core.Node) = .empty,
    evaluated: std.ArrayList(core.Evaluated) = .empty,
    kept: usize = max_kept,

    /// How much of its arena, and of each list, a function leaves to the
    /// next, on all threads together.
    const max_kept = 64 << 20;

    fn init(gpa: Allocator) Warm {
        return .{ .gpa = gpa, .function = .init(gpa), .scratch = .init(gpa) };
    }

    fn deinit(w: *Warm) void {
        w.function.deinit();
        w.scratch.deinit();
        w.nodes.deinit(w.gpa);
        w.evaluated.deinit(w.gpa);
    }

    /// An empty core in this memory, for one function until `take`.
    fn lend(w: *Warm) Core {
        var c: Core = .init(w.function.allocator());
        c.scratch = &w.scratch;
        c.lists = w.gpa;
        c.nodes = w.nodes;
        c.evaluated = w.evaluated;
        w.nodes = .empty;
        w.evaluated = .empty;
        return c;
    }

    /// Takes the memory of `c` back. What `c` holds is no longer valid: its
    /// values would be wrong for the terms of the next function.
    fn take(w: *Warm, c: *Core) void {
        w.nodes = c.nodes;
        w.nodes.clearRetainingCapacity();
        if (w.nodes.capacity * @sizeOf(core.Node) > w.kept) w.nodes.clearAndFree(w.gpa);
        w.evaluated = c.evaluated;
        w.evaluated.clearRetainingCapacity();
        if (w.evaluated.capacity * @sizeOf(core.Evaluated) > w.kept) w.evaluated.clearAndFree(w.gpa);
        _ = w.function.reset(.{ .retain_with_limit = w.kept });
    }
};

/// A file to check, and what checking it finds. Provisional name.
pub const Checked = struct {
    /// The file's index in the run's units.
    unit: u32,
    /// Its messages so far, which those of the check follow.
    messages: std.ArrayList(Message),
    summary: Summary = .{},
    /// The instances of its generic functions that were checked.
    instances: []const Instance = &.{},
};

/// Checks the functions of `files` that their annotation blocks select, and
/// appends to each file's messages an error for each claim zct cannot prove
/// and each construct it cannot translate. A call through an `@import` of
/// another unit takes the callee's signature and contract from that unit.
/// `escalation` says on how many threads. `gpa` backs what the functions
/// need, which is freed at the end; the messages are allocated from
/// `arena`. Both must be safe to use from several threads.
pub fn checkFiles(gpa: Allocator, arena: Allocator, units: *Units, files: []Checked, escalation: Escalation) Allocator.Error!void {
    const classified = try units.classify();
    _ = try units.declared();
    const outputs = try arena.alloc(Output, files.len);
    var round: Round = .{ .gpa = gpa, .arena = arena, .units = units, .files = files, .outputs = outputs };
    defer round.deinit();
    for (files, outputs, 0..) |file, *output, i| {
        output.* = .{ .messages = file.messages };
        var visits: Visits = .{ .arena = arena };
        const f = try fileAt(gpa, arena, units, file.unit, output, &visits);
        for (classified[file.unit].endless) |call| try f.unmeasured(call.offset, call.unmeasured);
        for (f.functions, 0..) |function, index| switch (function.status) {
            // A generic function is checked once for each instance that
            // checked code calls.
            .checked => if (!f.generic(function.node)) try round.jobs.append(arena, .{ .file = @intCast(i), .function = @intCast(index) }),
            .trusted => try f.trust(function.node),
            .unchecked, .malformed => {},
        };
    }
    try round.run(escalation);
    var warm: Warm = .init(gpa);
    defer warm.deinit();
    for (files, outputs) |file, *output| {
        var visits: Visits = .{ .arena = arena };
        const f = try fileAt(gpa, arena, units, file.unit, output, &visits);
        try f.bodiless();
        try f.checkRules(&warm);
    }
    // Checking an instance may queue more, which are the next round. The
    // generic functions still without one follow the last.
    const queued = try arena.alloc(usize, files.len);
    @memset(queued, 0);
    var any_type = false;
    while (true) {
        round.jobs.clearRetainingCapacity();
        for (outputs, queued, 0..) |output, *done, i| {
            for (output.instances.items[done.*..], done.*..) |inst, k| {
                try round.jobs.append(arena, .{ .file = @intCast(i), .function = inst.function, .instance = k });
            }
            done.* = output.instances.items.len;
        }
        if (round.jobs.items.len == 0) {
            if (any_type) break;
            any_type = true;
            for (files, outputs) |file, *output| {
                var visits: Visits = .{ .arena = arena };
                const f = try fileAt(gpa, arena, units, file.unit, output, &visits);
                try f.queueForAnyType();
            }
            continue;
        }
        try round.run(escalation);
    }
    try round.release();
    for (files, outputs) |*file, *output| {
        var visits: Visits = .{ .arena = arena };
        const f = try fileAt(gpa, arena, units, file.unit, output, &visits);
        try f.lawsProven();
        try f.declaredInBodies();
        try f.uncheckedCallees();
        try f.uncheckedOperations();
        try f.callsFromUnchecked();
        try f.compileLogs();
        std.mem.sort(Message, output.summary.notes.items, {}, earlier);
        file.messages = output.messages;
        file.summary = output.summary;
        file.instances = output.instances.items;
        try units.flows.appendSlice(units.arena, output.flows.items);
    }
}

/// Functions that can be checked in any order, on any number of threads:
/// each has its own output, which is added to that of its file once all are
/// done, in the order of `jobs`. Provisional name.
const Round = struct {
    gpa: Allocator,
    arena: Allocator,
    units: *Units,
    files: []const Checked,
    /// What was found so far in each of `files`.
    outputs: []Output,
    jobs: std.ArrayList(Job) = .empty,
    /// The indexes of `jobs`, the function with the most tokens first, which
    /// is likely the longest to check.
    order: std.ArrayList(u32) = .empty,
    /// The memory of each thread.
    warm: std.ArrayList(Warm) = .empty,
    /// The generic functions checked for unknown types. What they found
    /// waits for `release`, since code checked later may call them.
    any_type: std.ArrayList(Job) = .empty,

    /// The function `function` of the file `file` to check: the instance
    /// `instance` of the file's queue, if it is generic. Provisional name.
    const Job = struct { file: u32, function: u32, instance: ?usize = null, output: Output = .{} };

    fn deinit(r: *Round) void {
        for (r.warm.items) |*w| w.deinit();
    }

    fn run(r: *Round, escalation: Escalation) Allocator.Error!void {
        const threads = @min(escalation.jobs, r.jobs.items.len);
        while (r.warm.items.len < threads) try r.warm.append(r.arena, .init(r.gpa));
        for (r.warm.items) |*w| w.kept = Warm.max_kept / threads;
        r.order.clearRetainingCapacity();
        for (0..r.jobs.items.len) |i| try r.order.append(r.arena, @intCast(i));
        std.mem.sort(u32, r.order.items, r, longer);
        try escalation.run(r, r.jobs.items.len);
        for (r.jobs.items) |*job| {
            if (try r.found(job)) continue;
            // The functions before this one left no room for an instance
            // that it calls, which it now sees.
            job.output = .{};
            try r.check(&r.warm.items[0], job);
            std.debug.assert(try r.found(job));
        }
    }

    /// Adds what `job` found to that of its file, as `Output.add` does.
    fn found(r: *Round, job: *const Job) Allocator.Error!bool {
        const output = &r.outputs[job.file];
        const waits = if (job.instance) |i| output.instances.items[i].call == null else false;
        if (!waits) return output.add(r.arena, job.output);
        if (!try output.add(r.arena, .{ .instances = job.output.instances })) return false;
        try r.any_type.append(r.arena, job.*);
        return true;
    }

    /// Adds what the functions checked for unknown types found, but for
    /// those that a call then gave a type.
    fn release(r: *Round) Allocator.Error!void {
        outer: for (r.any_type.items) |job| {
            const output = &r.outputs[job.file];
            for (output.instances.items) |inst| if (inst.function == job.function and inst.call != null) continue :outer;
            std.debug.assert(try output.add(r.arena, job.output));
        }
    }

    fn longer(r: *Round, a: u32, b: u32) bool {
        return r.tokens(a) > r.tokens(b);
    }

    fn tokens(r: *Round, i: u32) usize {
        const job = r.jobs.items[i];
        const unit = r.files[job.file].unit;
        const tree = r.units.list.items[unit].tree;
        const node = r.units.classified.?[unit].functions[job.function].node;
        return tree.lastToken(node) - tree.firstToken(node);
    }

    /// Checks the function of the `i`th job in `order` on the thread
    /// `thread`.
    pub fn work(r: *Round, thread: usize, i: usize) Allocator.Error!void {
        const outer = timing.enter(.translate);
        defer timing.leave(outer);
        try r.check(&r.warm.items[thread], &r.jobs.items[r.order.items[i]]);
    }

    fn check(r: *Round, warm: *Warm, job: *Job) Allocator.Error!void {
        // Freed with what else the function needs.
        var visits: Visits = .{ .arena = warm.function.allocator() };
        var f = try fileAt(r.gpa, r.arena, r.units, r.files[job.file].unit, &job.output, &visits);
        f.queued = r.outputs[job.file].instances.items;
        if (job.instance) |i| try f.instance(warm, i) else try f.translate(warm, job.function, &.{}, true);
    }
};

/// A function whose precondition gets `conditions` too, to see what they
/// prove, as if the code asserted them after its other `assert` calls.
/// Provisional name.
pub const Trial = struct { of: FunctionAt, conditions: []const Expr };

/// The function `function` of `File.functions` in the unit `unit`.
pub const FunctionAt = struct { unit: u32, function: u32 };

/// An error in a function, once for each path that leads to it. Provisional
/// name.
pub const Finding = struct { offset: usize, text: []const u8, claim: ?Claim = null };

/// What zct could not prove. Provisional name.
pub const Claim = struct {
    /// In the words of the source.
    source: []const u8,
    /// With each local replaced by what it stands for, when the claim is a
    /// comparison of integers.
    solved: ?[]const u8,
    /// Whether it is false wherever the code makes it.
    refuted: bool,
};

/// What checking a function again finds. Provisional name.
pub const Found = struct {
    errors: std.ArrayList(Finding) = .empty,
    /// Each claim in the words of the source, once for each path that makes
    /// it.
    claimed: std.ArrayList(struct { offset: usize, source: []const u8 }) = .empty,
    /// The checked functions it calls.
    calls: std.ArrayList(FunctionAt) = .empty,
    /// Whether evaluating a condition of the trial may trap.
    traps: bool = false,
    /// Whether zct found values that meet the conditions of the trial and
    /// the function's own precondition.
    possible: bool = false,
};

/// Checks functions of a run again, after `checkFiles`, each thread in
/// memory of its own. Provisional name.
pub const Again = struct {
    gpa: Allocator,
    units: *Units,
    files: []const Checked,
    warm: []Warm,

    pub fn init(gpa: Allocator, arena: Allocator, units: *Units, files: []const Checked, threads: usize) Allocator.Error!Again {
        const warm = try arena.alloc(Warm, threads);
        for (warm) |*w| {
            w.* = .init(gpa);
            w.kept = Warm.max_kept / threads;
        }
        return .{ .gpa = gpa, .units = units, .files = files, .warm = warm };
    }

    pub fn deinit(a: Again) void {
        for (a.warm) |*w| w.deinit();
    }

    pub fn functions(a: Again, unit: u32) []const totality.Function {
        return a.units.classified.?[unit].functions;
    }

    /// Checks the function at `place`, or each of its instances if it is
    /// generic, on the thread `thread`. The result is allocated from
    /// `arena`.
    pub fn check(a: Again, arena: Allocator, thread: usize, place: FunctionAt, trial: ?Trial) Allocator.Error!Found {
        const warm = &a.warm[thread];
        var found: Found = .{};
        const node = a.functions(place.unit)[place.function].node;
        const instances = for (a.files) |file| {
            if (file.unit == place.unit) break file.instances;
        } else unreachable;
        var next: usize = 0;
        while (true) {
            var output: Output = .{ .found = &found };
            var visits: Visits = .{ .arena = warm.function.allocator() };
            var f = try fileAt(a.gpa, arena, a.units, place.unit, &output, &visits);
            f.queued = instances;
            f.trial = trial;
            const bindings: []const TypeBinding = if (f.generic(node)) bindings: {
                while (next < instances.len and instances[next].function != place.function) next += 1;
                if (next == instances.len) return found;
                defer next += 1;
                break :bindings instances[next].bindings;
            } else &.{};
            try f.translate(warm, place.function, bindings, false);
            for (output.messages.items, 0..) |m, i| {
                if (m.kind == .@"error") try found.errors.append(arena, .{ .offset = m.offset, .text = m.text, .claim = output.claims.get(i) });
            }
            if (!f.generic(node)) return found;
        }
    }

    /// The offset where a line goes that is to follow the `assert` calls at
    /// the start of the function at `place`.
    pub fn start(a: Again, arena: Allocator, place: FunctionAt) Allocator.Error!usize {
        var output: Output = .{};
        var visits: Visits = .{ .arena = arena };
        const f = try fileAt(a.gpa, arena, a.units, place.unit, &output, &visits);
        const node = f.functions[place.function].node;
        const body = f.tree.nodeData(node).node_and_node[1];
        const asserts = (try f.contract(arena, node)).asserts.len;
        var buffer: [2]Node.Index = undefined;
        const body_statements = f.tree.blockStatements(&buffer, body).?;
        const token = if (asserts < body_statements.len) f.tree.firstToken(body_statements[asserts]) else f.tree.lastToken(body);
        var at: usize = f.tree.tokenStart(token);
        for (f.blocks) |block| if (block.token == token) {
            at = @min(at, block.start);
        };
        return at;
    }

    /// The condition `text` as an `assert` at the start of the function at
    /// `place`, or null if it does not parse, may do more than compute a
    /// value, or names something that is not visible there.
    pub fn condition(a: Again, arena: Allocator, place: FunctionAt, text: []const u8) Allocator.Error!?Expr {
        const tree = try Ast.parse(arena, try std.fmt.allocPrintSentinel(arena, guess_head ++ "{s});", .{text}, 0), .{});
        if (tree.errors.len > 0) return null;
        const file = a.units.list.items[place.unit];
        const node = a.functions(place.unit)[place.function].node;
        const call_ = tree.fullVarDecl(tree.rootDecls()[0]).?.ast.init_node.unwrap().?;
        var buffer: [1]Node.Index = undefined;
        const params = (tree.fullCall(&buffer, call_) orelse return null).ast.params;
        if (params.len != 1) return null;
        for (0..tree.nodes.len) |i| {
            const n: Node.Index = @fromBackingInt(@intCast(i));
            switch (tree.nodeTag(n)) {
                .root, .simple_var_decl => {},
                .bool_and, .bool_or, .bool_not, .less_than, .less_or_equal, .greater_than, .greater_or_equal, .equal_equal, .bang_equal => {},
                .add, .sub, .mul, .div, .mod, .negation, .grouped_expression, .number_literal, .char_literal, .enum_literal => {},
                .identifier, .field_access, .deref, .array_access, .unwrap_optional => {},
                .builtin_call_two => {
                    const pure = [_][]const u8{ "@as", "@min", "@max", "@divFloor", "@divTrunc", "@intFromBool", "@backingInt" };
                    for (pure) |name| {
                        if (std.mem.eql(u8, name, tree.tokenSlice(tree.nodeMainToken(n)))) break;
                    } else return null;
                },
                else => if (n != call_) return null,
            }
        }
        var proto_buffer: [1]Node.Index = undefined;
        const proto = file.tree.fullFnProto(&proto_buffer, node).?;
        const head = tree.firstToken(params[0]);
        for (head..tree.tokens.len) |i| {
            const token: Ast.TokenIndex = @intCast(i);
            if (tree.tokenTag(token) != .identifier or tree.tokenTag(token - 1) == .period) continue;
            const name = tree.tokenSlice(token);
            for ([_][]const u8{ "null", "true", "false" }) |known| {
                if (std.mem.eql(u8, name, known)) break;
            } else {
                var it = proto.iterate(&file.tree);
                while (it.next()) |param| {
                    if (std.mem.eql(u8, file.tree.tokenSlice(param.name_token orelse continue), name)) break;
                } else if (std.mem.eql(u8, name, "_") or memberAt(file.tree, file.containers, proto.ast.fn_token, name) == null) return null;
            }
        }
        // Names are looked up from where the text would be, which must be in
        // the function's container.
        const last = file.tree.lastToken(node);
        const end = file.tree.tokenStart(last) + 1;
        return .{ .tree = tree, .base = end -| tree.source.len, .node = params[0], .unit = place.unit, .guess = true };
    }

    /// How the function at `place` may call `std.debug.assert`.
    pub fn assertName(a: Again, place: FunctionAt) []const u8 {
        const file = a.units.list.items[place.unit];
        const token = file.tree.firstToken(a.functions(place.unit)[place.function].node);
        if (memberAt(file.tree, file.containers, token, "assert") != null) return "assert";
        return if (memberAt(file.tree, file.containers, token, "std") != null) "std.debug.assert" else "assert";
    }

    const guess_head = "const _ = assert(";
};

/// The unit `index` of `units`, one of the run's own, ready to translate.
/// Provisional name.
fn fileAt(gpa: Allocator, arena: Allocator, units: *Units, index: u32, output: *Output, visits: *Visits) Allocator.Error!File {
    const unit = units.list.items[index];
    const classification = &(try units.classify())[index];
    return .{
        .gpa = gpa,
        .arena = arena,
        .units = units,
        .index = index,
        .tree = unit.tree,
        .blocks = unit.blocks,
        .output = output,
        .file_wide = annotations.fileWide(unit.blocks),
        .functions = classification.functions,
        .by_node = &classification.by_node,
        .operators = unit.operators,
        .visits = visits,
        .table = try units.declared(),
    };
}

/// What the function `node` states: its contract and, if it is a law or a
/// lemma with a body, how many of its first statements are hypotheses.
/// Provisional name.
pub const Stated = struct { node: Node.Index, contract: Contract, hypotheses: ?usize };

/// What each named function of the unit `index` of `units` states, in
/// source order, allocated from `arena`. Provisional name.
pub fn statedBy(gpa: Allocator, arena: Allocator, units: *Units, index: u32) Allocator.Error![]const Stated {
    var output: Output = .{};
    var visits: Visits = .{ .arena = arena };
    const file = try fileAt(gpa, arena, units, index, &output, &visits);
    const tree = file.tree;
    var out: std.ArrayList(Stated) = .empty;
    for (0..tree.nodes.len) |i| {
        const node: Node.Index = @fromBackingInt(@intCast(i));
        const body = tree.nodeTag(node) == .fn_decl;
        if (!body) {
            var buffer: [1]Node.Index = undefined;
            if ((tree.fullFnProto(&buffer, node) orelse continue).name_token == null) continue;
            // The prototype of a function with a body is a node too.
            if (tree.tokenTag(tree.lastToken(node) + 1) == .l_brace) continue;
        }
        const proof = body and totality.kindOf(tree, file.blocks, node).proof();
        try out.append(arena, .{ .node = node, .contract = try file.contract(arena, node), .hypotheses = if (proof) try file.hypotheses(node) else null });
    }
    std.mem.sort(Stated, out.items, tree, struct {
        fn less(t: Ast, a: Stated, b: Stated) bool {
            return t.firstToken(a.node) < t.firstToken(b.node);
        }
    }.less);
    return out.items;
}

/// The node whose operator each token of `tree` is, for those that
/// `Unit.operators` holds, allocated from `arena`.
pub fn operatorsOf(arena: Allocator, tree: Ast) Allocator.Error![]const Node.OptionalIndex {
    const operators = try arena.alloc(Node.OptionalIndex, tree.tokens.len);
    @memset(operators, .none);
    for (0..tree.nodes.len) |i| {
        const node: Node.Index = @fromBackingInt(@intCast(i));
        switch (tree.nodeTag(node)) {
            .call_one, .call_one_comma, .call, .call_comma, .address_of, .slice_open, .slice, .slice_sentinel, .assign_destructure => operators[tree.nodeMainToken(node)] = node.toOptional(),
            .builtin_call_two, .builtin_call_two_comma => if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@field")) {
                operators[tree.nodeMainToken(node)] = node.toOptional();
            },
            else => |tag| if (isAssignmentNode(tag)) {
                operators[tree.nodeMainToken(node)] = node.toOptional();
            },
        }
    }
    return operators;
}

/// The argument of `node`, if it is `@import("...")`: the string's bytes
/// between its quotes, as written. The cli reads imports the same way.
pub fn importArgument(tree: Ast, node: Node.Index) ?[]const u8 {
    switch (tree.nodeTag(node)) {
        .builtin_call_two, .builtin_call_two_comma => {},
        else => return null,
    }
    if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@import")) return null;
    var buffer: [2]Node.Index = undefined;
    const params = tree.builtinCallParams(&buffer, node).?;
    if (params.len != 1 or tree.nodeTag(params[0]) != .string_literal) return null;
    return importString(tree.tokenSlice(tree.nodeMainToken(params[0])));
}

/// The declaration that the name `name` at `token` of `tree` refers to:
/// the member called `name` of one of `containers` that holds `token`,
/// and that container. Zig rejects a name that two such containers
/// declare as ambiguous, and a local that shadows one.
fn memberAt(tree: Ast, containers: []const ContainerDecl, token: Ast.TokenIndex, name: []const u8) ?struct { decl: Node.Index, container: Node.Index } {
    for (containers) |c| {
        const container = c.node;
        if (token < tree.firstToken(container) or token > tree.lastToken(container)) continue;
        if (c.members.get(name)) |member| return .{ .decl = member, .container = container };
    }
    return null;
}

/// The member of `container` of `tree` that declares `name`, if one does.
fn memberIn(tree: Ast, container: Node.Index, name: []const u8) ?Node.Index {
    var buffer: [2]Node.Index = undefined;
    for (tree.fullContainerDecl(&buffer, container).?.ast.members) |member| {
        const token = nameToken(tree, member) orelse continue;
        // Reading a whole token takes longer than finding that it differs.
        if (!std.mem.startsWith(u8, tree.source[tree.tokenStart(token)..], name)) continue;
        if (std.mem.eql(u8, tree.tokenSlice(token), name)) return member;
    }
    return null;
}

/// Whether the byte `at` of the source of `tree` is in `container`.
fn encloses(tree: Ast, container: Node.Index, at: usize) bool {
    if (container == .root) return true;
    return tree.tokenStart(tree.firstToken(container)) <= at and at <= tree.tokenStart(tree.lastToken(container));
}

/// The name that the container member `member` of `tree` declares, if it
/// is a function or a `const` or `var`.
fn memberName(tree: Ast, member: Node.Index) ?[]const u8 {
    return tree.tokenSlice(nameToken(tree, member) orelse return null);
}

/// The token of that name.
fn nameToken(tree: Ast, member: Node.Index) ?Ast.TokenIndex {
    switch (tree.nodeTag(member)) {
        .fn_decl, .fn_proto, .fn_proto_multi, .fn_proto_one, .fn_proto_simple => {},
        .simple_var_decl, .aligned_var_decl, .local_var_decl, .global_var_decl => {},
        else => return null,
    }
    // The name follows `fn`, `const` or `var`.
    const token = tree.nodeMainToken(member) + 1;
    return if (tree.tokenTag(token) == .identifier) token else null;
}

/// What the last statement of the function `decl` of `tree` returns, if it
/// is a `return` with a value.
fn returnedLast(tree: Ast, decl: Node.Index) ?Node.Index {
    if (tree.nodeTag(decl) != .fn_decl) return null;
    var buffer: [2]Node.Index = undefined;
    const body = tree.blockStatements(&buffer, tree.nodeData(decl).node_and_node[1]) orelse return null;
    if (body.len == 0 or tree.nodeTag(body[body.len - 1]) != .@"return") return null;
    return tree.nodeData(body[body.len - 1]).opt_node.unwrap();
}

/// The container that `twin` is in `tree`, its file.
fn twinNode(tree: Ast, twin: Table.Twin) ?Node.Index {
    return returnedLast(tree, memberIn(tree, .root, twin.function orelse return .root) orelse return null);
}

/// Whether `node` of `tree` is `@This()`.
fn isThis(tree: Ast, node: Node.Index) bool {
    if (tree.nodeTag(node) != .builtin_call_two) return false;
    if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@This")) return false;
    var buffer: [2]Node.Index = undefined;
    return tree.builtinCallParams(&buffer, node).?.len == 0;
}

/// The bytes of the string literal `literal` between its quotes.
pub fn importString(literal: []const u8) []const u8 {
    return literal[1 .. literal.len - 1];
}

/// Whether the type `node` of `tree` names its type through comptime code
/// that zct does not evaluate: a call, a builtin call, an `if`, a
/// `switch` or a block, inside the type's own syntax or at its top.
fn comptimeType(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .call_one,
        .call_one_comma,
        .call,
        .call_comma,
        .builtin_call_two,
        .builtin_call_two_comma,
        .builtin_call,
        .builtin_call_comma,
        .if_simple,
        .@"if",
        .@"switch",
        .switch_comma,
        .block_two,
        .block_two_semicolon,
        .block,
        .block_semicolon,
        .@"comptime",
        => true,
        .optional_type => comptimeType(tree, tree.nodeData(node).node),
        .error_union => comptimeType(tree, tree.nodeData(node).node_and_node[0]) or comptimeType(tree, tree.nodeData(node).node_and_node[1]),
        .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range => comptimeType(tree, tree.fullPtrType(node).?.ast.child_type),
        .array_type, .array_type_sentinel => {
            const array = tree.fullArrayType(node).?;
            return comptimeType(tree, array.ast.elem_count) or comptimeType(tree, array.ast.elem_type);
        },
        else => false,
    };
}

/// Whether the summary note `a` comes before `b`: the file's own notes
/// first, then those of each other unit, each in the order of its file.
fn earlier(_: void, a: Message, b: Message) bool {
    const a_unit = if (a.unit) |u| @as(u64, u) + 1 else 0;
    const b_unit = if (b.unit) |u| @as(u64, u) + 1 else 0;
    if (a_unit != b_unit) return a_unit < b_unit;
    return a.offset < b.offset;
}

/// A call from checked code to an unchecked function: the unit the
/// function is in and its `fn_decl` there. Provisional name.
const Unchecked = struct {
    unit: u32,
    decl: Node.Index,
};

/// Why zct does not have the declaration of a function that checked code
/// calls. Provisional name.
const Gap = union(enum) {
    /// It is called through the `@import` of this name, which zct cannot
    /// resolve.
    import: []const u8,
    /// It is a function of `std` that the table does not have.
    std,
    /// zct cannot read the type it is a method of, or it is a value.
    unread,
    /// zct has it, but cannot state an `assert` of its precondition.
    precondition,
};

/// What checking one file adds to the summary of a run (diagnostics spec,
/// "Summary line" and "Trust gaps are named"). Provisional name.
pub const Summary = struct {
    /// The laws that zct proved.
    laws: u32 = 0,
    /// The functions checked, not counting proofs. A generic function
    /// counts once, however many of its instances are checked.
    checked: u32 = 0,
    trusted: u32 = 0,
    /// The calls from checked code to functions zct does not check, each
    /// counted once, however many paths or instances translate it.
    unchecked_calls: u32 = 0,
    /// The calls from unchecked code to checked functions with a
    /// precondition, each a warning at the call. Provisional name.
    calls_from_unchecked: u32 = 0,
    /// The operations on values of types zct cannot read that checked code
    /// makes and that Zig may trap, each counted once. Provisional name.
    unchecked_operations: u32 = 0,
    /// The unchecked functions that assign a field that the rule of a struct
    /// names. Provisional name.
    rule_writers: u32 = 0,
    /// One note per trusted function, per generic function that no
    /// checked code calls, per unchecked function that checked code calls
    /// and per one that assigns a field of a struct's rule, at its `fn`
    /// token, in the order of the file.
    notes: std.ArrayList(Message) = .empty,
};

/// What checking one function, or a whole file, finds. Each function has its
/// own, so that the order in which threads finish does not show. Provisional
/// name.
const Output = struct {
    messages: std.ArrayList(Message) = .empty,
    summary: Summary = .{},
    flows: std.ArrayList(ownership.Flow) = .empty,
    /// The instances of checked generic functions to check, in the order
    /// that checked code calls them.
    instances: std.ArrayList(Instance) = .empty,
    /// The calls from checked code to unchecked functions, by call node,
    /// with the callee.
    unchecked: std.AutoArrayHashMapUnmanaged(Node.Index, Unchecked) = .empty,
    /// The calls from checked code of functions whose declarations zct does
    /// not have, by call node, with the reason.
    unresolved: std.AutoArrayHashMapUnmanaged(Node.Index, Gap) = .empty,
    /// The operations on opaque values that zct assumes not to trap, by
    /// offset, each with the name of the value's type. Provisional name.
    unread: std.AutoArrayHashMapUnmanaged(usize, []const u8) = .empty,
    /// What `Again.check` looks for, and what each message that is about a
    /// claim is about.
    found: ?*Found = null,
    claims: std.AutoHashMapUnmanaged(usize, Claim) = .empty,
    /// What the compile logs of the functions zct checked say, by the offset
    /// of each: nothing for one that no run reaches. Provisional name.
    logs: std.AutoArrayHashMapUnmanaged(usize, Notes) = .empty,

    /// Notes, once each. Provisional name.
    const Notes = std.ArrayList(struct { offset: usize, text: []const u8 });

    /// Notes `text` at `offset` for the compile log at `log`.
    fn say(file: *Output, arena: Allocator, log: usize, offset: usize, text: []const u8) Allocator.Error!void {
        const notes = (try file.logs.getOrPutValue(arena, log, .empty)).value_ptr;
        for (notes.items) |n| if (n.offset == offset and std.mem.eql(u8, n.text, text)) return;
        try notes.append(arena, .{ .offset = offset, .text = text });
    }

    /// Adds what a function of the file found, after what those before it
    /// did. False, with nothing but instances added, if the function counted
    /// on an instance for which those before it left no room.
    fn add(file: *Output, arena: Allocator, function: Output) Allocator.Error!bool {
        for (function.instances.items) |inst| switch (placeOf(&.{file.instances.items}, inst.function, inst.bindings)) {
            .held => {},
            .free => try file.instances.append(arena, inst),
            .none => return false,
        };
        try file.messages.appendSlice(arena, function.messages.items);
        file.summary.checked += function.summary.checked;
        try file.flows.appendSlice(arena, function.flows.items);
        for (function.unchecked.keys(), function.unchecked.values()) |node, callee| try file.unchecked.put(arena, node, callee);
        for (function.unresolved.keys(), function.unresolved.values()) |node, gap| try file.unresolved.put(arena, node, gap);
        for (function.unread.keys(), function.unread.values()) |offset, name| try file.unread.put(arena, offset, name);
        for (function.logs.keys(), function.logs.values()) |log, notes| {
            _ = try file.logs.getOrPutValue(arena, log, .empty);
            for (notes.items) |n| try file.say(arena, log, n.offset, n.text);
        }
        return true;
    }
};

/// The units that `File.visiting` made for one function, by index, allocated
/// from `arena`. Provisional name.
const Visits = struct {
    arena: Allocator,
    files: std.AutoHashMapUnmanaged(u32, File) = .empty,
};

const no_functions: std.AutoHashMapUnmanaged(Node.Index, u32) = .empty;

/// The type that a parameter of a generic function stands for in one of
/// its instances: the type `T` of `comptime T: type`, or the type of a
/// parameter `x`, which `@TypeOf(x)` names. Provisional name.
pub const TypeBinding = struct {
    name: []const u8,
    ty: Type,
    kind: enum { type, value },
};

/// An instance of a checked generic function to check: the function's
/// index in `File.functions`, the types of its `comptime T: type` and
/// `anytype` parameters, and the offset of the call that caused it, or null
/// for one that no call did, whose types are unknown. Provisional name.
const Instance = struct { function: u32, bindings: []const TypeBinding, call: ?usize };

/// The most instances a generic function may have: one that calls itself
/// with an ever larger type, such as `?T`, has no end of them, and checking
/// each takes longer than the last.
const max_instances = 32;

/// Whether `queues` hold the instance of the generic function `function`
/// with the types `bindings`, or have a free place for it, or none because
/// the function has as many instances as it may. One for unknown types holds
/// for all others. Provisional name.
fn placeOf(queues: []const []const Instance, function: u32, bindings: []const TypeBinding) enum { held, free, none } {
    var count: usize = 0;
    for (queues) |queue| for (queue) |inst| {
        if (inst.function != function) continue;
        if (sameBindings(inst.bindings, bindings) or (inst.call == null and unknownTypes(bindings))) return .held;
        count += 1;
    };
    return if (count < max_instances) .free else .none;
}

/// What the last of `bindings` for the parameter `name` binds it to.
fn bindingIn(bindings: []const TypeBinding, name: []const u8, kind: @FieldType(TypeBinding, "kind")) ?Type {
    var i = bindings.len;
    while (i > 0) {
        i -= 1;
        if (bindings[i].kind == kind and std.mem.eql(u8, bindings[i].name, name)) return bindings[i].ty;
    }
    return null;
}

/// Whether the bindings `a` and `b` of one generic function's parameters
/// bind them to the same types. One may lack a type that the code around a
/// container does not say (`outerTypes`).
fn sameBindings(a: []const TypeBinding, b: []const TypeBinding) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!x.ty.same(y.ty)) return false;
    return true;
}

fn unknownTypes(bindings: []const TypeBinding) bool {
    for (bindings) |b| if (b.ty != .unknown) return false;
    return true;
}

/// The bindings `bindings` as the note of an instance spells them, such
/// as `T = u8, @TypeOf(x) = i32`.
fn bindingsText(arena: Allocator, bindings: []const TypeBinding) Allocator.Error![]const u8 {
    const parts = try arena.alloc([]const u8, bindings.len);
    for (bindings, parts) |b, *part| {
        const ty = try typeText(arena, b.ty);
        part.* = switch (b.kind) {
            .type => try std.fmt.allocPrint(arena, "{s} = {s}", .{ b.name, ty }),
            .value => try std.fmt.allocPrint(arena, "@TypeOf({s}) = {s}", .{ b.name, ty }),
        };
    }
    return std.mem.join(arena, ", ", parts);
}

/// How Zig spells `ty`. The name of a type is its source, which in a
/// generic function may name a parameter, as `[]const T` does.
pub fn typeText(arena: Allocator, ty: Type) Allocator.Error![]const u8 {
    return switch (ty) {
        .slice => |s| std.fmt.allocPrint(arena, "[]{s}{s}", .{ if (s.mutable) "" else "const ", try typeText(arena, s.elem.*) }),
        .array => |a| if (a.named) |constant|
            std.fmt.allocPrint(arena, "[{s}]{s}", .{ constant.name, try typeText(arena, a.elem.*) })
        else
            std.fmt.allocPrint(arena, "[{d}]{s}", .{ a.len, try typeText(arena, a.elem.*) }),
        .optional => |o| std.fmt.allocPrint(arena, "?{s}", .{try typeText(arena, o.child.*)}),
        .error_union => |e| std.fmt.allocPrint(arena, "{s}!{s}", .{ e.name[0 .. std.mem.indexOfScalar(u8, e.name, '!') orelse 0], try typeText(arena, e.payload.*) }),
        .pointer => |p| std.fmt.allocPrint(arena, "*{s}{s}", .{ if (p.mutable) "" else "const ", try typeText(arena, p.child.*) }),
        else => ty.name(),
    };
}

/// A copy of `ty` allocated from `arena`, which outlives the arena of the
/// function whose translation found it.
fn copyType(arena: Allocator, ty: Type) Allocator.Error!Type {
    return switch (ty) {
        .int, .comptime_int, .bool, .float, .void, .error_set, .unknown => ty,
        .slice => |s| .{ .slice = .{ .name = s.name, .elem = try copyPointer(arena, s.elem.*), .mutable = s.mutable } },
        .array => |a| .{ .array = .{ .name = a.name, .len = a.len, .named = a.named, .elem = try copyPointer(arena, a.elem.*) } },
        .enumeration => |e| .{ .enumeration = try copyContainer(arena, e) },
        .optional => |o| .{ .optional = .{ .name = o.name, .child = try copyPointer(arena, o.child.*) } },
        .error_union => |e| .{ .error_union = .{ .name = e.name, .payload = try copyPointer(arena, e.payload.*) } },
        .structure => |s| .{ .structure = try copyContainer(arena, s) },
        .tagged_union => |u| .{ .tagged_union = try copyContainer(arena, u) },
        .pointer => |p| .{ .pointer = .{ .name = p.name, .child = try copyPointer(arena, p.child.*), .mutable = p.mutable } },
    };
}

fn copyPointer(arena: Allocator, ty: Type) Allocator.Error!*const Type {
    const p = try arena.create(Type);
    p.* = try copyType(arena, ty);
    return p;
}

fn copyBindings(arena: Allocator, bindings: []const TypeBinding) Allocator.Error![]const TypeBinding {
    const copy = try arena.alloc(TypeBinding, bindings.len);
    for (bindings, copy) |b, *slot| slot.* = .{ .name = b.name, .ty = try copyType(arena, b.ty), .kind = b.kind };
    return copy;
}

fn copyContainer(arena: Allocator, c: Type.Container) Allocator.Error!Type.Container {
    return .{ .name = c.name, .unit = c.unit, .node = c.node, .args = try copyBindings(arena, c.args) };
}

/// Whether `node` is a call such as `.init(x)`.
fn declLiteral(tree: Ast, node: Node.Index) bool {
    var buffer: [1]Node.Index = undefined;
    const full = tree.fullCall(&buffer, node) orelse return false;
    return tree.nodeTag(full.ast.fn_expr) == .enum_literal;
}

/// Whether `param` is `comptime T: type`.
pub fn typeParameter(tree: Ast, param: Ast.full.FnProto.Param) bool {
    const token = param.comptime_noalias orelse return false;
    if (tree.tokenTag(token) != .keyword_comptime) return false;
    return isType(tree, param.type_expr orelse return false);
}

/// Whether the type expression `node` is `type`.
fn isType(tree: Ast, node: Node.Index) bool {
    return tree.nodeTag(node) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "type");
}

/// The standard library functions and types whose contracts zct knows, as
/// src/std_table.zig declares them: its tree and its blocks. Provisional
/// name.
pub const Table = struct {
    tree: Ast,
    blocks: []const Block,

    /// The `unit` of what the table declares, and of the types under `std`
    /// that it does not.
    pub const std_unit = std.math.maxInt(u32);

    /// A struct of the table and where the standard library declares it: a
    /// file, or what a function of the file returns last, which the table's
    /// function at `path` returns too. The table's contracts and the
    /// library's other declarations are of one type. Provisional name.
    const Twin = struct { path: []const u8, file: []const u8, function: ?[]const u8 = null };
    const twins = [_]Twin{
        .{ .path = "std.mem.Allocator", .file = "mem/Allocator.zig" },
        .{ .path = "std.heap.ArenaAllocator", .file = "heap/ArenaAllocator.zig" },
        .{ .path = "std.ArrayList", .file = "array_list.zig", .function = "Aligned" },
    };

    fn parse(arena: Allocator) Allocator.Error!Table {
        const tree = try Ast.parse(arena, @embedFile("std_table.zig"), .{});
        std.debug.assert(tree.errors.len == 0);
        var messages: std.ArrayList(Message) = .empty;
        const blocks = try annotations.scan(arena, tree, &messages);
        std.debug.assert(messages.items.len == 0);
        return .{ .tree = tree, .blocks = blocks };
    }

    /// The declaration at `path` under `std`, such as `mem.indexOfScalar`
    /// or `mem.Allocator`, if the table has one: a function or a constant.
    fn declaration(table: Table, path: []const []const u8) ?Node.Index {
        const tree = table.tree;
        if (path.len == 0) return null;
        var members = tree.rootDecls();
        for (path[0 .. path.len - 1]) |name| {
            const container = tree.fullVarDecl(table.member(members, name) orelse return null) orelse return null;
            var buffer: [2]Node.Index = undefined;
            members = (tree.fullContainerDecl(&buffer, container.ast.init_node.unwrap() orelse return null) orelse return null).ast.members;
        }
        return table.member(members, path[path.len - 1]);
    }

    /// The constant or the function called `name` among `members`.
    fn member(table: Table, members: []const Node.Index, name: []const u8) ?Node.Index {
        const tree = table.tree;
        for (members) |m| {
            const token = if (tree.fullVarDecl(m)) |d| d.ast.mut_token + 1 else token: {
                var buffer: [1]Node.Index = undefined;
                break :token (tree.fullFnProto(&buffer, m) orelse continue).name_token orelse continue;
            };
            if (std.mem.eql(u8, tree.tokenSlice(token), name)) return m;
        }
        return null;
    }

    /// Whether the table's function `decl` computes its result from its
    /// arguments and the memory they lead to alone.
    fn pure(table: Table, decl: Node.Index) bool {
        for (totality.pure_std) |path| if (table.function(&path) == decl) return true;
        return false;
    }

    /// The declaration of the function at `path` under `std`, such as
    /// `mem.indexOfScalar`, if the table has one that returns a value and
    /// not a type.
    fn function(table: Table, path: []const []const u8) ?Node.Index {
        const d = table.declaration(path) orelse return null;
        var buffer: [1]Node.Index = undefined;
        const proto = table.tree.fullFnProto(&buffer, d) orelse return null;
        if (isType(table.tree, proto.ast.return_type.unwrap() orelse return null)) return null;
        return d;
    }

    /// Whether zct evaluates the function `decl` itself, as Zig does at
    /// compile time: one that returns `comptime_int`, such as `maxInt`.
    fn evaluated(table: Table, decl: Node.Index) bool {
        var buffer: [1]Node.Index = undefined;
        const ret = table.tree.fullFnProto(&buffer, decl).?.ast.return_type.unwrap().?;
        return std.mem.eql(u8, nodeText(table.tree, ret), "comptime_int");
    }

    /// The value of a call of `decl`, a function that zct evaluates, for
    /// the integer type `int`: its largest or its smallest value.
    fn bound(table: Table, decl: Node.Index, int: Int) Number {
        var buffer: [1]Node.Index = undefined;
        const name = table.tree.tokenSlice(table.tree.fullFnProto(&buffer, decl).?.name_token.?);
        return if (std.mem.eql(u8, name, "maxInt")) int.max else int.min;
    }

    /// The postcondition of the function `decl`, allocated from `arena`.
    fn contract(table: Table, arena: Allocator, decl: Node.Index) Allocator.Error!Contract {
        var post: std.ArrayList(Ensures) = .empty;
        var borrows: std.ArrayList(Ensures) = .empty;
        for (table.blocks) |block| {
            if (block.token != table.tree.firstToken(decl) or block.word != .ensures) continue;
            const text = block.text.?;
            const list = if (callsBorrows(text.tree, text.node)) &borrows else &post;
            try list.append(arena, .{ .capture = block.capture, .expr = .{ .tree = text.tree, .base = text.base, .node = text.node, .unit = std_unit } });
        }
        return .{ .post = post.items, .borrows = borrows.items };
    }
};

/// Whether `node` is a call of a function called `borrows`.
fn callsBorrows(tree: Ast, node: Node.Index) bool {
    var buffer: [1]Node.Index = undefined;
    const full = tree.fullCall(&buffer, node) orelse return false;
    return tree.nodeTag(full.ast.fn_expr) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(full.ast.fn_expr)), "borrows");
}

const File = struct {
    gpa: Allocator,
    arena: Allocator,
    /// The run's files, and the index of this one among them.
    units: *Units,
    index: u32,
    tree: Ast,
    blocks: []const Block,
    output: *Output,
    /// The instances that the file's queue held before the functions that
    /// are checked now, which may be on several threads. Provisional name.
    queued: []const Instance = &.{},
    /// Whether the file starts with `//@ check`.
    file_wide: bool,
    /// The file's functions, in the order they are checked, and the index
    /// of each by its node.
    functions: []const totality.Function,
    by_node: *const std.AutoHashMapUnmanaged(Node.Index, u32),
    operators: []const Node.OptionalIndex,
    visits: *Visits,
    table: *const Table,
    trial: ?Trial = null,

    /// Reports the recursive call at `at`, for which `callee`, the function
    /// it calls or is in, has no `decreases` that zct checks: zct cannot
    /// prove that the recursion ends (contracts spec, "Termination
    /// measures"; proofs spec, "Induction through recursive ghost calls").
    fn unmeasured(f: File, at: usize, callee: totality.Function) Allocator.Error!void {
        if (callee.status == .checked) return f.fail(at, "cannot prove the recursion ends: '{s}' has no 'decreases'", .{callee.name});
        return f.fail(at, "cannot prove the recursion ends: zct does not check '{s}'", .{callee.name});
    }

    /// Checks the instance `queued[i]` of a generic function, and adds
    /// after each error it finds a note that names the instance and the
    /// call that caused it, or says that none did (zig-subset spec, "Generic
    /// functions").
    fn instance(f: File, warm: *Warm, i: usize) Allocator.Error!void {
        const inst = f.queued[i];
        const first = for (f.queued[0..i]) |other| {
            if (other.function == inst.function and other.call != null) break false;
        } else true;
        try f.translate(warm, inst.function, inst.bindings, first);
        const name = f.functions[inst.function].name;
        const called: Message = if (inst.call) |call|
            .{ .kind = .note, .offset = call, .text = try std.fmt.allocPrint(f.arena, "when '{s}' is called here with {s}", .{ name, try bindingsText(f.arena, inst.bindings) }) }
        else called: {
            var buffer: [1]Node.Index = undefined;
            const proto = f.tree.fullFnProto(&buffer, f.functions[inst.function].node).?;
            break :called .{ .kind = .note, .offset = f.tree.tokenStart(proto.ast.fn_token), .text = try f.anyTypeText(name, inst.bindings) };
        };
        for (f.output.flows.items) |*made| made.instance = called;
        const found = f.output.messages.items;
        if (found.len == 0) return;
        f.output.messages = .empty;
        for (found, 0..) |m, j| {
            if (m.kind == .@"error" and j > 0) try f.output.messages.append(f.arena, called);
            try f.output.messages.append(f.arena, m);
        }
        try f.output.messages.append(f.arena, called);
    }

    /// Queues the instance of the checked generic function
    /// `functions[index]` whose generic parameters have the types
    /// `bindings`, which the call at `call` causes, unless it is queued
    /// already. False if the function has as many instances as it may.
    fn instantiated(f: File, index: u32, bindings: []const TypeBinding, call: usize) Allocator.Error!bool {
        switch (placeOf(&.{ f.queued, f.output.instances.items }, index, bindings)) {
            .held => {},
            .free => try f.output.instances.append(f.arena, .{ .function = index, .bindings = try copyBindings(f.arena, bindings), .call = call }),
            .none => return false,
        }
        return true;
    }

    /// What the note says about the function `name` that zct checks for
    /// unknown types.
    fn anyTypeText(f: File, name: []const u8, bindings: []const TypeBinding) Allocator.Error![]const u8 {
        if (bindings.len == 0) return std.fmt.allocPrint(f.arena, "no checked code in this file calls '{s}'", .{name});
        const parts = try f.arena.alloc([]const u8, bindings.len);
        for (bindings, parts) |b, *part| part.* = switch (b.kind) {
            .type => b.name,
            .value => try std.fmt.allocPrint(f.arena, "@TypeOf({s})", .{b.name}),
        };
        return std.fmt.allocPrint(f.arena, "'{s}' is checked for any {s}: no checked code in this file calls it with a known type", .{ name, try std.mem.join(f.arena, ", ", parts) });
    }

    /// Queues each checked generic function that has no instance, once, with
    /// an unknown type for each of its generic parameters and those of the
    /// functions around it. Provisional name.
    fn queueForAnyType(f: File) Allocator.Error!void {
        const count = f.output.instances.items.len;
        outer: for (f.functions, 0..) |function_, index| {
            // The functions of the container that `List(T)` returns are
            // checked, not `List`.
            if (function_.status != .checked or !f.generic(function_.node) or function_.returns_container) continue;
            for (f.output.instances.items[0..count]) |inst| if (inst.function == index) continue :outer;
            const start = f.tree.tokenStart(f.tree.firstToken(function_.node));
            var innermost: ?ContainerDecl = null;
            for (f.unitAt(f.index).containers) |container| {
                if (container.outer == null or !encloses(f.tree, container.node, start)) continue;
                if (innermost == null or f.tree.firstToken(container.node) > f.tree.firstToken(innermost.?.node)) innermost = container;
            }
            var bindings: std.ArrayList(TypeBinding) = .empty;
            if (innermost) |container| for (container.outer.?) |name| try bindings.append(f.arena, f.unknownBinding(name, .type));
            var buffer: [1]Node.Index = undefined;
            const proto = f.tree.fullFnProto(&buffer, function_.node).?;
            var it = proto.iterate(&f.tree);
            while (it.next()) |param| {
                const name = if (param.name_token) |token| f.tree.tokenSlice(token) else "_";
                if (typeParameter(f.tree, param)) {
                    try bindings.append(f.arena, f.unknownBinding(name, .type));
                } else if (param.anytype_ellipsis3) |token| if (f.tree.tokenTag(token) == .keyword_anytype) {
                    try bindings.append(f.arena, f.unknownBinding(name, .value));
                };
            }
            try f.output.instances.append(f.arena, .{ .function = @intCast(index), .bindings = bindings.items, .call = null });
        }
    }

    fn unknownBinding(f: File, name: []const u8, kind: @FieldType(TypeBinding, "kind")) TypeBinding {
        return .{ .name = name, .ty = .{ .unknown = .{ .name = name, .unit = f.index } }, .kind = kind };
    }

    /// Lists in the summary each checked function that another function's
    /// body declares, which zct therefore does not check.
    fn declaredInBodies(f: File) Allocator.Error!void {
        for (0..f.tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            if (f.tree.nodeTag(node) != .fn_decl or f.by_node.contains(node) or f.status(node) != .checked) continue;
            var buffer: [1]Node.Index = undefined;
            const proto = f.tree.fullFnProto(&buffer, node).?;
            const name = if (proto.name_token) |token| f.tree.tokenSlice(token) else "?";
            const text = try std.fmt.allocPrint(f.arena, "'{s}' is unchecked: zct does not check a function declared in the body of another", .{name});
            try f.output.summary.notes.append(f.arena, .{ .kind = .note, .offset = f.tree.tokenStart(proto.ast.fn_token), .text = text });
        }
    }

    /// Counts in the summary the calls from checked code to unchecked
    /// functions, and lists each such callee once (zig-subset spec, "Calls
    /// to unchecked functions").
    fn uncheckedCallees(f: File) Allocator.Error!void {
        f.output.summary.unchecked_calls += @intCast(f.output.unchecked.count());
        var noted: std.AutoHashMapUnmanaged(Unchecked, void) = .empty;
        for (f.output.unchecked.values()) |callee_| {
            if ((try noted.getOrPut(f.arena, callee_)).found_existing) continue;
            const tree = f.unitAt(callee_.unit).tree;
            var buffer: [1]Node.Index = undefined;
            const proto = tree.fullFnProto(&buffer, callee_.decl).?;
            const name = if (proto.name_token) |token| tree.tokenSlice(token) else "?";
            const text = try std.fmt.allocPrint(f.arena, "'{s}' is unchecked: zct assumes only its signature where checked code calls it", .{name});
            try f.output.summary.notes.append(f.arena, .{ .kind = .note, .offset = tree.tokenStart(proto.ast.fn_token), .text = text, .unit = f.unitOf(callee_.unit) });
        }
        // A call of a function whose declaration zct does not have is named
        // once for each callee, at its first call.
        f.output.summary.unchecked_calls += @intCast(f.output.unresolved.count());
        var first: std.StringArrayHashMapUnmanaged(struct { offset: usize, gap: Gap }) = .empty;
        for (f.output.unresolved.keys(), f.output.unresolved.values()) |node, gap| {
            var buffer: [1]Node.Index = undefined;
            const callee_ = nodeText(f.tree, f.tree.fullCall(&buffer, node).?.ast.fn_expr);
            const offset = f.tree.tokenStart(f.tree.firstToken(node));
            const entry = try first.getOrPut(f.arena, callee_);
            if (!entry.found_existing or offset < entry.value_ptr.offset) entry.value_ptr.* = .{ .offset = offset, .gap = gap };
        }
        for (first.keys(), first.values()) |callee_, at| {
            const why = switch (at.gap) {
                .precondition => {
                    const text = try std.fmt.allocPrint(f.arena, "'{s}' has a precondition that zct cannot state, so it does not check it where checked code calls it", .{callee_});
                    try f.output.summary.notes.append(f.arena, .{ .kind = .note, .offset = at.offset, .text = text });
                    continue;
                },
                .import => |import| try std.fmt.allocPrint(f.arena, "zct cannot resolve @import(\"{s}\")", .{import}),
                .std => "zct has no contract for it",
                .unread => "zct cannot find its declaration",
            };
            const text = try std.fmt.allocPrint(f.arena, "'{s}' is unchecked: {s}, so it assumes only its result's type where checked code calls it", .{ callee_, why });
            try f.output.summary.notes.append(f.arena, .{ .kind = .note, .offset = at.offset, .text = text });
        }
    }

    /// Counts in the summary the operations on opaque values that zct
    /// assumes not to trap, and names each such type once, at the first.
    fn uncheckedOperations(f: File) Allocator.Error!void {
        f.output.summary.unchecked_operations += @intCast(f.output.unread.count());
        var first: std.StringArrayHashMapUnmanaged(usize) = .empty;
        for (f.output.unread.keys(), f.output.unread.values()) |at, name| {
            const entry = try first.getOrPut(f.arena, name);
            if (!entry.found_existing or at < entry.value_ptr.*) entry.value_ptr.* = at;
        }
        for (first.keys(), first.values()) |name, at| {
            const text = try std.fmt.allocPrint(f.arena, "'{s}' is a type zct cannot read, so it assumes that operations on its values do not trap", .{name});
            try f.output.summary.notes.append(f.arena, .{ .kind = .note, .offset = at, .text = text });
        }
    }

    /// Warns at each call from unchecked code to a checked function with a
    /// precondition, which nothing then checks, and counts these calls in
    /// the summary (zig-subset spec, "Calls from unchecked code").
    /// Unchecked code is the body of a function that zct does not check: an
    /// unchecked or trusted one, and one declared in a function's body. A call in a `test`
    /// block, or in a function declared in one, is exempt. Only calls whose
    /// callee zct can name without type inference are seen
    /// (`calleeOf`).
    fn callsFromUnchecked(f: File) Allocator.Error!void {
        const tree = f.tree;
        var scratch = std.heap.ArenaAllocator.init(f.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        // The innermost function or test block that each token of a body
        // belongs to, by index in `scopes`, and the containers.
        const Scope = struct { node: Node.Index, in_test: bool };
        var scopes: std.ArrayList(Scope) = .empty;
        for (0..tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            if (tree.nodeTag(node) == .fn_decl or tree.nodeTag(node) == .test_decl) {
                try scopes.append(a, .{ .node = node, .in_test = false });
            }
        }
        std.mem.sort(Scope, scopes.items, tree, struct {
            fn less(t: Ast, x: Scope, y: Scope) bool {
                return t.firstToken(x.node) < t.firstToken(y.node);
            }
        }.less);
        const none = std.math.maxInt(u32);
        const owner = try a.alloc(u32, tree.tokens.len);
        @memset(owner, none);
        for (scopes.items, 0..) |*scope, s| {
            const body = switch (tree.nodeTag(scope.node)) {
                .fn_decl => tree.nodeData(scope.node).node_and_node[1],
                else => tree.nodeData(scope.node).opt_token_and_node[1],
            };
            const outer = owner[tree.firstToken(body)];
            scope.in_test = tree.nodeTag(scope.node) == .test_decl or (outer != none and scopes.items[outer].in_test);
            @memset(owner[tree.firstToken(body) .. tree.lastToken(body) + 1], @intCast(s));
        }
        for (0..tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            switch (tree.nodeTag(node)) {
                .call_one, .call_one_comma, .call, .call_comma => {},
                else => continue,
            }
            const first = tree.firstToken(node);
            const s = owner[first];
            if (s == none or scopes.items[s].in_test) continue;
            const caller = scopes.items[s].node;
            if (f.checks(caller)) continue;
            const callee_ = f.calleeOf(f.unitAt(f.index).containers, node) orelse continue;
            if (callee_.unit == f.index) {
                if (!f.checks(callee_.decl)) continue;
            } else if ((try f.visiting(callee_.unit)).status(callee_.decl) != .checked) continue;
            if ((try (try f.visiting(callee_.unit)).contract(a, callee_.decl)).pre.len == 0) continue;
            f.output.summary.calls_from_unchecked += 1;
            var buffer: [1]Node.Index = undefined;
            const name = nodeText(tree, tree.fullCall(&buffer, node).?.ast.fn_expr);
            const text = try std.fmt.allocPrint(f.arena, "call of '{s}' from unchecked code: zct does not check its precondition here", .{name});
            try f.output.messages.append(f.arena, .{ .kind = .warning, .offset = tree.tokenStart(first), .text = text });
        }
    }

    /// Whether zct checks the body of the function `node` of the file.
    fn checks(f: File, node: Node.Index) bool {
        const index = f.by_node.get(node) orelse return false;
        return f.functions[index].status == .checked;
    }

    /// The declaration that the call `node` names as its callee and its
    /// unit, if zct can name it without type inference: `f(...)` of a function of the
    /// file, `alias.f(...)` through an `@import` of a unit zct has, and
    /// `Type.f(...)` of a container the file declares, which `Type` names
    /// or, as `const Self = @This();`, holds. `containers` are the file's.
    pub fn calleeOf(f: File, containers: []const ContainerDecl, node: Node.Index) ?struct { unit: u32, decl: Node.Index } {
        const tree = f.tree;
        var buffer: [1]Node.Index = undefined;
        const fn_expr = tree.fullCall(&buffer, node).?.ast.fn_expr;
        switch (tree.nodeTag(fn_expr)) {
            .identifier => {
                const token = tree.nodeMainToken(fn_expr);
                // A declaration other than a function is no checked one.
                const member = memberAt(tree, containers, token, tree.tokenSlice(token)) orelse return null;
                return .{ .unit = f.index, .decl = member.decl };
            },
            .field_access => {
                const lhs, const name_token = tree.nodeData(fn_expr).node_and_token;
                if (tree.nodeTag(lhs) != .identifier) return null;
                const prefix = tree.tokenSlice(tree.nodeMainToken(lhs));
                const name = tree.tokenSlice(name_token);
                const member = memberAt(tree, containers, tree.nodeMainToken(lhs), prefix) orelse return null;
                if (member.container == .root) {
                    if (f.importOf(prefix)) |import| {
                        const u = import.unit orelse return null;
                        return .{ .unit = u, .decl = f.unitFunction(u, name) orelse return null };
                    }
                }
                const decl = tree.fullVarDecl(member.decl) orelse return null;
                const init = decl.ast.init_node.unwrap() orelse return null;
                const container = if (isThis(tree, init)) member.container else init;
                var members: [2]Node.Index = undefined;
                const full = tree.fullContainerDecl(&members, container) orelse return null;
                for (full.ast.members) |m| {
                    if (std.mem.eql(u8, memberName(tree, m) orelse continue, name)) return .{ .unit = f.index, .decl = m };
                }
                return null;
            },
            else => return null,
        }
    }

    /// The `unit` of a message about the unit `u`: null for this file.
    fn unitOf(f: File, u: u32) ?u32 {
        return if (u == f.index) null else u;
    }

    /// The unit `u` as its own check sees it, for reading the contracts of
    /// its functions and for translating their bodies as part of another
    /// function. What that reports, counts or queues is dropped: the unit's
    /// own check does so too. Provisional name.
    fn visiting(f: File, u: u32) Allocator.Error!File {
        const visits = f.visits;
        if (visits.files.get(u)) |known| return known;
        // The std table is no file of the run. It declares contracts alone.
        const unit: Unit = if (u == Table.std_unit) .{ .tree = f.table.tree, .blocks = f.table.blocks, .containers = &.{} } else f.unitAt(u);
        var v = f;
        v.index = u;
        v.tree = unit.tree;
        v.blocks = unit.blocks;
        v.file_wide = annotations.fileWide(unit.blocks);
        v.output = try visits.arena.create(Output);
        v.output.* = .{};
        v.queued = &.{};
        v.operators = unit.operators;
        // zct translates no body of the standard library.
        const classified = try f.units.classify();
        v.functions = if (u < classified.len) classified[u].functions else &.{};
        v.by_node = if (u < classified.len) &classified[u].by_node else &no_functions;
        try visits.files.put(visits.arena, u, v);
        return v;
    }

    /// What the name `name` imports, if the file declares `const name =
    /// @import("...");` at its top, for an import other than `std`.
    fn importOf(f: File, name: []const u8) ?Import {
        const tree = f.tree;
        for (tree.rootDecls()) |member| {
            const decl = tree.fullVarDecl(member) orelse continue;
            if (!std.mem.eql(u8, tree.tokenSlice(decl.ast.mut_token + 1), name)) continue;
            if (tree.tokenTag(decl.ast.mut_token) != .keyword_const) return null;
            const init = decl.ast.init_node.unwrap() orelse return null;
            const argument = importArgument(tree, init) orelse return null;
            if (std.mem.eql(u8, argument, "std")) return null;
            for (f.unitAt(f.index).imports) |import| {
                if (std.mem.eql(u8, import.name, argument)) return import;
            }
            return .{ .name = argument, .unit = null };
        }
        return null;
    }

    pub fn unitAt(f: File, u: u32) Unit {
        return f.units.at(u);
    }

    /// The path from `lib/std` of the unit `u`, if the standard library
    /// has it.
    pub fn libraryFile(f: File, u: u32) ?[]const u8 {
        return if (u == Table.std_unit) null else f.unitAt(u).library;
    }

    /// What `@import("name")` gives in the unit `u`: `std`, a unit, or null
    /// if zct cannot resolve it. A file of the standard library imports
    /// `std` by its path too.
    fn imported(f: File, u: u32, name: []const u8) Allocator.Error!?union(enum) { std, unit: u32 } {
        if (std.mem.eql(u8, name, "std")) return .std;
        if (f.unitAt(u).library) |path| {
            if (!std.mem.endsWith(u8, name, ".zig")) return null;
            const target = try std.fs.path.resolvePosix(f.arena, &.{ std.fs.path.dirnamePosix(path) orelse ".", name });
            if (std.mem.eql(u8, target, "std.zig")) return .std;
            return .{ .unit = try f.units.open(target) orelse return null };
        }
        for (f.unitAt(u).imports) |import| {
            if (std.mem.eql(u8, import.name, name)) return .{ .unit = import.unit orelse return null };
        }
        return null;
    }

    /// The function called `name` at the top of the unit `u`.
    fn unitFunction(f: File, u: u32, name: []const u8) ?Node.Index {
        const tree = f.unitAt(u).tree;
        for (tree.rootDecls()) |member| {
            if (tree.nodeTag(member) != .fn_decl) continue;
            var buffer: [1]Node.Index = undefined;
            const proto = tree.fullFnProto(&buffer, member).?;
            const token = proto.name_token orelse continue;
            if (std.mem.eql(u8, tree.tokenSlice(token), name)) return member;
        }
        return null;
    }

    /// Whether the function `node` has a `comptime T: type` or `anytype`
    /// parameter, or is one of a container that a function returns.
    fn generic(f: File, node: Node.Index) bool {
        if (f.by_node.get(node)) |index| if (f.functions[index].in_returned) return true;
        var buffer: [1]Node.Index = undefined;
        const proto = f.tree.fullFnProto(&buffer, node) orelse return false;
        var it = proto.iterate(&f.tree);
        while (it.next()) |param| {
            if (typeParameter(f.tree, param)) return true;
            if (param.anytype_ellipsis3) |token| if (f.tree.tokenTag(token) == .keyword_anytype) return true;
        }
        return false;
    }

    /// Translates the function `functions[index]` and checks it, with the
    /// types `bindings` of its generic parameters, and counts it in the
    /// summary if `count`.
    fn translate(f: File, warm: *Warm, index: u32, bindings: []const TypeBinding, count: bool) Allocator.Error!void {
        const node = f.functions[index].node;
        const first = f.tree.firstToken(node);
        const last = f.tree.lastToken(node);
        const start = f.tree.tokenStart(first);
        const end = f.tree.tokenStart(last) + f.tree.tokenSlice(last).len;
        const kind = f.functions[index].kind;
        if (kind.proof()) {
            if (!try f.proofShape(node, kind)) return;
        } else if (count) f.output.summary.checked += 1;
        const messages = f.output.messages.items.len;
        var buffer: [1]Node.Index = undefined;
        var c = warm.lend();
        defer warm.take(&c);
        var t: Translation = .{ .file = f, .c = &c, .index = index, .root = f.index, .kind = f.functions[index].kind, .node = node, .container = f.functions[index].container, .start = start, .end = end };
        try t.bindings.appendSlice(c.arena, bindings);
        var supported = true;
        t.run() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Split => unreachable,
            error.Unsupported => supported = false,
        };
        if (kind == .code and f.output.found == null) {
            var made = try flow.build(f.arena, &t);
            made.partial = !supported or t.partial;
            try f.output.flows.append(f.arena, made);
        }
        if (kind != .spec or f.output.messages.items.len > messages) return;
        const token = f.tree.fullFnProto(&buffer, node).?.ast.fn_token;
        const name = f.functions[index].name;
        if (!f.functions[index].ends) {
            try f.fail(f.tree.tokenStart(token), "cannot prove the spec function '{s}' ends: each loop and recursion in it, and in what it calls, needs a 'decreases'", .{name});
        } else if (!f.functions[index].pure) {
            try f.fail(f.tree.tokenStart(token), "the spec function '{s}' may have side effects, or give two calls two results", .{name});
        }
    }

    /// Reports each condition of a struct's rule that zct cannot state, and
    /// notes each unchecked function that assigns a field one names. Reports,
    /// if the file is checked, each constant or variable of it or of one of
    /// its types that is declared with a value that breaks its rule.
    /// Provisional name.
    fn checkRules(f: File, warm: *Warm) Allocator.Error!void {
        const tree = f.tree;
        const unit_ = f.unitAt(f.index);
        for (unit_.rules) |rule| {
            var c = warm.lend();
            defer warm.take(&c);
            var t: Translation = .{ .file = f, .c = &c, .index = 0, .root = f.index, .node = rule.node, .container = &.{}, .start = 0, .end = tree.source.len, .bare = true };
            t.stateRule(rule) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Split => unreachable,
                error.Unsupported => {},
            };
        }
        var ruled = false;
        for (f.units.list.items) |u| ruled = ruled or u.rules.len > 0;
        if (!ruled) return;
        for (f.functions, 0..) |function, index| if (function.status == .unchecked and !f.generic(function.node)) {
            var c = warm.lend();
            defer warm.take(&c);
            var t: Translation = .{ .file = f, .c = &c, .index = @intCast(index), .root = f.index, .node = function.node, .container = function.container, .start = 0, .end = tree.source.len, .quiet = true, .bare = true };
            const field = t.assignsRuled() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Split, error.Unsupported => continue,
            } orelse continue;
            f.output.summary.rule_writers += 1;
            const text = try std.fmt.allocPrint(f.arena, "'{s}' is unchecked and assigns '{s}': zct assumes that it keeps the rule of '{s}'", .{ function.name, nodeText(tree, field.node), field.of });
            var buffer: [1]Node.Index = undefined;
            try f.output.summary.notes.append(f.arena, .{ .kind = .note, .offset = tree.tokenStart(tree.fullFnProto(&buffer, function.node).?.ast.fn_token), .text = text });
        };
        if (!f.file_wide) return;
        for (unit_.containers) |container| {
            if (container.outer != null) continue;
            var buffer: [2]Node.Index = undefined;
            const members = if (container.node == .root) tree.rootDecls() else tree.fullContainerDecl(&buffer, container.node).?.ast.members;
            for (members) |member| {
                const decl = tree.fullVarDecl(member) orelse continue;
                if (decl.ast.init_node == .none) continue;
                var c = warm.lend();
                defer warm.take(&c);
                const first = tree.tokenStart(tree.firstToken(member));
                var t: Translation = .{ .file = f, .c = &c, .index = 0, .root = f.index, .node = member, .container = members, .start = first, .end = tree.source.len, .quiet = true };
                t.declaredRules(decl) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // Zig evaluates it, and what zct cannot follow it assumes
                    // to keep the rule.
                    error.Split, error.Unsupported => {},
                };
            }
        }
    }

    /// Whether the law or lemma `node` returns `void` and holds only what one
    /// may: `const` declarations, `assert` calls and ghost code. Reports the
    /// first other statement. Provisional name.
    fn proofShape(f: File, node: Node.Index, kind: totality.Kind) Allocator.Error!bool {
        const tree = f.tree;
        var proto_buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&proto_buffer, node).?;
        const ret = proto.ast.return_type.unwrap().?;
        if (!std.mem.eql(u8, nodeText(tree, ret), "void")) {
            try f.fail(tree.tokenStart(tree.firstToken(ret)), "a {t} returns 'void'", .{kind});
            return false;
        }
        var buffer: [2]Node.Index = undefined;
        for (tree.blockStatements(&buffer, tree.nodeData(node).node_and_node[1]).?) |statement| {
            const first = tree.firstToken(statement);
            if (tree.fullVarDecl(statement) != null) {
                if (tree.tokenTag(first) == .keyword_const) continue;
            } else if (try f.assertCondition(tree, statement) != null) continue;
            try f.fail(tree.tokenStart(first), "a {t} holds only 'const' declarations, 'assert' calls and ghost code", .{kind});
            return false;
        }
        return true;
    }

    /// Counts in the summary each law that zct proved: one without an error
    /// in it, which checked code calls if it is generic.
    fn lawsProven(f: File) Allocator.Error!void {
        const tree = f.tree;
        for (f.functions) |function_| {
            if (function_.kind != .law or !f.checks(function_.node)) continue;
            const first = tree.firstToken(function_.node);
            var start: usize = tree.tokenStart(first);
            for (f.blocks) |block| if (block.token == first) {
                start = @min(start, block.start);
            };
            const end = tree.tokenStart(tree.lastToken(function_.node));
            for (f.output.messages.items) |m| {
                if (m.kind == .@"error" and m.unit == null and start <= m.offset and m.offset <= end) break;
            } else f.output.summary.laws += 1;
        }
    }

    /// Lists the trusted functions of the file that have no body, such as
    /// an `extern` one, and reports each other annotation of one, which
    /// zct has no body to check against.
    fn bodiless(f: File) Allocator.Error!void {
        const tree = f.tree;
        for (0..tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            var buffer: [1]Node.Index = undefined;
            if (tree.nodeTag(node) == .fn_decl or (tree.fullFnProto(&buffer, node) orelse continue).name_token == null) continue;
            // The node after a declaration's prototype is not its body, so
            // this looks for the `{` instead.
            if (tree.tokenTag(tree.lastToken(node) + 1) == .l_brace) continue;
            switch (f.status(node)) {
                .trusted => try f.trust(node),
                .malformed => {},
                .checked => unreachable,
                .unchecked => for (f.blocks) |block| {
                    if (block.token != tree.firstToken(node)) continue;
                    const word = block.word orelse continue;
                    try f.fail(wordOffset(tree.source, block.start), "'{t}' before a function without a body needs '//@ trusted' too", .{word});
                },
            }
        }
    }

    /// Lists the trusted function `node` in the summary.
    fn trust(f: File, node: Node.Index) Allocator.Error!void {
        var buffer: [1]Node.Index = undefined;
        const proto = f.tree.fullFnProto(&buffer, node).?;
        const name = if (proto.name_token) |token| f.tree.tokenSlice(token) else "?";
        const text = try std.fmt.allocPrint(f.arena, "'{s}' is trusted: zct does not check its body", .{name});
        f.output.summary.trusted += 1;
        try f.output.summary.notes.append(f.arena, .{ .kind = .note, .offset = f.tree.tokenStart(proto.ast.fn_token), .text = text });
    }

    /// Whether the function `node` is checked.
    fn status(f: File, node: Node.Index) Status {
        return annotations.status(f.tree, f.blocks, f.file_wide, node);
    }

    /// The contract of the function `node`, allocated from `arena`
    /// (contracts spec): its `ensures` lines, and the `assert` calls and
    /// ghost `//@ assert(P);` lines at the start of its body, before any
    /// other statement or ghost code. The precondition of a law or lemma is
    /// its hypotheses (`hypotheses`).
    fn contract(f: File, arena: Allocator, node: Node.Index) Allocator.Error!Contract {
        const tree = f.tree;
        const unit = f.index;
        const first = tree.firstToken(node);
        var pre: std.ArrayList(Expr) = .empty;
        var post: std.ArrayList(Ensures) = .empty;
        var borrows: std.ArrayList(Ensures) = .empty;
        var asserts: std.ArrayList(Node.Index) = .empty;
        var ghost: std.ArrayList(usize) = .empty;
        for (f.blocks) |block| {
            if (block.token != first or block.word != .ensures) continue;
            const text = block.text orelse continue;
            const list = if (f.saysBorrows(text.tree, text.node, first)) &borrows else &post;
            try list.append(arena, .{ .capture = block.capture, .expr = .{ .tree = text.tree, .base = text.base, .node = text.node, .unit = unit } });
        }
        if (tree.nodeTag(node) != .fn_decl) return .{ .post = post.items, .borrows = borrows.items };
        const body = tree.nodeData(node).node_and_node[1];
        var buffer: [2]Node.Index = undefined;
        if (totality.kindOf(tree, f.blocks, node).proof()) {
            const count = try f.hypotheses(node);
            for (tree.blockStatements(&buffer, body).?[0..count]) |statement| {
                try pre.append(arena, .{ .tree = tree, .base = 0, .node = (try f.assertCondition(tree, statement)).?, .unit = unit });
                try asserts.append(arena, statement);
            }
            return .{ .pre = pre.items, .post = post.items, .asserts = asserts.items };
        }
        for (tree.blockStatements(&buffer, body).?) |statement| {
            if (!try f.ghostAsserts(arena, tree.firstToken(statement), &pre, &ghost)) break;
            const cond = try f.assertCondition(tree, statement) orelse break;
            try pre.append(arena, .{ .tree = tree, .base = 0, .node = cond, .unit = unit });
            try asserts.append(arena, statement);
        } else {
            _ = try f.ghostAsserts(arena, tree.lastToken(body), &pre, &ghost);
        }
        if (f.trial) |trial| if (trial.of.unit == unit and f.by_node.get(node) == trial.of.function) try pre.appendSlice(arena, trial.conditions);
        return .{ .pre = pre.items, .post = post.items, .borrows = borrows.items, .asserts = asserts.items, .ghost = ghost.items };
    }

    /// Whether `node` of `text`, the claim of a line before `token`, calls
    /// the built-in spec function `borrows`.
    fn saysBorrows(f: File, text: Ast, node: Node.Index, token: Ast.TokenIndex) bool {
        return callsBorrows(text, node) and memberAt(f.tree, f.unitAt(f.index).containers, token, "borrows") == null;
    }

    /// How many of the first statements of the law or lemma `node` are its
    /// hypotheses: the asserts before any other statement or ghost code
    /// and before the first whose condition calls a function that is no
    /// spec, which is what the law is about. A law that has nothing else
    /// claims its last assert. Provisional name.
    fn hypotheses(f: File, node: Node.Index) Allocator.Error!usize {
        const tree = f.tree;
        const body = tree.nodeData(node).node_and_node[1];
        var buffer: [2]Node.Index = undefined;
        const statements = tree.blockStatements(&buffer, body).?;
        for (statements, 0..) |statement, i| {
            for (f.blocks) |block| if (block.token == tree.firstToken(statement) and !annotations.onlyLogs(block)) return i;
            const cond = try f.assertCondition(tree, statement) orelse return i;
            if (try f.callsCode(cond)) return i;
        }
        for (f.blocks) |block| if (block.token == tree.lastToken(body) and !annotations.onlyLogs(block)) return statements.len;
        return statements.len -| 1;
    }

    /// Reports each compile log, as Zig does, with what zct knows there
    /// (annotations spec). Provisional name.
    fn compileLogs(f: File) Allocator.Error!void {
        var logs: std.ArrayList(usize) = .empty;
        for (f.blocks) |block| try logsIn(f.arena, block, &logs);
        for (logs.items) |log| {
            try f.fail(log, "found compile log statement", .{});
            const notes = f.output.logs.get(log) orelse {
                try f.note(log, "zct did not check this code", .{});
                continue;
            };
            if (notes.items.len == 0) try f.note(log, "no run reaches this", .{});
            for (notes.items) |n| try f.note(n.offset, "{s}", .{n.text});
        }
    }

    /// Appends the offsets of the compile logs in `block`. Provisional name.
    fn logsIn(arena: Allocator, block: Block, logs: *std.ArrayList(usize)) Allocator.Error!void {
        if (block.word != null) return;
        const text = block.text orelse return;
        for (0..text.tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            if (annotations.isLog(text.tree, node)) try logs.append(arena, text.base + text.tree.tokenStart(text.tree.nodeMainToken(node)));
        }
    }

    /// Whether the condition `node` calls a function that is neither a spec
    /// nor one of the standard library. Provisional name.
    fn callsCode(f: File, node: Node.Index) Allocator.Error!bool {
        const tree = f.tree;
        for (tree.firstToken(node) + 1..tree.lastToken(node) + 1) |i| {
            const paren: Ast.TokenIndex = @intCast(i);
            if (tree.tokenTag(paren) != .l_paren or tree.tokenTag(paren - 1) != .identifier) continue;
            const token = paren - 1;
            if (try f.stdCallee(f.arena, tree, token, &.{}) != null) continue;
            const name = tree.tokenSlice(token);
            const unit = f.unitAt(f.index);
            if (tree.tokenTag(token - 1) != .period) {
                const member = memberAt(tree, unit.containers, token, name) orelse return true;
                if (totality.kindOf(tree, f.blocks, member.decl) != .spec) return true;
                continue;
            }
            if (tree.tokenTag(token - 2) != .identifier or tree.tokenTag(token - 3) == .period) return true;
            const import = f.importOf(tree.tokenSlice(token - 2)) orelse return true;
            const u = import.unit orelse return true;
            const decl = f.unitFunction(u, name) orelse return true;
            if (totality.kindOf(f.unitAt(u).tree, f.unitAt(u).blocks, decl) != .spec) return true;
        }
        return false;
    }

    /// Appends to `pre` the conditions of the ghost blocks that annotate
    /// `token`, and their indices in `blocks` to `ghost`, if each block holds
    /// only `assert` calls, compile logs aside. Returns whether they do.
    fn ghostAsserts(f: File, arena: Allocator, token: Ast.TokenIndex, pre: *std.ArrayList(Expr), ghost: *std.ArrayList(usize)) Allocator.Error!bool {
        const pre_len = pre.items.len;
        const ghost_len = ghost.items.len;
        for (f.blocks, 0..) |block, i| {
            if (block.token != token or block.word != null) continue;
            const ok = if (block.text) |text| ok: {
                var buffer: [2]Node.Index = undefined;
                for (text.tree.blockStatements(&buffer, text.node).?) |statement| {
                    if (annotations.isLog(text.tree, statement)) continue;
                    const cond = try f.assertCondition(text.tree, statement) orelse break :ok false;
                    try pre.append(arena, .{ .tree = text.tree, .base = text.base, .node = cond, .unit = f.index });
                }
                break :ok true;
            } else false;
            if (!ok) {
                pre.shrinkRetainingCapacity(pre_len);
                ghost.shrinkRetainingCapacity(ghost_len);
                return false;
            }
            try ghost.append(arena, i);
        }
        return true;
    }

    /// The condition of the statement `node` of `tree`, if it is a call of
    /// `assert`.
    fn assertCondition(f: File, tree: Ast, node: Node.Index) Allocator.Error!?Node.Index {
        var buffer: [1]Node.Index = undefined;
        const call = tree.fullCall(&buffer, node) orelse return null;
        if (call.ast.params.len != 1 or !try f.isAssert(tree, call.ast.fn_expr)) return null;
        return call.ast.params[0];
    }

    /// Whether the callee `node` of `tree` is `std.debug.assert`, by any
    /// name that a `const` at the top of the file gives it (`stdPath`).
    fn isAssert(f: File, tree: Ast, node: Node.Index) Allocator.Error!bool {
        switch (tree.nodeTag(node)) {
            .field_access, .identifier => {},
            else => return false,
        }
        const path = try f.stdCallee(f.arena, tree, tree.lastToken(node), &.{}) orelse return false;
        return path.len == 2 and std.mem.eql(u8, path[0], "debug") and std.mem.eql(u8, path[1], "assert");
    }

    /// The function in the std table that a call calls whose callee's last
    /// name is `token` of `tree`, if it names one: as `std.mem.eql`, where
    /// the file declares `const std = @import("std");`, or through a name
    /// that a `const` at the top of the file or of `container` makes an
    /// alias, as `mem.eql` after `const mem = std.mem;`. Zig lets no local
    /// shadow either.
    fn stdFunction(f: File, arena: Allocator, tree: Ast, token: Ast.TokenIndex, container: []const Node.Index) Allocator.Error!?Node.Index {
        return f.table.function(try f.stdCallee(arena, tree, token, container) orelse return null);
    }

    /// The path under `std` of the callee of a call whose callee's last
    /// name is `token` of `tree`, if its names stand for one
    /// (`stdPath`), whether or not the table has it.
    fn stdCallee(f: File, arena: Allocator, tree: Ast, token: Ast.TokenIndex, container: []const Node.Index) Allocator.Error!?[]const []const u8 {
        var first = token;
        while (first >= 2 and tree.tokenTag(first - 1) == .period and tree.tokenTag(first - 2) == .identifier) first -= 2;
        if (first >= 1 and tree.tokenTag(first - 1) == .period) return null;
        return f.stdPath(arena, try dottedNames(arena, tree, first, token) orelse return null, container);
    }

    /// The path under `std` that the names `names` stand for, as `mem.eql`
    /// for `std.mem.eql` where the file declares `const std =
    /// @import("std");`, or for `mem.eql` after `const mem = std.mem;` or
    /// `const mem = @import("std").mem;` at the top of the file or of
    /// `container`, if they stand for one.
    fn stdPath(f: File, arena: Allocator, names: []const []const u8, container: []const Node.Index) Allocator.Error!?[]const []const u8 {
        var path = names;
        // An alias may name another, but not without end.
        for (0..8) |_| {
            const target = try f.alias(arena, path[0], container) orelse return null;
            path = try std.mem.concat(arena, []const u8, &.{ target, path[1..] });
            if (std.mem.eql(u8, path[0], std_import)) return path[1..];
        }
        return null;
    }

    /// The names that the `const` called `name` at the top of `container`
    /// or of the file is an alias of, as `std` and `mem` for
    /// `const mem = std.mem;`, if it is one. An import of the standard
    /// library counts as the name `std_import`.
    fn alias(f: File, arena: Allocator, name: []const u8, container: []const Node.Index) Allocator.Error!?[]const []const u8 {
        const tree = f.tree;
        for ([_][]const Node.Index{ container, tree.rootDecls() }) |members| {
            for (members) |member| {
                const decl = tree.fullVarDecl(member) orelse continue;
                if (!std.mem.eql(u8, tree.tokenSlice(decl.ast.mut_token + 1), name)) continue;
                if (tree.tokenTag(decl.ast.mut_token) != .keyword_const) return null;
                const init = decl.ast.init_node.unwrap() orelse return null;
                const first = tree.firstToken(init);
                const last = tree.lastToken(init);
                if (first + 3 > last or !std.mem.eql(u8, tree.tokenSlice(first), "@import") or !std.mem.eql(u8, tree.tokenSlice(first + 2), "\"std\"")) return dottedNames(arena, tree, first, last);
                if (first + 3 == last) return try arena.dupe([]const u8, &.{std_import});
                if (tree.tokenTag(first + 4) != .period) return null;
                const rest = try dottedNames(arena, tree, first + 5, last) orelse return null;
                return try std.mem.concat(arena, []const u8, &.{ &.{std_import}, rest });
            }
        }
        return null;
    }

    pub fn fail(f: File, offset: usize, comptime format: []const u8, args: anytype) Allocator.Error!void {
        const text = try std.fmt.allocPrint(f.arena, format, args);
        try f.output.messages.append(f.arena, .{ .kind = .@"error", .offset = offset, .text = text });
    }

    /// Adds a note at `offset`, which follows the error before it.
    fn note(f: File, offset: usize, comptime format: []const u8, args: anytype) Allocator.Error!void {
        try f.noteIn(null, offset, format, args);
    }

    /// Adds a note at `offset` of the unit `unit`, or of this file when
    /// it is null. Provisional name.
    fn noteIn(f: File, unit: ?u32, offset: usize, comptime format: []const u8, args: anytype) Allocator.Error!void {
        const text = try std.fmt.allocPrint(f.arena, format, args);
        try f.output.messages.append(f.arena, .{ .kind = .note, .offset = offset, .text = text, .unit = unit });
    }
};

const Status = annotations.Status;

/// A Zig expression of the file, or of an annotation's text: its tree, the
/// offset in the file of the tree's first byte, and its node. Provisional
/// name.
pub const Expr = struct {
    tree: Ast,
    base: usize,
    node: Node.Index,
    /// The unit whose file it is in, or `Table.std_unit`. Provisional name.
    unit: u32,
    /// In the contract of a callee, the types that the callee's generic
    /// parameters stand for in the call. Provisional name.
    bindings: []const TypeBinding = &.{},
    /// Whether it is a condition of a `Trial`.
    guess: bool = false,

    fn at(e: Expr, node: Node.Index) Expr {
        var part = e;
        part.node = node;
        return part;
    }

    pub fn offset(e: Expr, token: Ast.TokenIndex) usize {
        return e.base + e.tree.tokenStart(token);
    }

    fn text(e: Expr) []const u8 {
        return nodeText(e.tree, e.node);
    }
};

/// What a function promises and requires (contracts spec, design D4).
/// Provisional name.
pub const Contract = struct {
    /// The precondition, one condition for each `assert`.
    pre: []const Expr = &.{},
    post: []const Ensures = &.{},
    /// The lines `ensures |r| borrows(r, p)`, which the ownership passes
    /// check: they say where a returned pointer comes from.
    borrows: []const Ensures = &.{},
    /// The `assert` statements of the precondition, which the body assumes.
    asserts: []const Node.Index = &.{},
    /// The ghost blocks of the precondition, by index in the file's blocks.
    ghost: []const usize = &.{},

    /// The contract of a callee, whose generic parameters stand for
    /// `bindings`.
    fn with(contract: Contract, arena: Allocator, bindings: []const TypeBinding) Allocator.Error!Contract {
        var c = contract;
        const pre = try arena.dupe(Expr, contract.pre);
        for (pre) |*e| e.bindings = bindings;
        const post = try arena.dupe(Ensures, contract.post);
        for (post) |*e| e.expr.bindings = bindings;
        c.pre = pre;
        c.post = post;
        return c;
    }
};

/// The index in `names`, the parameters, of `p` in the line
/// `ensures |r| borrows(r, p)`, or null if it says anything else.
pub fn borrowed(line: Ensures, names: []const []const u8) ?u32 {
    const tree = line.expr.tree;
    var buffer: [1]Node.Index = undefined;
    const args = tree.fullCall(&buffer, line.expr.node).?.ast.params;
    if (args.len != 2) return null;
    for (args) |arg| if (tree.nodeTag(arg) != .identifier) return null;
    if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(args[0])), line.capture orelse return null)) return null;
    for (names, 0..) |name, i| if (std.mem.eql(u8, name, tree.tokenSlice(tree.nodeMainToken(args[1])))) return @intCast(i);
    return null;
}

/// An `ensures |capture| expr` line. Provisional name.
pub const Ensures = struct { capture: ?[]const u8, expr: Expr };

/// The names of `a.b.c`, the tokens `first` to `last` of `tree`, if they
/// are names joined by `.`, allocated from `arena`.
fn dottedNames(arena: Allocator, tree: Ast, first: Ast.TokenIndex, last: Ast.TokenIndex) Allocator.Error!?[]const []const u8 {
    if ((last - first) % 2 != 0) return null;
    const out = try arena.alloc([]const u8, (last - first) / 2 + 1);
    for (out, 0..) |*name, i| {
        const token: Ast.TokenIndex = @intCast(first + 2 * i);
        if (tree.tokenTag(token) != .identifier) return null;
        if (i > 0 and tree.tokenTag(token - 1) != .period) return null;
        name.* = tree.tokenSlice(token);
    }
    return out;
}

/// The source of `node`.
pub fn nodeText(tree: Ast, node: Node.Index) []const u8 {
    const last = tree.lastToken(node);
    return tree.source[tree.tokenStart(tree.firstToken(node)) .. tree.tokenStart(last) + tree.tokenSlice(last).len];
}

/// `text` with each run of whitespace made one space, allocated from
/// `arena`, as where source that spans lines appears in a note.
pub fn collapsed(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (words.next()) |word| {
        if (out.items.len > 0) try out.append(arena, ' ');
        try out.appendSlice(arena, word);
    }
    return out.items;
}

/// The wrapping form of the operator that `source` starts with, such as
/// `+%` for `+` or `*%=` for `*=`, if it has one.
fn wrappingForm(source: []const u8) ?[]const u8 {
    const forms = [_][2][]const u8{
        .{ "+=", "+%=" }, .{ "-=", "-%=" }, .{ "*=", "*%=" },
        .{ "+", "+%" },   .{ "-", "-%" },   .{ "*", "*%" },
    };
    for (forms) |form| if (std.mem.startsWith(u8, source, form[0])) return form[1];
    return null;
}

/// The source of `node`, in parentheses unless it is a name, a literal or
/// a postfix expression, as where it replaces a name in a claim.
fn operandText(arena: Allocator, tree: Ast, node: Node.Index) Allocator.Error![]const u8 {
    const source = nodeText(tree, node);
    return switch (tree.nodeTag(node)) {
        .identifier, .number_literal, .char_literal, .string_literal, .enum_literal, .field_access, .array_access, .unwrap_optional, .grouped_expression, .call_one, .call_one_comma, .call, .call_comma, .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => source,
        else => std.fmt.allocPrint(arena, "({s})", .{source}),
    };
}

/// The name of the `const` that the statement `node` declares, when its
/// value is `e`.
/// Whether one of the tokens `first` to `last` of `tree` is the identifier
/// `name`.
fn identifierIn(tree: *const Ast, first: Ast.TokenIndex, last: Ast.TokenIndex, name: []const u8) bool {
    var token = first;
    while (token <= last) : (token += 1) {
        if (tree.tokenTag(token) == .identifier and std.mem.eql(u8, tree.tokenSlice(token), name)) return true;
    }
    return false;
}

fn constNamed(tree: Ast, node: Node.Index, e: Node.Index) ?[]const u8 {
    const decl = tree.fullVarDecl(node) orelse return null;
    if (tree.tokenTag(decl.ast.mut_token) != .keyword_const) return null;
    if ((decl.ast.init_node.unwrap() orelse return null) != e) return null;
    return tree.tokenSlice(decl.ast.mut_token + 1);
}

/// Whether `node` is `null`.
fn isNull(tree: Ast, node: Node.Index) bool {
    return tree.nodeTag(node) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "null");
}

/// For `x == null` or `x != null`, `x`.
pub fn nullTested(tree: Ast, node: Node.Index) ?Node.Index {
    const tag = tree.nodeTag(node);
    if (tag != .equal_equal and tag != .bang_equal) return null;
    const lhs, const rhs = tree.nodeData(node).node_and_node;
    if (isNull(tree, rhs)) return lhs;
    if (isNull(tree, lhs)) return rhs;
    return null;
}

/// Whether code in the statement or expression `node` may leave it, as
/// `try`, `return`, `break` and `continue` do.
fn mayExit(tree: Ast, node: Node.Index) bool {
    var token = tree.firstToken(node);
    const last = tree.lastToken(node);
    while (token <= last) : (token += 1) {
        switch (tree.tokenTag(token)) {
            .keyword_try, .keyword_return, .keyword_break, .keyword_continue => return true,
            else => {},
        }
    }
    return false;
}

/// The label of the block `node`, if it has one.
pub fn blockLabel(tree: Ast, node: Node.Index) ?[]const u8 {
    const lbrace = tree.nodeMainToken(node);
    return if (tree.tokenTag(lbrace - 1) == .colon) tree.tokenSlice(lbrace - 2) else null;
}

/// Whether `node` is a block.
fn isBlock(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .block_two, .block_two_semicolon, .block, .block_semicolon => true,
        else => false,
    };
}

/// Whether the expression `node` splits its statement: it is a `try`, a
/// `return`, `break` or `continue`, a block or a loop, or a part of it may
/// leave it on some of its paths only, or is a block that yields nothing,
/// or it is `x catch null` or `x orelse error.E`, whose paths have types
/// that only the type the code expects holds.
fn splits(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .@"try", .@"return", .@"break", .@"continue" => true,
        .block_two, .block_two_semicolon, .block, .block_semicolon => true,
        .while_simple, .while_cont, .@"while", .for_simple, .@"for" => true,
        .@"catch", .@"orelse" => {
            const rhs = tree.nodeData(node).node_and_node[1];
            return isBlock(tree, rhs) or isNull(tree, rhs) or tree.nodeTag(rhs) == .error_value or mayExit(tree, node);
        },
        .@"if", .if_simple => {
            const full = tree.fullIf(node).?;
            if (prongSplits(tree, full.ast.then_expr)) return true;
            if (full.ast.else_expr.unwrap()) |e| if (prongSplits(tree, e)) return true;
            return mayExit(tree, node);
        },
        .@"switch", .switch_comma => {
            const full = tree.fullSwitch(node).?;
            if (full.label_token != null) return true;
            for (full.ast.cases) |case| {
                if (prongSplits(tree, tree.fullSwitchCase(case).?.ast.target_expr)) return true;
            }
            return mayExit(tree, node);
        },
        .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or, .bool_not => mayExit(tree, node),
        else => false,
    };
}

/// Whether a prong of the `if` or `switch` `node` is a literal `.{ ... }`.
fn givesLiteral(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .grouped_expression => givesLiteral(tree, tree.nodeData(node).node_and_token[0]),
        .@"if", .if_simple => {
            const full = tree.fullIf(node).?;
            return givesLiteral(tree, full.ast.then_expr) or if (full.ast.else_expr.unwrap()) |e| givesLiteral(tree, e) else false;
        },
        .@"switch", .switch_comma => for (tree.fullSwitch(node).?.ast.cases) |case| {
            if (givesLiteral(tree, tree.fullSwitchCase(case).?.ast.target_expr)) break true;
        } else false,
        else => dotLiteral(tree, node),
    };
}

/// Whether the prong `node` makes the `if` or `switch` it is in split.
fn prongSplits(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .grouped_expression => prongSplits(tree, tree.nodeData(node).node_and_token[0]),
        .@"catch", .@"orelse", .@"if", .if_simple, .@"switch", .switch_comma => splits(tree, node),
        else => isBlock(tree, node),
    };
}

/// The source of `e` with each name of `names` that is not a field
/// replaced by the matching text of `texts`; the last of equal names wins.
fn substitute(arena: Allocator, e: Expr, names: []const []const u8, texts: []const []const u8) Allocator.Error![]const u8 {
    const tree = e.tree;
    const first = tree.firstToken(e.node);
    const last = tree.lastToken(e.node);
    var out: std.ArrayList(u8) = .empty;
    var pos: usize = tree.tokenStart(first);
    var token = first;
    while (token <= last) : (token += 1) {
        if (tree.tokenTag(token) != .identifier or (token > first and tree.tokenTag(token - 1) == .period)) continue;
        const slice = tree.tokenSlice(token);
        var i = names.len;
        while (i > 0) {
            i -= 1;
            if (!std.mem.eql(u8, names[i], slice)) continue;
            try out.appendSlice(arena, tree.source[pos..tree.tokenStart(token)]);
            try out.appendSlice(arena, texts[i]);
            pos = tree.tokenStart(token) + slice.len;
            break;
        }
    }
    try out.appendSlice(arena, tree.source[pos .. tree.tokenStart(last) + tree.tokenSlice(last).len]);
    return out.items;
}

/// The integer literal `node`: a number, a char, or a negated one.
fn literalValue(tree: Ast, node: Node.Index) ?Number {
    const slice = tree.tokenSlice(tree.nodeMainToken(node));
    return switch (tree.nodeTag(node)) {
        .number_literal => switch (std.zig.parseNumberLiteral(slice)) {
            .int => |n| n,
            .big_int => std.fmt.parseInt(Number, slice, 0) catch null,
            else => null,
        },
        .char_literal => switch (std.zig.parseCharLiteral(slice)) {
            .success => |c| c,
            .failure => null,
        },
        .negation => -(literalValue(tree, tree.nodeData(node).node) orelse return null),
        else => null,
    };
}

/// The offset of the text after the `//@` that starts at `start`.
fn wordOffset(text: []const u8, start: usize) usize {
    var i = start + 3;
    while (i < text.len and text[i] == ' ') i += 1;
    return i;
}

/// An integer that zct works out, and its type, if that is not
/// `comptime_int`.
const Constant = struct {
    value: Number,
    int: ?Int = null,

    /// The result `value` of an operator on `a` and `b`, or null if it does
    /// not fit its type, which Zig rejects.
    fn with(a: Constant, value: Number, b: Constant) ?Constant {
        const int = if (a.int) |x| if (b.int) |y| if (y.within(x)) x else y else x else b.int;
        if (int) |x| if (value < x.min or value > x.max) return null;
        return .{ .value = value, .int = int };
    }

    /// `x` as a value of `ty`, if that is an integer type that holds it.
    fn as(x: Constant, ty: Type) ?Constant {
        return switch (ty) {
            .comptime_int => .{ .value = x.value },
            .int => |int| if (x.value < int.min or x.value > int.max) null else .{ .value = x.value, .int = int },
            else => null,
        };
    }

    fn typed(x: Constant) Value {
        return .{ .operand = .{ .int = x.value }, .ty = if (x.int) |int| .{ .int = int } else .comptime_int };
    }
};

/// The width of the widest integer types zct reads.
const max_bits = 128;

/// A Zig integer type, as the range of its values.
const Int = struct {
    /// As the source spells it, such as `u32` or `usize`.
    name: []const u8,
    min: Number,
    max: Number,

    /// The integer type called `name`, if it has at most 128 bits. `usize`
    /// and `isize` have 64, and C's types what they have on every target
    /// with a 64-bit `usize`. `c_long` has 32 on some, and is not read.
    fn named(name: []const u8) ?Int {
        if (std.mem.eql(u8, name, "usize")) return .bits(name, false, 64);
        if (std.mem.eql(u8, name, "isize")) return .bits(name, true, 64);
        const c_types = [_]struct { []const u8, u8 }{ .{ "short", 16 }, .{ "int", 32 }, .{ "longlong", 64 } };
        if (std.mem.startsWith(u8, name, "c_")) {
            const signed = name.len > 2 and name[2] != 'u';
            const rest = name[if (signed or name.len == 2) 2 else 3..];
            for (c_types) |c| if (std.mem.eql(u8, rest, c[0])) return .bits(name, signed, c[1]);
        }
        if (name.len < 2 or (name[0] != 'u' and name[0] != 'i')) return null;
        const n = std.fmt.parseInt(u8, name[1..], 10) catch return null;
        if (n == 0 or n > max_bits or name[1] == '0') return null;
        return .bits(name, name[0] == 'i', n);
    }

    fn bits(name: []const u8, signed: bool, n: u8) Int {
        const one: Number = 1;
        return if (signed)
            .{ .name = name, .min = -(one << (n - 1)), .max = (one << (n - 1)) - 1 }
        else
            .{ .name = name, .min = 0, .max = (one << n) - 1 };
    }

    /// The number of bits of `int`.
    fn width(int: Int) u8 {
        const magnitude: u8 = @intCast(@bitSizeOf(Number) - @clz(int.max));
        return if (int.min < 0) magnitude + 1 else magnitude;
    }

    /// Whether every value of `a` is a value of `b`.
    fn within(a: Int, b: Int) bool {
        return b.min <= a.min and a.max <= b.max;
    }
};

const usize_type: Int = .bits("usize", false, 64);

/// The smallest integer type that holds every value from `low` to `high`,
/// as Zig's `std.math.IntFittingRange` gives it, if zct supports it: not
/// `u0` and at most 128 bits.
fn fittingRange(arena: Allocator, low: Number, high: Number) Allocator.Error!?Int {
    const signed = low < 0;
    const magnitude = if (signed) @max(-low - 1, high) else high;
    const n = @bitSizeOf(Number) - @as(u16, @clz(magnitude)) + @intFromBool(signed);
    if (n == 0 or n > max_bits) return null;
    const name = try std.fmt.allocPrint(arena, "{c}{d}", .{ @as(u8, if (signed) 'i' else 'u'), n });
    return .bits(name, signed, @intCast(n));
}

/// Whether Zig knows the result of an operation on two values at compile
/// time, given whether it knows each: only if it knows both.
fn knownBoth(a: ?bool, b: ?bool) ?bool {
    if (a == false or b == false) return false;
    if (a == null or b == null) return null;
    return true;
}

/// An integer constant of the standard library whose value zct cannot work
/// out, such as `std.Io.Dir.max_path_bytes`, which depends on the target:
/// `decl` in the tree of `unit`. `name` is the source that names it.
/// Provisional name.
const LibraryConstant = struct {
    name: []const u8,
    unit: u32,
    decl: Node.Index,

    fn same(a: LibraryConstant, b: LibraryConstant) bool {
        return a.unit == b.unit and a.decl == b.decl;
    }
};

/// The Zig type of a value the body computes.
pub const Type = union(enum) {
    int: Int,
    comptime_int,
    bool,
    /// `f32` or `f64`, opaque.
    float: Float,
    /// `[]T` or `[]const T`.
    slice: Slice,
    /// `[n]T`, with `n` a number zct knows, or a constant of the standard
    /// library.
    array: Array,
    void,
    /// An exhaustive `enum`, as a sum of unit variants.
    enumeration: Container,
    /// `?T`.
    optional: Optional,
    /// `E!T` or `!T`. The error set is opaque.
    error_union: ErrorUnion,
    /// An error set, opaque: the type of `error.X` and of the capture of a
    /// `catch`.
    error_set: ErrorSet,
    /// A `struct`, as a record of its fields.
    structure: Container,
    /// A tagged union, as a sum of its fields.
    tagged_union: Container,
    /// `*T` or `*const T`.
    pointer: Pointer,
    /// A type zct cannot read, whose values it knows nothing about, such
    /// as `[*]u8`. Provisional name.
    unknown: Unknown,

    const Float = struct { name: []const u8, bits: u8 };
    const Slice = struct { name: []const u8, elem: *const Type, mutable: bool };
    /// `named` is the constant that is the length, if zct does not know
    /// the number, and `len` then says nothing.
    const Array = struct {
        name: []const u8,
        len: u64,
        named: ?LibraryConstant = null,
        elem: *const Type,

        fn same(a: Array, b: Array) bool {
            if ((a.named == null) != (b.named == null)) return false;
            return (if (a.named) |x| x.same(b.named.?) else a.len == b.len) and a.elem.same(b.elem.*);
        }
    };
    const Optional = struct { name: []const u8, child: *const Type };
    const ErrorUnion = struct { name: []const u8, payload: *const Type };
    const ErrorSet = struct { name: []const u8 };
    /// A struct, enum or union by its declaration: `node`, in the tree of
    /// `unit` or of the std table, and the type arguments of the function
    /// that returns it, as `T = u32` for `std.ArrayList(u32)`. Its fields
    /// or variants are read when code looks inside it (`membersOf`), so a
    /// container may contain itself. Provisional name.
    pub const Container = struct {
        name: []const u8,
        unit: u32,
        node: Node.Index,
        args: []const TypeBinding = &.{},

        fn same(a: Container, b: Container) bool {
            return a.unit == b.unit and a.node == b.node and sameBindings(a.args, b.args);
        }

        pub fn table(c: Container) bool {
            return c.unit == Table.std_unit;
        }
    };
    /// `name` is the source that names the type in the tree of `unit`, or
    /// its path from `std` for one of the standard library. `node` is its
    /// declaration, where zct found one.
    pub const Unknown = struct {
        name: []const u8,
        unit: u32,
        node: ?Node.Index = null,

        fn same(a: Unknown, b: Unknown) bool {
            if (a.unit != b.unit) return false;
            if (a.node != null and b.node != null) return a.node.? == b.node.?;
            return std.mem.eql(u8, a.name, b.name);
        }
    };
    const Pointer = struct { name: []const u8, child: *const Type, mutable: bool };
    /// A field of a struct, with its default value, or a variant of a
    /// union, with its payload type.
    /// It is `fixed` if Zig knows its value at compile time, as of a
    /// `comptime` field.
    pub const Member = struct { name: []const u8, ty: *const Type, default: ?Node.Index = null, fixed: bool = false };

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
            .array => |a| to == .array and a.same(to.array),
            .void => to == .void,
            .enumeration => |a| to == .enumeration and a.same(to.enumeration),
            .optional => |a| to == .optional and a.child.becomes(to.optional.child.*),
            .error_union => |a| to == .error_union and a.payload.becomes(to.error_union.payload.*),
            .error_set => to == .error_set,
            .structure => |a| to == .structure and a.same(to.structure),
            .tagged_union => |a| to == .tagged_union and a.same(to.tagged_union),
            .unknown => |a| to == .unknown and a.same(to.unknown),
            .pointer => |a| to == .pointer and (a.mutable or !to.pointer.mutable) and a.child.same(to.pointer.child.*),
        };
    }

    /// Whether an optional or error union of `a` coerces to one of `b`: they
    /// are the same, but a slice or pointer may become `const`.
    fn becomes(a: Type, b: Type) bool {
        return switch (a) {
            .slice, .pointer => a.coerces(b),
            else => a.same(b),
        };
    }

    /// Whether `a` and `b` have the same values, as the element types of
    /// slices or arrays that coerce must: whether each coerces to the
    /// other, found in one walk over the two, since a check each way at
    /// each level takes time exponential in how deep types nest, which a
    /// generic function that calls itself with `?T` makes them.
    pub fn same(a: Type, b: Type) bool {
        return switch (a) {
            .comptime_int => b == .comptime_int,
            .int => |x| b == .int and x.within(b.int) and b.int.within(x),
            .bool => b == .bool,
            .float => |x| b == .float and x.bits == b.float.bits,
            .slice => |x| b == .slice and x.mutable == b.slice.mutable and x.elem.same(b.slice.elem.*),
            .array => |x| b == .array and x.same(b.array),
            .void => b == .void,
            .enumeration => |x| b == .enumeration and x.same(b.enumeration),
            .optional => |x| b == .optional and x.child.same(b.optional.child.*),
            .error_union => |x| b == .error_union and x.payload.same(b.error_union.payload.*),
            .error_set => b == .error_set,
            .structure => |x| b == .structure and x.same(b.structure),
            .tagged_union => |x| b == .tagged_union and x.same(b.tagged_union),
            .unknown => |x| b == .unknown and x.same(b.unknown),
            .pointer => |x| b == .pointer and x.mutable == b.pointer.mutable and x.child.same(b.pointer.child.*),
        };
    }

    pub fn name(ty: Type) []const u8 {
        return switch (ty) {
            .int => |int| int.name,
            .comptime_int => "comptime_int",
            .bool => "bool",
            .void => "void",
            inline .float, .slice, .array, .enumeration, .optional, .error_union, .error_set, .structure, .tagged_union, .pointer, .unknown => |x| x.name,
        };
    }
};

/// The member of `members` called `name`, if there is one.
fn memberNamed(members: []const Type.Member, name: []const u8) ?Type.Member {
    for (members) |m| if (std.mem.eql(u8, m.name, name)) return m;
    return null;
}

/// Whether `ty` is `noreturn`, the type of what has no value.
pub fn never(ty: Type) bool {
    return ty == .unknown and std.mem.eql(u8, ty.unknown.name, "noreturn");
}

/// Whether zct cannot read `ty` or the type of what it holds, points at or
/// is a slice of.
fn hasUnknown(ty: Type) bool {
    return switch (ty) {
        .unknown => true,
        .slice => |s| hasUnknown(s.elem.*),
        .array => |a| hasUnknown(a.elem.*),
        .optional => |o| hasUnknown(o.child.*),
        .error_union => |e| hasUnknown(e.payload.*),
        .pointer => |p| hasUnknown(p.child.*),
        else => false,
    };
}

/// Whether `node` is a comparison, or tests joined by `and`, `or` and `!`.
fn isTest(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or, .bool_not => true,
        .grouped_expression => isTest(tree, tree.nodeData(node).node_and_token[0]),
        else => false,
    };
}

/// Whether `node`, the default of a field, is a literal that names nothing
/// of its file.
fn simpleDefault(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .number_literal, .char_literal, .enum_literal => true,
        .identifier => for ([_][]const u8{ "true", "false", "null" }) |name| {
            if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), name)) break true;
        } else false,
        else => false,
    };
}

/// Whether the code from the token `first` to `last` makes no other pointer
/// to the allocation `owner`: it only reads and writes its elements and
/// fields, reads its length, goes through it in a `for`, frees it or
/// returns it.
fn onlyRead(tree: Ast, first: Ast.TokenIndex, last: Ast.TokenIndex, owner: Owner) bool {
    var token = first;
    while (token <= last) : (token += 1) switch (tree.tokenTag(token)) {
        .identifier => {
            if (!std.mem.eql(u8, tree.tokenSlice(token), owner.name)) continue;
            // The name of a field.
            if (token > 0 and tree.tokenTag(token - 1) == .period) continue;
            if (!pointsNowhere(tree, token, owner)) return false;
        },
        // A capture by pointer may be of what it holds.
        .asterisk => {
            const before = tree.tokenTag(token - 1);
            if (before == .pipe or before == .comma and token + 2 < tree.tokens.len and tree.tokenTag(token + 2) == .pipe) return false;
        },
        else => {},
    };
    return true;
}

/// `onlyRead` for the name of `owner` at `token`.
fn pointsNowhere(tree: Ast, token: Ast.TokenIndex, owner: Owner) bool {
    const before = tree.tokenTag(token - 1);
    if (before == .ampersand) return false;
    var at = token + 1;
    switch (tree.tokenTag(at)) {
        .l_bracket, .period, .period_asterisk => {},
        .semicolon => return before == .keyword_return,
        .comma, .r_paren => {
            // An argument.
            if (before != .l_paren and before != .comma) return false;
            var open = token - 1;
            var depth: usize = 0;
            while (open > 0) : (open -= 1) switch (tree.tokenTag(open)) {
                .r_paren, .r_bracket, .r_brace => depth += 1,
                .l_paren, .l_bracket, .l_brace => if (depth == 0) break else {
                    depth -= 1;
                },
                else => {},
            };
            if (open == 0 or tree.tokenTag(open) != .l_paren) return false;
            const callee = tree.tokenSlice(open - 1);
            switch (tree.tokenTag(open - 1)) {
                .keyword_for => return true,
                .builtin => return std.mem.eql(u8, callee, "@memcpy") or std.mem.eql(u8, callee, "@memmove") or std.mem.eql(u8, callee, "@memset"),
                .identifier => {
                    if (open < 3 or tree.tokenTag(open - 2) != .period) return false;
                    if (!std.mem.eql(u8, callee, "free") and !std.mem.eql(u8, callee, "destroy")) return false;
                    const start = tree.source[0..tree.tokenStart(open - 2)];
                    if (!std.mem.endsWith(u8, start, owner.allocator)) return false;
                    const rest = start[0 .. start.len - owner.allocator.len];
                    return rest.len == 0 or !(std.ascii.isAlphanumeric(rest[rest.len - 1]) or rest[rest.len - 1] == '_' or rest[rest.len - 1] == '.');
                },
                else => return false,
            }
        },
        else => return false,
    }
    // What follows the name reads a part of it.
    while (true) switch (tree.tokenTag(at)) {
        .period_asterisk => at += 1,
        .period => {
            if (std.mem.eql(u8, tree.tokenSlice(at + 1), "ptr")) return false;
            at += 2;
        },
        .l_bracket => {
            var depth: usize = 0;
            while (at < tree.tokens.len) : (at += 1) switch (tree.tokenTag(at)) {
                .l_bracket => depth += 1,
                .r_bracket => {
                    depth -= 1;
                    if (depth == 0) break;
                },
                .ellipsis2 => return false,
                else => {},
            };
            at += 1;
        },
        // A method may take its address.
        .l_paren => return false,
        else => return true,
    };
}

/// Whether `node` is a name, or fields and `.*` after one, so that reading
/// it again calls nothing and claims nothing.
fn onlyNames(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .identifier => true,
        .grouped_expression, .field_access => onlyNames(tree, tree.nodeData(node).node_and_token[0]),
        .deref => onlyNames(tree, tree.nodeData(node).node),
        else => false,
    };
}

/// Whether `ty` is `std.mem.Allocator`.
pub fn isAllocator(ty: Type) bool {
    return ty == .structure and std.mem.eql(u8, ty.structure.name, "std.mem.Allocator");
}

/// Whether values of types `a` and `b` share a memory: they are the same
/// but for `const` in slice and pointer types, which Zig adds when it
/// coerces one.
fn alike(a: Type, b: Type) bool {
    return switch (a) {
        .slice => |x| b == .slice and alike(x.elem.*, b.slice.elem.*),
        .pointer => |x| b == .pointer and alike(x.child.*, b.pointer.child.*),
        else => a.same(b),
    };
}

/// The element that `read` names, with the slice or array and the index.
const Read = struct { term: Term, elem: Type, base: Value, index: Value };

/// Where an assignment writes to memory: an element of a slice, or what a
/// pointer points at. Provisional name.
const MemoryPlace = union(enum) {
    element: struct { base: Value, index: Value },
    pointer: Value,

    /// The type of the value there.
    fn ty(place: MemoryPlace) Type {
        return switch (place) {
            .element => |e| e.base.ty.slice.elem.*,
            .pointer => |p| p.ty.pointer.child.*,
        };
    }
};

/// An address that is an argument of a call: `child` is the type of what it
/// points at, and `mutable` says whether the callee may write through it.
const Address = struct {
    /// The local that it is the address of, or of a part of, and the number
    /// `k` of the local's own address, `addr(T, k)`. Null if it points at
    /// memory that another pointer leads to, as `&self.stack` does.
    local: ?struct { index: usize, k: Number },
    child: Type,
    mutable: bool,
    /// Null if zct does not follow it, as for `&xs[i]`.
    path: ?Path,
    /// The expression that it is the address of.
    operand: Node.Index,

    /// The fields to go through from the local, or from what the pointer
    /// `root` points at, to what the address points at. Provisional name.
    const Path = struct { root: ?Value, names: []const []const u8 };
};

/// A value the body computes: a literal, or the binder that holds it, by
/// de Bruijn level, so that it can be named at any depth.
const Operand = union(enum) { int: Number, boolean: bool, level: u32 };

const Value = struct {
    operand: Operand,
    ty: Type,
    /// For an optional that a test showed is not null, its payload, a
    /// value of the child type. For a union whose active variant is
    /// known, that variant's payload.
    payload: ?Operand = null,
    /// For a union, the active variant, if it is known. For an optional,
    /// `none` if it is `null` itself. For an error union that an unfolded
    /// call returned, `ok` or `err`, and `payload` is what it holds.
    variant: ?[]const u8 = null,
    /// Whether it is an integer that ghost code or a law computes exactly,
    /// which may be out of the range of every type. Provisional name.
    exact: bool = false,
    /// For the result of a call that is an optional or an error union, what
    /// the callee promises of its payload.
    promised: ?*const Promised = null,

    /// Whether Zig coerces `v` to type `to`: by its type, or, for an
    /// integer Zig knows at compile time, such as an array's length, by
    /// its value.
    fn coerces(v: Value, to: Type) bool {
        if (v.exact and to == .int) return false;
        if (v.operand == .int and to == .int) return to.int.min <= v.operand.int and v.operand.int <= to.int.max;
        return v.ty.coerces(to);
    }
};

/// The postcondition of a function that returns an optional, which holds of the payload of a call's result, with the
/// callee's names of `scope`, as `|i| i < slice.len` of `indexOfScalar`,
/// and the offset of the call. Provisional name.
const Promised = struct { post: []const Ensures, scope: []const Local, at: usize };

/// What code read of the value `of`, under the first `depth` binders: a
/// field, what it points at or an element of it in some version of memory,
/// or, as `held`, the payload that a test showed it holds. Provisional name.
const Part = struct {
    of: Operand,
    how: How,
    value: Value,
    depth: usize,

    const How = union(enum) {
        field: []const u8,
        load: Operand,
        element: struct { version: ?Operand, index: Operand },
        held,
        /// The constant with this number (`globalValue`).
        global,
        /// Its variant is this one, or it is not. A bool has the variants
        /// `true` and `false`.
        is: []const u8,
        isnt: []const u8,

        fn same(a: How, b: How) bool {
            return switch (a) {
                inline .field, .is, .isnt => |name, tag| b == tag and std.mem.eql(u8, name, @field(b, @tagName(tag))),
                else => std.meta.eql(a, b),
            };
        }
    };
};

/// How many parts back zct looks for one read before. Provisional name.
const max_parts = 256;

/// How many elements of an array literal zct keeps. Provisional name.
const max_known = 16;

const byte: Type = .{ .int = .{ .name = "u8", .min = 0, .max = 255 } };

/// Whether `ty` is a `[*]T` or `[*c]T`, whose length nothing tells: code
/// that indexes one is unsupported rather than assumed.
fn manyItems(ty: Type) bool {
    return ty == .unknown and std.mem.startsWith(u8, ty.unknown.name, "[*");
}

fn isUndefined(tree: Ast, node: Node.Index) bool {
    return tree.nodeTag(node) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "undefined");
}

/// Whether `node` takes its type from where it stands: `.{ ... }`, its
/// address, or a declaration such as `.empty` or `.init(gpa)`.
fn typedByPlace(tree: Ast, node: Node.Index) bool {
    if (tree.nodeTag(node) == .address_of) return dotLiteral(tree, tree.nodeData(node).node);
    return dotLiteral(tree, node) or declLiteral(tree, node);
}

/// Whether `node` is a literal that takes its type from where it stands,
/// `.{ ... }`.
pub fn dotLiteral(tree: Ast, node: Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .struct_init_dot, .struct_init_dot_comma, .struct_init_dot_two, .struct_init_dot_two_comma => true,
        .array_init_dot, .array_init_dot_comma, .array_init_dot_two, .array_init_dot_two_comma => true,
        else => false,
    };
}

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
    /// For a parameter that stands for memory at a loop's head, the version
    /// of memory it comes after, which orders reads in the notes.
    stamp: ?Number = null,
    /// The binder as notes show it, once a hole under it needs that.
    shown: ?*const Shown = null,
};

/// The name and stamp of a binder and of those around it, which holes
/// share. A `let` may get its name later: notes never show it from here,
/// since a `let` stands for its value. Provisional name.
const Shown = struct { name: []const u8, stamp: ?Number, depth: usize, outer: ?*const Shown };

/// What a hole claims and where, for its error.
const Obligation = struct {
    /// The offset of the operation's token.
    offset: usize,
    /// The claim in Zig syntax, such as `a + b <= 255`.
    claim: []const u8,
    /// The kind of obligation, such as `u8 overflow`.
    kind: []const u8,
    /// Whether the hole is assumed, not claimed, as the failing path of a
    /// precondition's `assert` or of a `comptime assert` is: it is never
    /// reported.
    assumed: bool = false,
    /// For a precondition, the offset of its condition in the callee's
    /// contract, and the callee's name. For a recursion measure, the offset
    /// of the measure, and the name of the function it measures.
    origin: ?usize = null,
    /// The unit `origin` is in, if it is not the file being checked.
    /// Provisional name.
    origin_unit: ?u32 = null,
    origin_kind: []const u8 = "precondition",
    callee: []const u8 = "",
    /// Whether it is about what the assignment it is at makes, while the
    /// notes give what was there before. Provisional name.
    after: bool = false,
    /// For the failing path of an `assert`, or of a ghost `switch` with no
    /// prong for some value, the depth where the path began: the facts from
    /// there up deny the claim, so the notes leave them out and give values
    /// that satisfy them instead.
    floor: ?u32 = null,
    /// For an obligation at a loop's head, the path that goes back to it.
    via: ?Via = null,
    /// The binders in scope, which the notes name variables by: a loop's
    /// parameters and a prong's payload are gone by the time `finish`
    /// reports.
    shown: ?*const Shown = null,
    /// Whether the obligation is inside a loop.
    in_loop: bool = false,
    /// Whether evaluating a condition of a `Trial` makes the obligation, and
    /// whether it only asks if the facts can be met (`Statement.role`).
    guess: bool = false,
    possible: bool = false,
    /// The binder that it is, and whether one before it on the path claims
    /// the same (`madeAgain`).
    bound: ?struct { level: u32, term: Term } = null,
    repeated: bool = false,
    /// The value of a compile log that the hole asks about.
    log: ?*const Log = null,
    /// The case of an optional that the hole asks about.
    case: ?[]const u8 = null,
};

/// A value of a compile log on one path. Provisional name.
const Log = struct {
    /// The offset of the log, and of the value, or of the log without one.
    at: usize,
    offset: usize,
    /// The depth from which claims are those of the log itself.
    floor: u32,
    source: ?[]const u8 = null,
    /// The only value it may have, if the path tells, and what tests on the
    /// path say of it.
    only: ?[]const u8 = null,
    tests: []const []const u8 = &.{},
    /// The versions of memory there, and the binders whose names now stand
    /// for other values.
    memory: []const explain.Version = &.{},
    renamed: []const u32 = &.{},
    /// Whether it is an integer, so that the facts may leave it one value.
    whole: bool = false,
};

/// A parameter, `const` or `var` in scope, by the value it names now.
/// Real code does not see a `ghost` one, which ghost code declares.
pub const Local = struct {
    name: []const u8,
    value: Value,
    mutable: bool,
    ghost: bool = false,
    /// The values that tests showed some of its fields hold, until the
    /// local is assigned.
    narrowed: []const Narrowed = &.{},
    /// For the memory of a type rather than a variable, that type: the
    /// value is the memory's version, a number that changes at each write
    /// that may reach it. Its name is no identifier, so no code names it.
    memory: ?Type = null,
    /// For the memory of an allocation that nothing else points at, what
    /// it is. Provisional name.
    owner: ?Owner = null,
    /// For a mutable local whose address `&x` a call took, the number `k`
    /// of `addr(T, k)`: the callee may have kept the pointer, so a write to
    /// memory may change the local, and a write to the local may change
    /// what memory holds. Provisional name.
    address: ?Number = null,
    /// Whether Zig knows its value at compile time, as `comptimeKnown`
    /// tells: a parameter or `var` is known only at run time, and a `const`
    /// as its value is. Null when zct cannot tell, such as for a capture.
    /// Provisional name.
    known: ?bool = null,
    /// For a local declared as `undefined` that no code used yet, whether
    /// code assigned a field of it: zct proves its rule at its first use.
    /// Provisional name.
    unset: ?enum { whole, part } = null,
};

/// An allocation that only the `const` local `name` points at, which is
/// `operand`: `allocator`, as code writes it, made it. Provisional name.
const Owner = struct { name: []const u8, operand: Operand, allocator: []const u8 };

/// An integer constant that the function sees, and its declaration in the
/// file. Provisional name.
const NamedConstant = struct { name: []const u8, decl: Node.Index, value: Value };

/// The value at `path` in a local, such as `.opt` or `.u.a`: an optional
/// field known to hold a payload, or the payload of a union's variant
/// known to be active. Provisional name.
const Narrowed = struct { path: []const u8, value: Value };

/// The name token of a capture, and whether Zig knows what it holds at
/// compile time, as `Local.known`. Provisional name.
const Capture = struct { token: Ast.TokenIndex, known: ?bool };

/// A local, or a field of one at `path`, such as `.a.b` for `s.a.b`.
/// Provisional name.
const Place = struct { local: usize, path: []const u8 };

/// What a test shows about a place: that `value` there, an optional,
/// holds the payload, or, a union, has the active `variant` with the
/// payload. Provisional name.
const Narrowing = struct { place: ?Place, value: Value, variant: ?[]const u8 = null };

/// A function that the body calls, with the types `key` of its generic
/// parameters (design D4). Provisional name.
const Callee = struct {
    decl: Target.Function,
    key: []const TypeBinding,
    /// What all of its generic and other parameters stand for.
    bindings: []const TypeBinding,
    name: []const u8,
    /// The number of the function in the core, for the notes.
    k: Number,
    /// The level of the function, while it is bound (`functionLevel`).
    level: ?u32 = null,
    /// The parameters' names and types.
    names: []const []const u8,
    params: []const Type,
    ret: Type,
    /// Empty unless the callee is checked or trusted.
    contract: Contract,
    /// The types of the memory that its result depends on, or null if two
    /// calls on the same arguments in the same memory may differ.
    /// Provisional name.
    reads: ?[]const Type,
    kind: totality.Kind,
    status: Status,
    /// Whether zct checks the callee, or trusts it, so that its
    /// postcondition holds. Provisional name.
    held: bool,
    /// Whether each call of it ends. Provisional name.
    ends: bool,
    /// Whether a call of it may unfold: zct checks it, it is total, and no
    /// attempt to translate its body in place failed. Provisional name.
    unfoldable: bool,
    /// The conditions of its contract that are no propositions, as those
    /// that call functions are, and so are evaluated where the callee is
    /// called. Provisional names.
    unstated_pre: []const Expr,
    unstated_post: []const Ensures,

    /// How many arguments come before those of its parameters.
    fn leading(f: Callee) u32 {
        return if (f.reads) |reads| @intCast(reads.len) else 1;
    }
};

/// What a call calls: a function whose declaration zct has, or why it has
/// none. Provisional name.
pub const Target = union(enum) {
    function: Function,
    gap: Gap,

    /// The function `decl` in the tree of `unit`, and the types that the
    /// type parameters of the container it is in stand for.
    pub const Function = struct { unit: u32, decl: Node.Index, args: []const TypeBinding };
};

/// The value before the `.` of a method call `x.f(...)`, which is `f`'s
/// first argument: its node, its type, and its value where only its
/// translation tells its type. Provisional name.
const Receiver = struct { node: Node.Index, ty: Type, value: ?Value = null };

/// A local whose address an arm of a join took: its name, the address's
/// number, and whether the arm may have changed it. Provisional name.
const Escape = struct { local: usize, name: []const u8, k: Number };

/// A call's callee, and its arguments: as the callee's parameters, as the
/// source spells them, and the locals whose addresses they are.
const Arguments = struct {
    callee: *Callee,
    scope: []const Local,
    texts: []const []const u8,
    addressed: []const ?Address,
    /// The first mutable address among them of a field that a rule names,
    /// if zct does not follow it. Provisional name.
    lost: ?RuledField = null,
};

/// The operand `node` of `&`: a field that the rule of the struct `of`
/// names. Provisional name.
const RuledField = struct { node: Node.Index, of: []const u8 };

/// A call that gets the address of a field that a rule names: `olds` are the
/// values, before the call, of the structs on the way to the field, whose
/// types are `structs`, and `names` are the fields to go through. The callee
/// knows nothing of the rule, so its caller proves it. Provisional name.
const Lent = struct { address: Address, structs: []const Type.Container, names: []const []const u8, olds: []const Value };

/// A call: its callee and arguments, or its value where zct has no contract
/// for the callee. Provisional name.
const Call = union(enum) { known: Arguments, value: Value };

/// A call as its caller's flow needs it. The lists have an entry for each
/// argument, the receiver first. Provisional name.
pub const Made = struct {
    /// The callee, if zct has its declaration.
    function: ?Target.Function,
    /// Whether zct checks the callee, and so knows what it uses up.
    checked: bool,
    receiver: ?Type,
    params: []const ?Type,
    /// Whether the parameter is no `comptime T: type`.
    values: []const bool,
    /// Whether the parameter's type is a type parameter, as of the `item: T`
    /// that a container keeps.
    generic: []const bool,
    /// Whether the result is of such a type, and so what a container keeps.
    stored: bool = false,
    ret: ?Type,
    /// The arguments that the result borrows from, by their place among
    /// those of `values`, if the contract of a callee that zct does not
    /// check says so.
    borrows: []const u32 = &.{},
};

/// An integer or float operand of a contract's comparison, as a term.
const Atom = struct { term: Term, float: ?u8 = null };

/// The tree that statements come from: the file's, or a ghost block's,
/// whose byte `i` is byte `base + i` of the file. Provisional name.
const Source = struct { tree: Ast, base: usize, ghost: bool, unit: u32 };

/// A declaration that a name refers to: the member `decl` of `container`,
/// in the tree of `unit`, where `args` binds the type parameters of the
/// function that returns the container. Provisional name.
pub const Declared = struct { unit: u32, container: Node.Index, decl: Node.Index, args: []const TypeBinding = &.{} };

/// A function by its path from `std`, or by its declaration. Provisional
/// name.
pub const Named = union(enum) { std: []const u8, declared: Declared };

/// A type with a name of its own in the core: a struct, an enum, a union or
/// a type zct cannot read. `members` is null until code looks inside.
/// Provisional name.
const NamedType = struct { ty: Type, term: Term, members: ?[]const Type.Member = null };

/// A statement, and the tree it comes from. Provisional name.
const Statement = struct {
    node: Node.Index,
    source: *const Source,
    /// What the statement is: one of a body, or, where `node` is a
    /// condition, a fact or a claim. Provisional name.
    role: union(enum) {
        own,
        holds,
        claims: *const Claimed,
        /// A condition of a `Trial`: it holds after its evaluation, which
        /// may trap.
        guess,
        /// Asks for values that meet the facts so far, those from this depth
        /// up among them.
        possible: u32,
        /// A compile log, on its own: the facts from this depth up that are
        /// claims are those of its values.
        log: u32,
    } = .own,
};

/// How a claim that is a statement is reported: at `token` of the code that
/// makes it, which may call the function whose condition it is.
/// Provisional name.
const Claimed = struct {
    token: Ast.TokenIndex,
    claim: []const u8,
    kind: []const u8,
    /// The condition in the callee's contract.
    origin: ?Expr = null,
    callee: []const u8 = "",
};

/// The fields of a `Translation` that say which code it translates: those of
/// the function being checked, or of one that it visits. Provisional name.
const Context = struct {
    file: File,
    kind: totality.Kind,
    index: u32,
    node: Node.Index,
    container: []const Node.Index,
    start: usize,
    end: usize,
    fn_token: Ast.TokenIndex,
    return_type: Type,
    contract: Contract,
    unstated_post: []const Ensures,
    params: []const Local,
    measure: ?Expr,
    bindings: std.ArrayList(TypeBinding),
    quiet: bool,
    real: *const Source,
    source: *const Source,
    loops: u32,
    step: Step,
    base: usize,
    visit: ?*const Visit,

    fn of(t: *const Translation) Context {
        var c: Context = undefined;
        inline for (@typeInfo(Context).@"struct".field_names) |name| @field(c, name) = @field(t, name);
        return c;
    }

    fn enter(c: Context, t: *Translation) void {
        inline for (@typeInfo(Context).@"struct".field_names) |name| @field(t, name) = @field(c, name);
    }
};

/// A stay in the code of a callee, as part of the code `from` that calls it:
/// its body, which gives `call` its value, or conditions of its contract,
/// after which the caller goes on with `k`. What the callee's own check
/// proves is assumed here. `depth` counts the visits around it.
/// Provisional name.
const Visit = struct {
    from: *const Context,
    depth: u32,
    to: union(enum) { k: *const K, call: *const Unfolding },
};

/// The call that the split `y` is at, `whole` its value as a term that calls
/// the callee, and `versions` those of the memory that the callee reads,
/// while a visit unfolds it. Provisional name.
const Unfolding = struct { y: *const Yield, args: Arguments, versions: []const Operand, whole: Value, lent: []const Lent = &.{} };

/// The value that unfolding gave an earlier call on this path, under the
/// first `depth` binders. Provisional name.
const Unfolded = struct { call: *const Unfolding, value: Value, depth: usize };

/// Statements left to translate: those of a block, then those after it.
/// A frame with `back` is the end of a loop's iteration: when its
/// statements run out, the loop goes round again. Provisional name.
const Frame = struct {
    statements: []const Statement,
    next: ?*const Frame,
    back: ?Back = null,
    /// The `defer` or `errdefer` whose block ends here, which a path that
    /// leaves the block early runs too. A `defer`'s frame holds its
    /// expression, which runs where the block ends.
    deferred: ?Deferred = null,
    /// How the function returns when the statements run out: they are the
    /// deferred code of a path that leaves it.
    exit: ?*const Exit = null,
    /// What follows the statements where that is no frame: the rest of the
    /// statement that an expression is part of. `next` is then only where
    /// the code is, for a path that leaves it. Provisional name.
    then: ?*const K = null,
    /// The labeled block or loop whose end this is, where a `break` out of
    /// it goes.
    block: ?Ending = null,
};

/// The end of a labeled block, or of any block or loop that yields a value,
/// as `yields` says. Provisional name.
/// A `continue` goes to the head of the loop `again`, for a labeled
/// `switch`.
const Ending = struct { label: ?[]const u8, yields: ?*const Yield = null, again: ?*const Loop = null };

/// The statement being translated, what follows it, and the values of its
/// parts so far, which code that translates it `again` after a split reads
/// (design D2). Provisional name.
const Step = struct {
    s: Statement,
    rest: *const Frame,
    memo: ?*const Memo = null,
    again: bool = false,
};

/// The value of the expression `node`, evaluated already: as `expressionAs`
/// gives it if `typed`, or else as `expression` does. The latest entry
/// wins. Provisional name.
const Memo = struct { node: Node.Index, value: Value, typed: bool, next: ?*const Memo };

/// A part of a statement whose paths each translate the rest of the
/// statement: a `try`, or an expression with a prong that leaves the
/// statement or is a block. `ty` is the type the code expects of it, if it
/// expects one, and `typed` says whether `expressionAs` evaluates it.
/// `apart` keeps the paths of each `if` and `switch` in it apart, though
/// they could join. Provisional name.
const Split = struct {
    node: Node.Index,
    ty: ?Type,
    typed: bool,
    mode: Mode,
    apart: bool = false,
    /// The arguments of `node`, if it is a call.
    call: ?*const Arguments = null,
};

/// Where the paths of the split `of` go on: each gives `of.node` its value
/// in `step`, then goes on with `k`. Provisional name.
const Yield = struct {
    step: Step,
    of: Split,
    k: *const K,
    /// The type of the first path's value, if `of.ty` is null: each path's
    /// must be the same.
    seen: *?Type,
    /// Where its paths merge, if they do.
    jump: ?Jump = null,
};

/// The expression of a `defer`, or of an `errdefer` if `errors`.
/// Provisional name.
const Deferred = struct { statement: Statement, errors: bool };

/// How a path leaves the function once its deferred code has run: with
/// the value of a function that returns no error union, with the success
/// value of one that does, or with an error. Provisional name.
const Exit = union(enum) { value: Returned, ok: Returned, err: Operand };

/// The `return` at `token`, or the end of the body, and the value it
/// returns, if any, with the expression it comes from. Provisional name.
const Returned = struct { token: Ast.TokenIndex, result: ?struct { node: Node.Index, value: Value } = null };

/// What a `break` or `continue` leaves: a loop, or a labeled block, by the
/// frame at its end. Provisional name.
const Exited = union(enum) { loop: *const Loop, block: *const Frame };

/// The way back to the head of `loop`. Provisional name.
const Back = struct { loop: *const Loop, via: Via };

/// Where a path goes back to a loop's head: on entry, at the end of the
/// body, or at a `continue`, as the note of an invariant's error names it.
/// Provisional name.
const Via = struct { offset: usize, kind: enum { entry, end, @"continue" } };

/// A `while` or `for` loop being translated, as a local recursive function
/// over the variables it assigns (design D3). Provisional name.
const Loop = struct {
    label: ?[]const u8,
    /// The statements after the loop, where a `break` goes.
    rest: *const Frame,
    /// The continue expression of a `while`, where a `continue` goes.
    cont: []const Statement,
    /// Where a loop that yields a value goes on with it.
    yields: ?*const Yield,
    /// The level of the recursive function.
    self: u32,
    /// The locals the loop assigns, by index in `locals`.
    vars: []const usize,
    /// The level of the iteration counter, the `n` of `invariant |n|`.
    counter: u32,
    /// The number of iterations of a `for` loop, at a depth outside the
    /// function.
    count: ?Value,
    /// The locals at the loop head, which name the parameters.
    head: []const Local,
    invariants: []const Invariant,
    bounds: []const Bound,
    /// The expression of the loop's `decreases`, if it has one.
    measure: ?Expr,
    /// The offset of the end of the body, as `Via` gives it.
    end: usize,
    /// The body, followed by the continue expression and the way back.
    body: Frame,
    /// The inputs of a `for` loop.
    inputs: []const Input,
    /// The local, by index in `locals`, of what a labeled `switch` tests,
    /// which a `continue` gives a value.
    tested: ?usize = null,
};

/// What holds at the head of a loop of the unsigned local `local`, by index
/// in `locals`: each assignment of the loop adds to it, or each takes from
/// it, so it stays on one side of its value `entry` before the loop.
/// Provisional name.
const Bound = struct { local: usize, entry: Operand, grows: bool };

/// An `invariant |capture| expr` line of a loop. Provisional name.
const Invariant = struct { capture: ?[]const u8, expr: Expr };

/// An input of a `for` loop and the name it binds: the items of a slice
/// or array, or a range from `start`. Provisional name.
const Input = struct {
    capture: ?[]const u8,
    node: Node.Index,
    source: union(enum) { items: Value, pointers: Value, range: Value, unread: Value },
};

/// What a path does once its condition is decided: run statements, decide
/// another condition, yield a value of an `if` or `switch`, or yield a bool.
const K = union(enum) {
    frame: Frame,
    cond: struct { cond: Cond, then: *const K, @"else": *const K },
    value: struct { node: Node.Index, ty: Type, mode: Mode },
    boolean: bool,
    /// The path must be impossible, as the failing path of an `assert` is:
    /// a hole that claims `Empty`, reported at `token`. The facts from
    /// depth `floor` up, when it is given, deny the claim. Provisional name.
    absurd: struct { token: Ast.TokenIndex, claim: []const u8, kind: []const u8, assumed: bool, floor: ?u32 = null },
    /// An iteration of a loop: bind the captures of a `for` loop, then run
    /// the body.
    iteration: *const Loop,
    /// Translate the current statement, whose parts evaluated so far the
    /// `Step` holds, and what follows it.
    step,
    /// The paths of a split.
    split: *const Yield,
    /// The prong `node` of a split: its value, or how it leaves.
    arm: struct { node: Node.Index, to: *const Yield },
    /// Go on after a split with its value.
    yield: struct { value: Value, to: *const Yield },
    /// Go on after a block that ends a prong of a split.
    ended: *const Yield,
    /// `if (x) |capture|`, or `while`: test the optional or error union `x`.
    captured: struct { node: Node.Index, capture: ?Ast.TokenIndex, err: ?Ast.TokenIndex, yes: *const K, no: *const K },
    /// Go on with `k`, where `capture`, if given, names `value`.
    named: struct { capture: ?Capture, value: Value, k: *const K },
    /// Go on with `k`, where `of` has the variant that `names` holds, or none
    /// of those.
    noted: struct { of: Operand, names: []const []const u8, holds: bool, k: *const K },
    /// Leave the function with the error of a `try`.
    failed: *const Frame,
    /// A value of the type that a join expects.
    given: Value,
    /// Go on with code translated once for several paths (`shared`,
    /// `merged`).
    jump: Jump,
    /// Go back from the conditions of a callee's contract to its caller.
    back,
    /// The path that denies a claim must be impossible: a hole, as for
    /// `absurd`, in the code that makes the claim. Provisional name.
    refuted: struct { claimed: *const Claimed, floor: u32 },
    /// Go on with the call that the split is at, whose precondition holds.
    /// Provisional name.
    calling: *const Yield,
    /// Go on after the unfolded call with the value its body returned.
    /// Provisional names.
    returned: struct { call: *const Unfolding, value: Value },
    handed: struct { call: *const Unfolding, value: Value },
    linked: struct { call: *const Unfolding, value: Value },
    /// Return from a visited function with this bool, from the statement
    /// before `rest`. Provisional name.
    decided: struct { value: bool, token: Ast.TokenIndex, node: Node.Index, rest: *const Frame },
    /// Leave the function, whose postcondition holds. Provisional name.
    left: Exit,
};

/// Code translated once for several paths: the function at `level`, which
/// takes the locals `vars` as each path leaves them. Provisional name.
const Jump = struct { level: u32, vars: []const usize = &.{} };

/// What stands for an import of the standard library in a path of names.
/// No name in Zig source starts with `@`, but for a builtin.
const std_import = "@import(\"std\")";

/// How many statements zct translates, each once per path that reaches it,
/// before the paths of a function merge after an `if` or `switch`.
/// Provisional name.
const max_statements = 200;

/// The same for a law or a visited function, and for unfolding another
/// call. Provisional name.
const max_unfolded = 2000;

/// The same before zct ends every path of a function with a construct it
/// cannot read. Provisional name.
const max_partial = 2000;

/// How many prongs of a `switch` go on with the same code before zct
/// translates it once for all of them. Provisional name.
const max_repeats = 4;

const k_step: K = .step;
const k_true: K = .{ .boolean = true };
const k_false: K = .{ .boolean = false };

/// A condition: a Zig expression, a comparison of two integers, or all or
/// any of several, as a prong of a `switch` on an integer tests.
const Cond = union(enum) { expr: Node.Index, compare: Compare, within: Within, all: []const Cond, any: []const Cond, any_bool };

/// `low <= value and value <= high`, as one test, whose failing path knows
/// that one of the two fails. Two tests would translate what follows a
/// failure twice, and so a switch of many ranges exponentially often.
/// Provisional name.
const Within = struct { value: Value, low: Number, high: Number };

/// `decide(a, b)`, with its prongs swapped if `negate`.
const Compare = struct { decide: core.Builtin, a: Value, b: Value, negate: bool = false };

/// How a mismatched type is reported: plainly, or as a `return` at its
/// token.
const Mode = union(enum) { plain, @"return": Ast.TokenIndex };

/// A prong of a `switch` on an enum or union, and which of its variants,
/// and how many, it takes. Provisional name.
const Prong = struct {
    case: Ast.full.SwitchCase,
    variants: []bool,
    count: usize,

    fn takes(p: Prong, variant: usize) bool {
        return p.variants[variant];
    }
};

/// What the prongs of an `if` or `switch` do: run statements and then
/// those of the frame, yield a value of type `ty`, or go on after a split.
const ArmMode = union(enum) { statement: *const Frame, value: struct { ty: Type, mode: Mode }, split: *const Yield };

/// A comparison: known, a decision on integers, or a bool to switch on.
const Comparison = union(enum) {
    known: bool,
    decide: Compare,
    boolean: struct { value: Value, negate: bool, tested: ?struct { of: Operand, name: []const u8 } = null },
    /// Whether `value`, a union, which `node` gives, has the variant `name` active.
    variant: VariantTest,
};

/// A test of a union's active variant, as `u == .a` makes. Provisional name.
const VariantTest = struct { value: Value, node: Node.Index, name: []const u8, negate: bool };

/// An arithmetic operator, of an expression or a compound assignment.
/// Provisional name.
const Op = enum { add, sub, mul, add_wrap, sub_wrap, mul_wrap, add_sat, sub_sat, mul_sat, bit_and, bit_or, bit_xor, div, mod, shl, shr };

fn opOf(tag: Node.Tag) ?Op {
    return switch (tag) {
        .add, .assign_add => .add,
        .sub, .assign_sub => .sub,
        .mul, .assign_mul => .mul,
        .add_wrap, .assign_add_wrap => .add_wrap,
        .sub_wrap, .assign_sub_wrap => .sub_wrap,
        .mul_wrap, .assign_mul_wrap => .mul_wrap,
        .add_sat, .assign_add_sat => .add_sat,
        .sub_sat, .assign_sub_sat => .sub_sat,
        .mul_sat, .assign_mul_sat => .mul_sat,
        .bit_and, .assign_bit_and => .bit_and,
        .bit_or, .assign_bit_or => .bit_or,
        .bit_xor, .assign_bit_xor => .bit_xor,
        .div, .assign_div => .div,
        .mod, .assign_mod => .mod,
        .shl, .assign_shl => .shl,
        .shr, .assign_shr => .shr,
        else => null,
    };
}

/// Whether a node of kind `tag` assigns its right operand to its left one,
/// as `=` and `+=` do.
pub fn isAssignmentNode(tag: Node.Tag) bool {
    return switch (tag) {
        .assign, .assign_add, .assign_sub, .assign_mul, .assign_div, .assign_mod => true,
        .assign_shl, .assign_shl_sat, .assign_shr, .assign_bit_and, .assign_bit_xor, .assign_bit_or => true,
        .assign_add_wrap, .assign_sub_wrap, .assign_mul_wrap, .assign_add_sat, .assign_sub_sat, .assign_mul_sat => true,
        else => false,
    };
}

/// The translation of one function.
pub const Translation = struct {
    file: File,
    c: *Core,
    /// The function's index in `File.functions`, its `fn_decl`, the members
    /// of its container, and its byte range in the file.
    index: u32,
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
    /// The locals that `save` keeps, those of the innermost place last.
    /// Provisional name.
    saved: std.ArrayList(Local) = .empty,
    /// The functions that the body calls, and those of them that are bound,
    /// outermost first.
    callees: std.ArrayList(*Callee) = .empty,
    bound: std.ArrayList(*Callee) = .empty,
    /// How the notes print the calls of each, by its `k`.
    functions: std.AutoHashMapUnmanaged(Number, explain.Function) = .empty,
    /// The types that the generic parameters of the instance being checked
    /// stand for, and the types of the parameters, which `@TypeOf` names.
    /// Searched from the end.
    bindings: std.ArrayList(TypeBinding) = .empty,
    /// The integer constants of the function's container and of the file.
    constants: std.ArrayList(NamedConstant) = .empty,
    /// What each hole claims, by hole number.
    obligations: std.ArrayList(Obligation) = .empty,
    /// The source of each `if` or `switch` that yields a value, by the
    /// `match` terms of its condition, for the notes of `finish`.
    joins: std.AutoHashMapUnmanaged(Term, []const u8) = .empty,
    /// The level of the last call translated, which a `const` whose value it
    /// is gives its name.
    called_at: ?u32 = null,
    /// The type of each expression of the function, and what each of its
    /// calls calls, for its flow. Provisional names.
    types: std.AutoHashMapUnmanaged(Node.Index, Type) = .empty,
    made: std.AutoHashMapUnmanaged(Node.Index, Made) = .empty,
    /// The name of the local whose address `addr(T, k)` is, by `k`, for
    /// the notes.
    addresses: std.AutoHashMapUnmanaged(Number, []const u8) = .empty,
    /// How many statements the translation went through, on all paths.
    translated: usize = 0,
    /// What the code read of values so far on this path, so that reading
    /// the same again gives the same value. Provisional name.
    parts: std.ArrayList(Part) = .empty,
    /// The next number for a memory version or an address: each is used
    /// once. Provisional name.
    fresh: Number = 0,
    /// How many arms of an `if` or `switch` that yields a value, or of an
    /// `orelse`, `catch`, `and` or `or`, the code being translated is in:
    /// what an arm changes in its locals is lost at the join.
    joining: u32 = 0,
    /// The type that the code expects of the call translated next, which a
    /// callee such as `.init` is a function of. Provisional name.
    expected: ?Type = null,
    /// The locals whose addresses an arm of a join took, until the
    /// outermost join ends.
    escapes: std.ArrayList(Escape) = .empty,
    /// The tokens of the loop whose writes are being looked for: a name
    /// declared among them is not yet a local, though an earlier local may
    /// have the same name. Provisional name.
    ahead: ?[2]Ast.TokenIndex = null,
    /// How many writes to memory the translation has seen: an arm that
    /// writes changes it. Provisional name.
    writes: u32 = 0,
    contract: Contract = .{},
    params: []const Local = &.{},
    /// The function's `decreases`, if it has one.
    measure: ?Expr = null,
    /// Whether an unsupported construct ends the translation without an
    /// error, as one in a callee's contract does.
    quiet: bool = false,
    /// How many calls the body has made, which numbers the next one.
    calls: u32 = 0,
    /// The file's tree, and the tree of the statement being translated,
    /// which is a ghost block's in ghost code.
    real: *const Source = undefined,
    source: *const Source = undefined,
    /// The std table's tree, where the types of its functions are found.
    table_source: *const Source = undefined,
    /// Each unit's tree, where the types of its functions are found, by
    /// unit. Provisional name.
    unit_sources: std.AutoHashMapUnmanaged(u32, *const Source) = .empty,
    /// How many loops the code being translated is in.
    loops: u32 = 0,
    /// The declarations whose types are being found, innermost last.
    resolving: std.ArrayList(Declared) = .empty,
    /// The constants of the standard library that zct made a number for,
    /// each with the address it is read through, and those that are the
    /// length of an array type of the file, once code reads one.
    library_numbers: std.ArrayList(struct { of: LibraryConstant, k: Number }) = .empty,
    library_lengths: ?[]const LibraryConstant = null,
    /// How many functions that return a type are being read, each for the
    /// type the one before returns. Provisional name.
    returning: u32 = 0,
    /// The types with a name of their own in the core that the translation
    /// has met.
    named_types: std.ArrayList(NamedType) = .empty,
    /// The statement being translated. Provisional name.
    step: Step = .{ .s = undefined, .rest = undefined },
    kind: totality.Kind = .code,
    /// The unit being checked, whatever unit a visit is in.
    root: u32,
    /// The locals from here up are those of the function being visited, but
    /// for memory, which has no function. Provisional name.
    base: usize = 0,
    visit: ?*const Visit = null,
    /// The lines of the function's own postcondition that are no
    /// propositions. Provisional name.
    unstated_post: []const Ensures = &.{},
    /// How deep the code was that an `Unsupported` came from, if it came
    /// from the code after a visit rather than from one. Provisional name.
    failed: u32 = std.math.maxInt(u32),
    /// The calls that this path unfolded. Provisional name.
    unfoldings: std.ArrayList(Unfolded) = .empty,
    /// What `error.Split` splits the current statement at.
    split: Split = undefined,
    /// Whether a struct of the run's files has a rule: without one, zct
    /// spends no time on them. Provisional name.
    ruled: bool = false,
    /// The values whose rules may not hold now, by their source: those that
    /// the next statement changes too, or that a call changed. While there
    /// is one, zct relies on no rule, since any pointer may lead to it.
    /// Provisional name.
    open: []const []const u8 = &.{},
    /// Whether zct relies on no rule for another reason. Provisional name.
    bare: bool = false,
    /// Whether propositions use what the code read of a value (`parts`), as
    /// those of a rule do.
    reading: bool = false,
    /// What a destructuring assigns after the current item: each target and
    /// its value.
    following: []const [2]Node.Index = &.{},
    /// Whether a path ended at code zct cannot read, so that the translation
    /// has not all of the function. Provisional name.
    partial: bool = false,
    /// Whether it says that it left more paths out (`enough`). Provisional
    /// name.
    shortened: bool = false,

    /// `Unsupported` means the error is reported and the path ends
    /// (`Point.end`), or the translation where it follows no path.
    /// `Split` means that the current statement goes on once for each path
    /// of `split` (`guard`).
    const Error = Allocator.Error || error{ Unsupported, Split };

    /// Reads what each translation needs of the file.
    fn begin(t: *Translation) Error!void {
        const file_source = try t.c.arena.create(Source);
        file_source.* = .{ .tree = t.file.tree, .base = 0, .ghost = false, .unit = t.file.index };
        t.real = file_source;
        try t.unit_sources.put(t.c.arena, t.file.index, file_source);
        t.source = file_source;
        // Until the first statement, an error is about the function.
        t.step.s = .{ .node = t.node, .source = file_source };
        const table_source = try t.c.arena.create(Source);
        table_source.* = .{ .tree = t.file.table.tree, .base = 0, .ghost = false, .unit = Table.std_unit };
        t.table_source = table_source;
        for (t.file.units.list.items) |unit_| t.ruled = t.ruled or unit_.rules.len > 0;
        try t.scanConstants();
    }

    fn run(t: *Translation) Error!void {
        const tree = t.file.tree;
        try t.begin();
        var proto_buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&proto_buffer, t.node).?;
        t.fn_token = proto.ast.fn_token;
        t.contract = try t.file.contract(t.c.arena, t.node);
        const body = tree.nodeData(t.node).node_and_node[1];
        var params = proto.iterate(&tree);
        while (params.next()) |param| try t.parameter(param);
        t.params = try t.c.arena.dupe(Local, t.locals.items);
        try t.functionMeasure();
        // The body assumes the precondition. An `assert` whose condition
        // the translation cannot state is assumed where it runs instead.
        var code: std.ArrayList(Statement) = .empty;
        var guesses: std.ArrayList(Statement) = .empty;
        for (t.contract.pre) |e| {
            if (e.guess) {
                const source = try t.c.arena.create(Source);
                source.* = .{ .tree = e.tree, .base = e.base, .ghost = false, .unit = e.unit };
                try guesses.append(t.c.arena, .{ .node = e.node, .source = source, .role = .guess });
                continue;
            }
            const real = e.tree.source.ptr == tree.source.ptr;
            try t.fieldFacts(e, t.params, .lambda);
            t.quiet = true;
            const p = t.proposition(e, t.params, t.depth());
            t.quiet = false;
            _ = try t.bind(.lambda, .zero, "_", p catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Split => unreachable,
                error.Unsupported => {
                    if (!real) try code.append(t.c.arena, .{ .node = e.node, .source = try t.conditionSource(e), .role = .holds });
                    continue;
                },
            });
        }
        t.return_type = try t.returnType(proto);
        t.return_motive = try t.coreType(t.return_type);
        const post = t.contract.post;
        t.contract.post, t.unstated_post = try t.statedPost(post, t.return_type, t.params);
        const before = code.items.len + t.contract.asserts.len;
        try code.appendSlice(t.c.arena, try t.statements(body));
        if (guesses.items.len > 0) try code.insertSlice(t.c.arena, before, guesses.items);
        const term = try t.sequence(.{ .statements = code.items, .next = null });
        try t.finish(term);
    }

    /// Reads the function's `decreases`, if it has one, and checks that
    /// the translation can state it on the parameters. Each recursive call
    /// claims it (`recursionMeasure`).
    fn functionMeasure(t: *Translation) Error!void {
        const first = t.file.tree.firstToken(t.node);
        for (t.file.blocks) |block| {
            if (block.token != first or block.word != .decreases) continue;
            // A malformed block keeps the function from being translated.
            const e = block.text orelse continue;
            if (t.measure != null) {
                return t.refuse(wordOffset(t.file.tree.source, block.start), "unsupported construct: a second 'decreases'", .{}, false);
            }
            t.measure = .{ .tree = e.tree, .base = e.base, .node = e.node, .unit = t.file.index };
        }
        const m = t.measure orelse return;
        const a = try t.atom(m, t.params, t.depth());
        if (a.float != null) return t.unsupportedIn(m, m.tree.firstToken(m.node), "'decreases' of a float", .{});
    }

    /// Names each integer constant of the function's container and of the
    /// file, which Zig knows at compile time: by its value, if `constant`
    /// gives it one, or else by a binder, followed by two erased ones whose types
    /// are its type's bounds.
    fn scanConstants(t: *Translation) Allocator.Error!void {
        const tree = t.file.tree;
        for ([_][]const Node.Index{ t.container, tree.rootDecls() }) |members| {
            for (members) |member| {
                const decl = tree.fullVarDecl(member) orelse continue;
                if (tree.tokenTag(decl.ast.mut_token) != .keyword_const) continue;
                const name = tree.tokenSlice(decl.ast.mut_token + 1);
                if (t.findConstant(name) != null) continue;
                const init = decl.ast.init_node.unwrap() orelse continue;
                if (try t.constant(init)) |x| {
                    const value = if (decl.ast.type_node.unwrap()) |type_node| x.as(try t.typeOf(type_node)) orelse continue else x;
                    try t.constants.append(t.c.arena, .{ .name = name, .decl = member, .value = value.typed() });
                    continue;
                }
                const ty = try t.typeOf(decl.ast.type_node.unwrap() orelse continue);
                if (ty != .int) continue;
                const x: Operand = .{ .level = try t.bind(.lambda, .many, name, try t.c.builtin(.Int)) };
                try t.constants.append(t.c.arena, .{ .name = name, .decl = member, .value = .{ .operand = x, .ty = ty } });
                _ = try t.bind(.lambda, .zero, "_", try t.call(.le, &.{ try t.c.int(ty.int.min), try t.ref(x) }));
                _ = try t.bind(.lambda, .zero, "_", try t.call(.le, &.{ try t.ref(x), try t.c.int(ty.int.max) }));
            }
        }
    }

    /// The integer constant called `name` that the code sees, if it is one of
    /// those in scope of the function being checked.
    fn findConstant(t: *Translation, name: []const u8) ?Value {
        for (t.constants.items) |c| {
            if (!std.mem.eql(u8, c.name, name)) continue;
            if (t.visit != null) {
                const d = t.declaredIn(t.file.index, name, t.start) orelse return null;
                if (d.unit != t.root or d.decl != c.decl) continue;
            }
            return c.value;
        }
        return null;
    }

    /// The type of the function `f` under the binders in scope: a pi for each
    /// leading argument, erased, and for each parameter, into a `Subset` of
    /// the return type by its range and its postcondition. The leading
    /// arguments of a function whose result depends on its arguments and
    /// on memory only are the versions of that memory, so equal calls are
    /// equal terms. Any other's is a number that makes two calls two
    /// values.
    fn calleeType(t: *Translation, f: *const Callee) Error!Term {
        const base = t.depth() + f.leading();
        const scope = try t.c.arena.alloc(Local, f.params.len);
        for (f.names, f.params, scope, 0..) |name, ty, *local, i| {
            local.* = .{ .name = name, .value = .{ .operand = .{ .level = base + @as(u32, @intCast(i)) }, .ty = ty }, .mutable = false };
        }
        const at = base + @as(u32, @intCast(f.params.len));
        // The postcondition of an `E!T` or `?T` function is about the
        // success value or the payload, so callers get it where they unwrap
        // the call. It is translated here to find whether zct supports it.
        const post = f.contract.post;
        var ty = if (f.ret == .error_union or f.ret == .optional) ty: {
            _ = try t.resultPredicate(ensuredType(f.ret), post, scope, at);
            break :ty try t.coreType(f.ret);
        } else if (try t.resultPredicate(f.ret, post, scope, at)) |p|
            try t.call(.Subset, &.{ try t.coreType(f.ret), p })
        else
            try t.coreType(f.ret);
        var i = f.params.len;
        while (i > 0) {
            i -= 1;
            ty = try t.c.pi(.many, f.names[i], try t.coreType(f.params[i]), ty);
        }
        for (0..f.leading()) |_| ty = try t.c.pi(.zero, "_", try t.c.builtin(.Int), ty);
        return ty;
    }

    /// The level of the function `f`, bound where a path first calls it:
    /// `load(F, addr(F, k), 0)`, a value of its type `F` that zct knows
    /// nothing else about, the same one wherever it is bound.
    fn functionLevel(t: *Translation, f: *Callee) Error!u32 {
        if (f.level) |level| return level;
        const ty = try t.calleeType(f);
        const p = try t.call(.addr, &.{ ty, try t.c.int(f.k) });
        f.level = try t.bind(.let, .many, "_", try t.call(.load, &.{ ty, p, try t.c.int(0) }));
        try t.bound.append(t.c.arena, f);
        return f.level.?;
    }

    /// The type of what `|r|` names in the postcondition of a function that
    /// returns a `ret`, as a capture of `if` or `while` unwraps it.
    fn ensuredType(ret: Type) Type {
        return switch (ret) {
            .error_union => |e| ensuredType(e.payload.*),
            .optional => |o| o.child.*,
            else => ret,
        };
    }

    /// The property of a function's result `r` of type `ty`, as a lambda
    /// under `at` binders: the range of `ty` and each line of `post`, whose
    /// other names are those of `scope`. Null if there is none.
    fn resultPredicate(t: *Translation, ty: Type, post: []const Ensures, scope: []const Local, at: u32) Error!?Term {
        var fields: std.ArrayList(core.Field) = .empty;
        if (try t.rangeFields(ty, try t.c.variable(0))) |range| try fields.appendSlice(t.c.arena, &range);
        for (post, 0..) |e, i| {
            const inner = try t.withCapture(scope, e.capture, .{ .operand = .{ .level = at }, .ty = ty });
            try fields.append(t.c.arena, .{
                .name = try std.fmt.allocPrint(t.c.arena, "ensures{d}", .{i}),
                .term = try t.proposition(e.expr, inner, at + 1),
            });
        }
        if (fields.items.len == 0) return null;
        return try t.c.lambda("r", try t.c.recordType(fields.items));
    }

    /// `scope` and, if there is a capture, `capture` naming `value`.
    fn withCapture(t: *Translation, scope: []const Local, capture: ?[]const u8, value: Value) Allocator.Error![]const Local {
        const name = capture orelse return scope;
        const inner = try t.c.arena.alloc(Local, scope.len + 1);
        @memcpy(inner[0..scope.len], scope);
        inner[scope.len] = .{ .name = name, .value = value, .mutable = false };
        return inner;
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

    /// The tree of the unit `u`, or the std table's.
    pub fn sourceOf(t: *Translation, u: u32) Allocator.Error!*const Source {
        if (u == Table.std_unit) return t.table_source;
        const entry = try t.unit_sources.getOrPut(t.c.arena, u);
        if (!entry.found_existing) {
            const source = try t.c.arena.create(Source);
            source.* = .{ .tree = t.file.unitAt(u).tree, .base = 0, .ghost = false, .unit = u };
            entry.value_ptr.* = source;
        }
        return entry.value_ptr.*;
    }

    /// The declaration that the name `token` of the code being translated
    /// refers to: a member of one of the containers around it. Zig rejects
    /// a name that two of them declare, and a local that shadows one.
    fn declaredAt(t: *Translation, token: Ast.TokenIndex) Allocator.Error!?Declared {
        const u = t.source.unit;
        if (u == Table.std_unit) return null;
        var d = t.declaredIn(u, totality.plainName(t.source.tree.tokenSlice(token)), t.offset(token)) orelse return null;
        d.args = try t.outerTypes(t.containerAt(u, d.container));
        return d;
    }

    /// The declaration that `name` refers to at the byte `at` of the file
    /// of the unit `u`, without the types that type parameters stand for.
    fn declaredIn(t: *Translation, u: u32, name: []const u8, at: usize) ?Declared {
        const tree = t.file.unitAt(u).tree;
        for (t.file.unitAt(u).containers) |container| {
            if (!encloses(tree, container.node, at)) continue;
            const decl = container.members.get(name) orelse continue;
            return .{ .unit = u, .container = container.node, .decl = decl };
        }
        return null;
    }

    /// The members of the innermost container around the contract
    /// expression `e`.
    fn membersAround(t: *Translation, e: Expr) Allocator.Error![]const Node.Index {
        if (e.unit == Table.std_unit) return &.{};
        const home = t.file.unitAt(e.unit);
        const at = e.offset(e.tree.firstToken(e.node));
        var innermost: Node.Index = .root;
        for (home.containers) |container| {
            if (encloses(home.tree, container.node, at) and (innermost == .root or home.tree.firstToken(container.node) > home.tree.firstToken(innermost))) innermost = container.node;
        }
        var buffer: [2]Node.Index = undefined;
        return t.c.arena.dupe(Node.Index, home.tree.fullContainerDecl(&buffer, innermost).?.ast.members);
    }

    /// The types that the type parameters of the functions around
    /// `container` stand for in the code being translated.
    fn outerTypes(t: *Translation, container: ContainerDecl) Allocator.Error![]const TypeBinding {
        var own: std.ArrayList(TypeBinding) = .empty;
        for (container.outer orelse return &.{}) |name| {
            try own.append(t.c.arena, .{ .name = name, .ty = t.binding(name, .type) orelse continue, .kind = .type });
        }
        return own.items;
    }

    /// The container `node` of the unit `u`.
    fn containerAt(t: *Translation, u: u32, node: Node.Index) ContainerDecl {
        if (u != Table.std_unit) for (t.file.unitAt(u).containers) |container| if (container.node == node) return container;
        return .{ .node = node };
    }

    /// The type that `@This()` at `token` of the code being translated
    /// names: the innermost container around it.
    fn thisType(t: *Translation, token: Ast.TokenIndex) Allocator.Error!?Type {
        const u = t.source.unit;
        if (u == Table.std_unit) return null;
        const at = t.offset(token);
        const tree = t.file.unitAt(u).tree;
        var innermost: Node.Index = .root;
        for (t.file.unitAt(u).containers) |container| {
            if (encloses(tree, container.node, at) and (innermost == .root or tree.firstToken(container.node) > tree.firstToken(innermost))) innermost = container.node;
        }
        return t.containerType("@This()", innermost);
    }

    /// The type that the member `d` of a container, a `const` whose value
    /// is a type, stands for: the container it declares, or the type it is
    /// an alias of. One that zct cannot read is unknown by its declaration.
    /// Null for one that is plainly a value.
    fn declaredType(t: *Translation, d: Declared) Allocator.Error!?Type {
        const source = try t.sourceOf(d.unit);
        const tree = source.tree;
        const decl = tree.fullVarDecl(d.decl) orelse return null;
        if (tree.tokenTag(decl.ast.mut_token) != .keyword_const) return null;
        const init = decl.ast.init_node.unwrap() orelse return null;
        for (t.resolving.items) |r| if (r.unit == d.unit and r.decl == d.decl) return null;
        try t.resolving.append(t.c.arena, d);
        defer _ = t.resolving.pop();
        const saved_source = t.source;
        const saved_bindings = t.bindings;
        defer {
            t.source = saved_source;
            t.bindings = saved_bindings;
        }
        t.source = source;
        // Only a container in the body of a generic function sees its
        // parameters.
        if (t.containerAt(d.unit, d.container).outer == null) t.bindings = .empty;
        if (decl.ast.type_node.unwrap()) |type_node| if (!isType(tree, type_node)) return null;
        if (try t.constant(init) != null or try t.literalType(init) != null) return null;
        const name = tree.tokenSlice(decl.ast.mut_token + 1);
        var buffer: [2]Node.Index = undefined;
        const ty = if (tree.fullContainerDecl(&buffer, init) != null) try t.containerType(name, init) else try t.readType(init);
        return ty orelse .{ .unknown = .{ .name = name, .unit = d.unit, .node = d.decl } };
    }

    /// The type that the container `init` of the code being translated,
    /// declared as `name`, stands for. Null for an untagged, packed or
    /// extern union, an enum with a `_` variant, a tuple and an opaque.
    fn containerType(t: *Translation, name: []const u8, init: Node.Index) Allocator.Error!?Type {
        const tree = t.source.tree;
        const args = try t.outerTypes(t.containerAt(t.source.unit, init));
        if (t.file.libraryFile(t.source.unit)) |file| for (Table.twins) |twin| {
            if (!std.mem.eql(u8, twin.file, file) or init != twinNode(tree, twin)) continue;
            if (twin.function == null) return try t.stdType(twin.path);
            if (args.len != 1) return null;
            const table = t.file.table;
            const decl = table.declaration(try t.namesUnderStd(twin.path)).?;
            const path = try std.fmt.allocPrint(t.file.arena, "{s}({s})", .{ twin.path, try typeText(t.file.arena, args[0].ty) });
            return t.tableStruct(path, args, returnedLast(table.tree, decl).?);
        };
        const c: Type.Container = .{ .name = name, .unit = t.source.unit, .node = init, .args = args };
        var buffer: [2]Node.Index = undefined;
        const container = tree.fullContainerDecl(&buffer, init) orelse return null;
        const keyword = if (init == .root) .keyword_struct else tree.tokenTag(container.ast.main_token);
        for (container.ast.members) |m| {
            const field = tree.fullContainerField(m) orelse continue;
            if (keyword == .keyword_struct and field.ast.tuple_like) return null;
            if (keyword == .keyword_enum and std.mem.eql(u8, tree.tokenSlice(field.ast.main_token), "_")) return null;
        }
        return switch (keyword) {
            .keyword_struct => .{ .structure = c },
            .keyword_enum => .{ .enumeration = c },
            .keyword_union => if (container.layout_token != null or (container.ast.enum_token == null and container.ast.arg == .none)) null else .{ .tagged_union = c },
            else => null,
        };
    }

    /// The type at `path`, such as `std.mem.Allocator`: the std table's, if
    /// it has one, or else what the standard library declares there. One
    /// that zct cannot read is unknown by its path.
    fn stdType(t: *Translation, path: []const u8) Allocator.Error!Type {
        const unknown: Type = .{ .unknown = .{ .name = path, .unit = Table.std_unit } };
        const table = t.file.table;
        if (table.declaration(try t.namesUnderStd(path))) |node| {
            const decl = table.tree.fullVarDecl(node) orelse return unknown;
            const init = decl.ast.init_node.unwrap() orelse return unknown;
            if (table.tree.nodeTag(init) == .error_set_decl) return .{ .error_set = .{ .name = path } };
            return try t.tableStruct(path, &.{}, init) orelse unknown;
        }
        const ty = try t.declaredType(try t.libraryMember(path) orelse return unknown) orelse return unknown;
        // Named by its path, it can be told from others of its name.
        return if (ty == .unknown and ty.unknown.unit != Table.std_unit) .{ .unknown = .{ .name = path, .unit = ty.unknown.unit, .node = ty.unknown.node } } else ty;
    }

    /// The declaration at `path`, such as `std.mem.startsWith`, in the
    /// source of the standard library, if zct can read it. Provisional name.
    fn libraryMember(t: *Translation, path: []const u8) Allocator.Error!?Declared {
        const names = try t.namesUnderStd(path);
        if (names.len == 0) return null;
        var c: Type.Container = .{ .name = "std", .unit = try t.file.units.open("std.zig") orelse return null, .node = .root };
        for (names[0 .. names.len - 1]) |name| {
            c = switch (try t.declaredType(try t.memberOf(c, name) orelse return null) orelse return null) {
                .structure, .enumeration, .tagged_union => |inner| inner,
                else => return null,
            };
            if (c.table()) c = try t.twinOf(c) orelse return null;
        }
        const decl = try t.memberNode(c.unit, c.node, names[names.len - 1]) orelse return null;
        return .{ .unit = c.unit, .container = c.node, .decl = decl, .args = c.args };
    }

    /// The container `c` of the std table as the standard library declares
    /// it, if zct can read it. Provisional name.
    fn twinOf(t: *Translation, c: Type.Container) Allocator.Error!?Type.Container {
        for (Table.twins) |twin| {
            if (!std.mem.startsWith(u8, c.name, twin.path)) continue;
            if (c.name.len > twin.path.len and c.name[twin.path.len] != '(') continue;
            const u = try t.file.units.open(twin.file) orelse return null;
            return .{ .name = c.name, .unit = u, .node = twinNode(t.file.unitAt(u).tree, twin) orelse return null, .args = c.args };
        }
        return null;
    }

    /// The names of `path` after `std`.
    fn namesUnderStd(t: *Translation, path: []const u8) Allocator.Error![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, path, '.');
        _ = it.next();
        while (it.next()) |name| try names.append(t.c.arena, name);
        return names.items;
    }

    /// The struct `init` of the std table, called `name`, where `args` binds
    /// the type parameters of the function that returns it.
    fn tableStruct(t: *Translation, name: []const u8, args: []const TypeBinding, init: Node.Index) Allocator.Error!?Type {
        const tree = t.file.table.tree;
        var buffer: [2]Node.Index = undefined;
        const container = tree.fullContainerDecl(&buffer, init) orelse return null;
        if (tree.tokenTag(container.ast.main_token) != .keyword_struct) return null;
        return .{ .structure = .{ .name = name, .unit = Table.std_unit, .node = init, .args = args } };
    }

    /// The function that `node` names, such as `std.ArrayList` or `List`,
    /// through aliases: its path from `std`, or its declaration. Null for
    /// a method, whose name starts with a value. Provisional name.
    fn functionNamed(t: *Translation, node: Node.Index) Allocator.Error!?Named {
        const tree = t.source.tree;
        if (t.source.unit == Table.std_unit) return .{ .std = try std.fmt.allocPrint(t.file.arena, "std.{s}", .{t.text(node)}) };
        switch (tree.nodeTag(node)) {
            .identifier => return t.followed(try t.declaredAt(tree.nodeMainToken(node)) orelse return null),
            .field_access => {
                const lhs, const token = tree.nodeData(node).node_and_token;
                const name = tree.tokenSlice(token);
                switch (try t.readType(lhs) orelse return null) {
                    .structure, .enumeration, .tagged_union => |c| return t.followed(try t.memberOf(c, name) orelse return null),
                    .unknown => |u| return if (try t.unreadContainer(u)) |c| t.followed(try t.memberOf(c, name) orelse return null) else if (u.unit == Table.std_unit) .{ .std = try std.fmt.allocPrint(t.file.arena, "{s}.{s}", .{ u.name, name }) } else null,
                    else => return null,
                }
            },
            else => return null,
        }
    }

    /// The container that declares the type `u`, if zct found it: one whose
    /// values zct cannot read, such as an enum with a `_` variant, may still
    /// declare functions. Provisional name.
    pub fn unreadContainer(t: *Translation, u: Type.Unknown) Allocator.Error!?Type.Container {
        const node = u.node orelse return null;
        const tree = (try t.sourceOf(u.unit)).tree;
        const decl = tree.fullVarDecl(node) orelse return null;
        const init = decl.ast.init_node.unwrap() orelse return null;
        var buffer: [2]Node.Index = undefined;
        if (tree.fullContainerDecl(&buffer, init) == null) return null;
        return .{ .name = u.name, .unit = u.unit, .node = init };
    }

    /// The function that the member `found` of a container is, or that it is
    /// an alias of, as `functionNamed` gives it.
    pub fn followed(t: *Translation, found: Declared) Allocator.Error!?Named {
        const source = try t.sourceOf(found.unit);
        var buffer: [1]Node.Index = undefined;
        if (source.tree.fullFnProto(&buffer, found.decl) != null) return .{ .declared = found };
        const decl = source.tree.fullVarDecl(found.decl) orelse return null;
        const init = decl.ast.init_node.unwrap() orelse return null;
        for (t.resolving.items) |r| if (r.unit == found.unit and r.decl == found.decl) return null;
        try t.resolving.append(t.c.arena, found);
        defer _ = t.resolving.pop();
        const saved = t.source;
        t.source = source;
        defer t.source = saved;
        return t.functionNamed(init);
    }

    /// The member of the container `node` of the unit `u` that declares
    /// `name`, if one does.
    fn memberNode(t: *Translation, u: u32, node: Node.Index, name: []const u8) Allocator.Error!?Node.Index {
        if (u == Table.std_unit) return memberIn(t.file.table.tree, node, name);
        for (t.file.unitAt(u).containers) |container| if (container.node == node) return container.members.get(name);
        return null;
    }

    /// The member called `name` of the container `c`: the std table's, if
    /// it has one, or else the standard library's.
    pub fn memberOf(t: *Translation, c: Type.Container, name: []const u8) Allocator.Error!?Declared {
        const decl = try t.memberNode(c.unit, c.node, name) orelse {
            if (!c.table()) return null;
            if (try t.twinOf(c)) |twin| return t.memberOf(twin, name);
            return if (c.args.len > 0) null else t.libraryMember(try std.fmt.allocPrint(t.c.arena, "{s}.{s}", .{ c.name, name }));
        };
        return .{ .unit = c.unit, .container = c.node, .decl = decl, .args = c.args };
    }

    /// The struct, enum or union that the function `decl`, in the tree of
    /// `source`, returns for the type arguments `args`, such as
    /// `ArrayList(u32)`: its body ends in `return struct { ... };`, or in
    /// the return of another type, and returns nowhere else. Null for any
    /// other function. zct makes nothing of a `comptime` parameter that is
    /// not a type, so types that differ only there are one to it.
    fn returnedType(t: *Translation, source: *const Source, decl: Node.Index, base: []const u8, args: []const Node.Index) Allocator.Error!?Type {
        const tree = source.tree;
        if (tree.nodeTag(decl) != .fn_decl) return null;
        var buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, decl).?;
        if (!isType(tree, proto.ast.return_type.unwrap() orelse return null)) return null;
        var bindings: std.ArrayList(TypeBinding) = .empty;
        var it = proto.iterate(&tree);
        var count: usize = 0;
        while (it.next()) |param| : (count += 1) {
            if (count == args.len) return null;
            if (typeParameter(tree, param)) try bindings.append(t.c.arena, .{ .name = tree.tokenSlice(param.name_token.?), .ty = try t.typeOf(args[count]), .kind = .type });
        }
        if (count != args.len) return null;
        const init = returnedLast(tree, decl) orelse return null;
        for (tree.firstToken(tree.nodeData(decl).node_and_node[1])..tree.firstToken(init) - 1) |token| {
            if (tree.tokenTag(@intCast(token)) == .keyword_return) return null;
        }
        const name = try t.callText(base, args);
        if (source.unit == Table.std_unit) return t.tableStruct(name, bindings.items, init);
        const saved_source = t.source;
        const saved_bindings = t.bindings;
        defer {
            t.source = saved_source;
            t.bindings = saved_bindings;
        }
        t.source = source;
        t.bindings = bindings;
        var container_buffer: [2]Node.Index = undefined;
        if (tree.fullContainerDecl(&container_buffer, init) != null) return t.containerType(name, init);
        // The function may return what itself does for other arguments.
        if (t.returning == 8) return null;
        t.returning += 1;
        defer t.returning -= 1;
        return t.readType(init);
    }

    /// How Zig spells the call of `base` with the type arguments `args`.
    fn callText(t: *Translation, base: []const u8, args: []const Node.Index) Allocator.Error![]const u8 {
        const texts = try t.c.arena.alloc([]const u8, args.len);
        for (args, texts) |arg, *text_| text_.* = try typeText(t.file.arena, try t.typeOf(arg));
        return std.fmt.allocPrint(t.file.arena, "{s}({s})", .{ base, try std.mem.join(t.c.arena, ", ", texts) });
    }

    /// The type that the type expression `node` names. One zct cannot read
    /// is unknown by its source.
    pub fn typeOf(t: *Translation, node: Node.Index) Allocator.Error!Type {
        return try t.readType(node) orelse
            .{ .unknown = .{ .name = try collapsed(t.file.arena, t.text(node)), .unit = t.source.unit } };
    }

    /// The type that the type expression `node` names, or null if zct
    /// cannot read it. The parts of a type it can read may be unknown.
    pub fn readType(t: *Translation, node: Node.Index) Allocator.Error!?Type {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (t.binding(name, .type)) |ty| return ty;
                if (Int.named(name)) |int| return .{ .int = int };
                if (std.mem.eql(u8, name, "bool")) return .bool;
                if (std.mem.eql(u8, name, "void")) return .void;
                if (std.mem.eql(u8, name, "f32")) return .{ .float = .{ .name = name, .bits = 32 } };
                if (std.mem.eql(u8, name, "f64")) return .{ .float = .{ .name = name, .bits = 64 } };
                if (std.mem.eql(u8, name, "anyerror")) return .{ .error_set = .{ .name = name } };
                if (t.source.unit == Table.std_unit) return try t.stdType(try std.fmt.allocPrint(t.file.arena, "std.{s}", .{name}));
                return t.declaredType(try t.declaredAt(tree.nodeMainToken(node)) orelse return null);
            },
            // A type of a container, such as `core.Value` or
            // `std.mem.Allocator`, which the table itself calls
            // `mem.Allocator`.
            .field_access => {
                if (t.source.unit == Table.std_unit) return try t.stdType(try std.fmt.allocPrint(t.file.arena, "std.{s}", .{t.text(node)}));
                const lhs, const token = tree.nodeData(node).node_and_token;
                const name = tree.tokenSlice(token);
                return switch (try t.readType(lhs) orelse return null) {
                    .structure, .enumeration, .tagged_union => |c| {
                        if (c.table() and c.args.len == 0) return try t.stdType(try std.fmt.allocPrint(t.file.arena, "{s}.{s}", .{ c.name, name }));
                        const saved = t.bindings;
                        defer t.bindings = saved;
                        t.bindings = .empty;
                        try t.bindings.appendSlice(t.c.arena, c.args);
                        return t.declaredType(try t.memberOf(c, name) orelse return null);
                    },
                    .unknown => |u| if (u.unit == Table.std_unit)
                        try t.stdType(try std.fmt.allocPrint(t.file.arena, "{s}.{s}", .{ u.name, name }))
                    else
                        t.declaredType(try t.memberOf(try t.unreadContainer(u) orelse return null, name) orelse return null),
                    else => null,
                };
            },
            // `std.ArrayList(u32)`, a struct that a function returns.
            .call_one, .call_one_comma, .call, .call_comma => {
                var buffer: [1]Node.Index = undefined;
                const full = tree.fullCall(&buffer, node).?;
                switch (try t.functionNamed(full.ast.fn_expr) orelse return null) {
                    .std => |path| {
                        if (t.file.table.declaration(try t.namesUnderStd(path))) |decl| {
                            if (try t.returnedType(t.table_source, decl, path, full.ast.params)) |ty| return ty;
                        } else if (try t.libraryMember(path)) |found| if (try t.followed(found)) |f| if (f == .declared) {
                            if (try t.returnedType(try t.sourceOf(f.declared.unit), f.declared.decl, path, full.ast.params)) |ty| return ty;
                        };
                        return .{ .unknown = .{ .name = try t.callText(path, full.ast.params), .unit = Table.std_unit } };
                    },
                    .declared => |d| return t.returnedType(try t.sourceOf(d.unit), d.decl, t.text(full.ast.fn_expr), full.ast.params),
                }
            },
            .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range => {
                const ptr = tree.fullPtrType(node).?;
                if (ptr.ast.bit_range_start != .none or ptr.ast.addrspace_node != .none or
                    ptr.allowzero_token != null or ptr.volatile_token != null) return null;
                if (ptr.size != .slice and ptr.size != .one) return null;
                const elem = try t.typePointer(try t.typeOf(ptr.ast.child_type));
                const mutable = ptr.const_token == null;
                return if (ptr.size == .slice)
                    .{ .slice = .{ .name = t.text(node), .elem = elem, .mutable = mutable } }
                else
                    .{ .pointer = .{ .name = t.text(node), .child = elem, .mutable = mutable } };
            },
            .array_type, .array_type_sentinel => {
                const array = tree.fullArrayType(node).?;
                var named: ?LibraryConstant = null;
                const len = if (try t.constantInteger(array.ast.elem_count)) |n| std.math.cast(u64, n) orelse return null else len: {
                    named = try t.libraryConstant(array.ast.elem_count) orelse return null;
                    break :len 0;
                };
                return .{ .array = .{ .name = t.text(node), .len = len, .named = named, .elem = try t.typePointer(try t.typeOf(array.ast.elem_type)) } };
            },
            .optional_type => return .{ .optional = .{ .name = t.text(node), .child = try t.typePointer(try t.typeOf(tree.nodeData(node).node)) } },
            .error_union => return .{ .error_union = .{ .name = t.text(node), .payload = try t.typePointer(try t.typeOf(tree.nodeData(node).node_and_node[1])) } },
            .error_set_decl, .merge_error_sets => return .{ .error_set = .{ .name = t.text(node) } },
            .builtin_call_two, .builtin_call_two_comma => {
                if (isThis(tree, node)) return t.thisType(tree.nodeMainToken(node));
                if (importArgument(tree, node)) |import_name| {
                    if (t.source.unit == Table.std_unit) return null;
                    const u = switch (try t.file.imported(t.source.unit, import_name) orelse return null) {
                        .std => return .{ .unknown = .{ .name = "std", .unit = Table.std_unit } },
                        .unit => |u| u,
                    };
                    const saved = t.source;
                    defer t.source = saved;
                    t.source = try t.sourceOf(u);
                    return t.containerType(std.fs.path.stem(import_name), .root);
                }
                // `@TypeOf(x)`, for a parameter `x`.
                if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@TypeOf")) return null;
                var buffer: [2]Node.Index = undefined;
                const params = tree.builtinCallParams(&buffer, node).?;
                if (params.len != 1 or tree.nodeTag(params[0]) != .identifier) return null;
                return t.binding(tree.tokenSlice(tree.nodeMainToken(params[0])), .value);
            },
            else => {
                var buffer: [2]Node.Index = undefined;
                if (tree.fullContainerDecl(&buffer, node) == null) return null;
                return t.containerType(try collapsed(t.file.arena, t.text(node)), node);
            },
        }
    }

    /// The value of `node`, code of the source being translated, if it is
    /// an integer that zct works out as Zig does at compile time: a
    /// literal, a `const` of a container by name, the `len` of one that is
    /// an array, `std.math.maxInt(T)` or `minInt(T)`, `@as`, or operators on
    /// these. Null for any other.
    fn constant(t: *Translation, node: Node.Index) Allocator.Error!?Constant {
        const tree = t.source.tree;
        const data = tree.nodeData(node);
        switch (tree.nodeTag(node)) {
            .number_literal, .char_literal => return .{ .value = literalValue(tree, node) orelse return null },
            .grouped_expression => return t.constant(data.node_and_token[0]),
            .identifier => return t.constantAt(try t.declaredAt(tree.nodeMainToken(node)) orelse return null),
            .field_access => {
                const lhs, const name = data.node_and_token;
                if (std.mem.eql(u8, tree.tokenSlice(name), "len")) if (try t.constantLength(lhs)) |len| return .{ .value = len, .int = usize_type };
                return switch (try t.readType(lhs) orelse return null) {
                    .structure, .enumeration, .tagged_union => |c| t.constantAt(try t.memberOf(c, tree.tokenSlice(name)) orelse return null),
                    else => null,
                };
            },
            .negation => {
                const x = try t.constant(data.node) orelse return null;
                return x.with(std.math.negate(x.value) catch return null, x);
            },
            .add, .sub, .mul, .div, .mod, .shl, .shr, .bit_and, .bit_or, .bit_xor => |tag| {
                const a = try t.constant(data.node_and_node[0]) orelse return null;
                const b = try t.constant(data.node_and_node[1]) orelse return null;
                const x = a.value;
                const y = b.value;
                switch (tag) {
                    .add => return a.with(std.math.add(Number, x, y) catch return null, b),
                    .sub => return a.with(std.math.sub(Number, x, y) catch return null, b),
                    .mul => return a.with(std.math.mul(Number, x, y) catch return null, b),
                    .div => return if (y == 0) null else a.with(@divTrunc(x, y), b),
                    .mod => return if (y == 0) null else a.with(@rem(x, y), b),
                    .bit_and => return a.with(x & y, b),
                    .bit_or => return a.with(x | y, b),
                    .bit_xor => return a.with(x ^ y, b),
                    // A shift's type is its left operand's.
                    .shl, .shr => {
                        const amount = std.math.cast(std.math.Log2Int(Number), y) orelse return null;
                        return a.with(if (tag == .shr) x >> amount else std.math.shlExact(Number, x, amount) catch return null, a);
                    },
                    else => unreachable,
                }
            },
            .call_one, .call_one_comma => {
                var buffer: [1]Node.Index = undefined;
                const full = tree.fullCall(&buffer, node).?;
                if (full.ast.params.len != 1 or t.source.unit == Table.std_unit) return null;
                const file = if (t.source.unit == t.file.index) t.file else try t.file.visiting(t.source.unit);
                const decl = try file.stdFunction(t.c.arena, tree, tree.lastToken(full.ast.fn_expr), &.{}) orelse return null;
                if (!t.file.table.evaluated(decl)) return null;
                const ty = try t.readType(full.ast.params[0]) orelse return null;
                return if (ty == .int) .{ .value = t.file.table.bound(decl, ty.int) } else null;
            },
            .builtin_call_two, .builtin_call_two_comma => {
                var buffer: [2]Node.Index = undefined;
                const params = tree.builtinCallParams(&buffer, node).?;
                if (params.len != 2 or !std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@as")) return null;
                const x = try t.constant(params[1]) orelse return null;
                return x.as(try t.readType(params[0]) orelse return null);
            },
            else => return null,
        }
    }

    /// The length of the array that `node` names, a `const` of a container.
    fn constantLength(t: *Translation, node: Node.Index) Allocator.Error!?u64 {
        if (t.source.tree.nodeTag(node) != .identifier) return null;
        const d = try t.declaredAt(t.source.tree.nodeMainToken(node)) orelse return null;
        const source = try t.sourceOf(d.unit);
        const decl = source.tree.fullVarDecl(d.decl) orelse return null;
        const saved = t.source;
        t.source = source;
        defer t.source = saved;
        const ty = if (decl.ast.type_node.unwrap()) |type_node|
            try t.readType(type_node)
        else
            try t.literalType(decl.ast.init_node.unwrap() orelse return null);
        return if (ty) |x| if (x == .array and x.array.named == null) x.array.len else null else null;
    }

    /// The constant of the standard library that `node` names, by itself or
    /// through other constants.
    fn libraryConstant(t: *Translation, node: Node.Index) Allocator.Error!?LibraryConstant {
        const tree = t.source.tree;
        const d = switch (tree.nodeTag(node)) {
            .grouped_expression => return t.libraryConstant(tree.nodeData(node).node_and_token[0]),
            .identifier => try t.declaredAt(tree.nodeMainToken(node)),
            .field_access => declared: {
                const lhs, const name = tree.nodeData(node).node_and_token;
                break :declared switch (try t.readType(lhs) orelse return null) {
                    .structure, .enumeration, .tagged_union => |c| try t.memberOf(c, tree.tokenSlice(name)),
                    else => null,
                };
            },
            else => null,
        } orelse return null;
        var found = try t.libraryConstantAt(d) orelse return null;
        found.name = t.text(node);
        return found;
    }

    fn libraryConstantAt(t: *Translation, d: Declared) Allocator.Error!?LibraryConstant {
        const source = try t.sourceOf(d.unit);
        const decl = source.tree.fullVarDecl(d.decl) orelse return null;
        if (source.tree.tokenTag(decl.ast.mut_token) != .keyword_const) return null;
        for (t.resolving.items) |r| if (r.unit == d.unit and r.decl == d.decl) return null;
        try t.resolving.append(t.c.arena, d);
        defer _ = t.resolving.pop();
        const saved = t.source;
        t.source = source;
        defer t.source = saved;
        if (try t.libraryConstant(decl.ast.init_node.unwrap() orelse return null)) |other| return other;
        if (t.file.libraryFile(d.unit) == null) return null;
        return .{ .name = source.tree.tokenSlice(decl.ast.mut_token + 1), .unit = d.unit, .decl = d.decl };
    }

    /// The constant `d`, if an array type of the file has it as its length,
    /// so that it is a number.
    fn libraryLength(t: *Translation, d: Declared) Allocator.Error!?LibraryConstant {
        const constant_ = try t.libraryConstantAt(d) orelse return null;
        const lengths = t.library_lengths orelse lengths: {
            const saved = t.source;
            defer t.source = saved;
            t.source = try t.sourceOf(t.root);
            const tree = t.source.tree;
            var list: std.ArrayList(LibraryConstant) = .empty;
            for (0..tree.nodes.len) |i| {
                const node: Node.Index = @fromBackingInt(@intCast(i));
                switch (tree.nodeTag(node)) {
                    .array_type, .array_type_sentinel => {},
                    else => continue,
                }
                const count = tree.fullArrayType(node).?.ast.elem_count;
                if (try t.constant(count) != null) continue;
                try list.append(t.c.arena, try t.libraryConstant(count) orelse continue);
            }
            t.library_lengths = list.items;
            break :lengths list.items;
        };
        for (lengths) |length_| if (length_.same(constant_)) return length_;
        return null;
    }

    /// Some `usize` that `of` is, the same each time, with its bounds.
    fn libraryNumber(t: *Translation, of: LibraryConstant) Allocator.Error!Term {
        const k = for (t.library_numbers.items) |known| {
            if (known.of.same(of)) break known.k;
        } else k: {
            const k = t.newVersion();
            try t.addresses.put(t.c.arena, k, of.name);
            try t.library_numbers.append(t.c.arena, .{ .of = of, .k = k });
            break :k k;
        };
        const ty = try t.refined(.{ .int = usize_type });
        return t.call(.load, &.{ ty, try t.call(.addr, &.{ ty, try t.c.int(k) }), try t.c.int(k) });
    }

    /// The length of the array type `array`, as a term.
    fn arrayLength(t: *Translation, array: Type.Array) Allocator.Error!Term {
        const of = array.named orelse return t.c.int(array.len);
        const ty: Type = .{ .int = usize_type };
        const bounds = (t.resultPredicate(ty, &.{}, &.{}, t.depth()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // With no postcondition, there is nothing to translate.
            error.Split, error.Unsupported => unreachable,
        }).?;
        return t.call(.value, &.{ try t.coreType(ty), bounds, try t.libraryNumber(of) });
    }

    /// The length of the array type `array`, as a value.
    fn arrayLengthValue(t: *Translation, array: Type.Array) Allocator.Error!Value {
        const ty: Type = .{ .int = usize_type };
        if (array.named) |of| return t.unpack(try t.libraryNumber(of), ty);
        return .{ .operand = .{ .int = array.len }, .ty = ty };
    }

    /// The value of the `const` `d`, if `constant` gives it one, which its
    /// type holds.
    fn constantAt(t: *Translation, d: Declared) Allocator.Error!?Constant {
        const source = try t.sourceOf(d.unit);
        const decl = source.tree.fullVarDecl(d.decl) orelse return null;
        if (source.tree.tokenTag(decl.ast.mut_token) != .keyword_const) return null;
        for (t.resolving.items) |r| if (r.unit == d.unit and r.decl == d.decl) return null;
        try t.resolving.append(t.c.arena, d);
        defer _ = t.resolving.pop();
        const saved = t.source;
        const bindings = t.bindings;
        t.source = source;
        t.bindings = .empty;
        try t.bindings.appendSlice(t.c.arena, d.args);
        defer {
            t.source = saved;
            t.bindings = bindings;
        }
        const x = try t.constant(decl.ast.init_node.unwrap() orelse return null) orelse return null;
        return if (decl.ast.type_node.unwrap()) |type_node| x.as(try t.readType(type_node) orelse return null) else x;
    }

    /// The value of `node`, as `constant` gives it.
    fn constantInteger(t: *Translation, node: Node.Index) Allocator.Error!?Number {
        return if (try t.constant(node)) |x| x.value else null;
    }

    /// The entry of `named_types` for `ty`, a type with a name of its own
    /// in the core, by index.
    fn namedType(t: *Translation, ty: Type) Allocator.Error!usize {
        for (t.named_types.items, 0..) |n, i| if (n.ty.same(ty)) return i;
        try t.named_types.append(t.c.arena, .{ .ty = ty, .term = try t.c.newName() });
        return t.named_types.items.len - 1;
    }

    /// The fields of the struct, or the variants of the enum or union, `ty`,
    /// read from its declaration the first time, which also gives its type
    /// in the core its definition.
    pub fn membersOf(t: *Translation, ty: Type) Allocator.Error![]const Type.Member {
        const index = try t.namedType(ty);
        if (t.named_types.items[index].members) |members| return members;
        const c = switch (ty) {
            .structure, .enumeration, .tagged_union => |c| c,
            else => unreachable,
        };
        const saved_source = t.source;
        const saved_bindings = t.bindings;
        defer {
            t.source = saved_source;
            t.bindings = saved_bindings;
        }
        t.source = try t.sourceOf(c.unit);
        t.bindings = .empty;
        try t.bindings.appendSlice(t.c.arena, c.args);
        const tree = t.source.tree;
        var buffer: [2]Node.Index = undefined;
        var members: std.ArrayList(Type.Member) = .empty;
        for (tree.fullContainerDecl(&buffer, c.node).?.ast.members) |m| {
            var field = tree.fullContainerField(m) orelse continue;
            // A union's `a` alone is a variant with no payload, not a
            // field of type `a`.
            if (ty != .structure) field.convertToNonTupleLike(&tree);
            const member_ty: Type = if (field.ast.type_expr.unwrap()) |type_expr| try t.typeOf(type_expr) else .void;
            try members.append(t.c.arena, .{
                .name = tree.tokenSlice(field.ast.main_token),
                .ty = try t.typePointer(member_ty),
                // The value of an enum's or union's variant is its tag's.
                .default = if (ty == .structure) field.ast.value_expr.unwrap() else null,
                .fixed = field.comptime_token != null,
            });
        }
        const types = try t.memberTypes(members.items);
        const named = &t.named_types.items[index];
        named.members = members.items;
        t.c.definitions.items[t.c.get(named.term).named] = if (ty == .structure) try t.c.recordType(types) else try t.c.sumType(types);
        return members.items;
    }

    /// Whether a write to a value of type `a` may change a value of type
    /// `b`: they share a memory, one is part of the other, or zct cannot
    /// read one of them.
    fn overlaps(t: *Translation, a: Type, b: Type) Allocator.Error!bool {
        return alike(a, b) or try t.contains(a, b, 0) or try t.contains(b, a, 0);
    }

    /// Whether a value of type `outer`, `nested` levels inside another, may
    /// hold a value of type `inner` as a part: a field, variant, payload or
    /// element, but not behind a slice or pointer.
    fn contains(t: *Translation, outer: Type, inner: Type, nested: u32) Allocator.Error!bool {
        // Only a type that Zig rejects nests without end.
        if (nested == 64) return true;
        const parts: []const Type.Member = switch (outer) {
            .structure, .tagged_union => try t.membersOf(outer),
            .optional => |o| &.{.{ .name = "", .ty = o.child }},
            .error_union => |e| &.{.{ .name = "", .ty = e.payload }},
            .array => |a| &.{.{ .name = "", .ty = a.elem }},
            .unknown => return true,
            else => return false,
        };
        for (parts) |m| if (alike(m.ty.*, inner) or try t.contains(m.ty.*, inner, nested + 1)) return true;
        return false;
    }

    /// Appends to `out` the types of the values that code given a value of
    /// type `ty` may write: what its mutable slices and pointers point at,
    /// and what theirs point at in turn, at any depth, and anything at all
    /// through a value of a type zct cannot read. `seen` holds the structs
    /// and unions already walked.
    fn writable(t: *Translation, ty: Type, seen: *std.ArrayList(Type), out: *std.ArrayList(Type)) Allocator.Error!void {
        switch (ty) {
            .slice => |s| {
                if (s.mutable) try out.append(t.c.arena, s.elem.*);
                return t.writable(s.elem.*, seen, out);
            },
            .pointer => |p| {
                if (p.mutable) try out.append(t.c.arena, p.child.*);
                return t.writable(p.child.*, seen, out);
            },
            .optional => |o| return t.writable(o.child.*, seen, out),
            .error_union => |e| return t.writable(e.payload.*, seen, out),
            .array => |a| return t.writable(a.elem.*, seen, out),
            .structure, .tagged_union => {
                for (seen.items) |s| if (s.same(ty)) return;
                try seen.append(t.c.arena, ty);
                for (try t.membersOf(ty)) |m| {
                    // A write to anything covers what the rest may write.
                    if (out.items.len > 0 and out.items[out.items.len - 1] == .unknown) return;
                    try t.writable(m.ty.*, seen, out);
                }
            },
            .unknown => try out.append(t.c.arena, ty),
            else => {},
        }
    }

    /// Appends to `out` the type of each value that code may read from memory
    /// through a value of type `ty`, once each. False if zct cannot tell all
    /// of them.
    fn readable(t: *Translation, ty: Type, seen: *std.ArrayList(Type), out: *std.ArrayList(Type)) Allocator.Error!bool {
        switch (ty) {
            .slice, .pointer => {
                const child = if (ty == .slice) ty.slice.elem.* else ty.pointer.child.*;
                for (out.items) |known| if (alike(known, child)) return true;
                try out.append(t.c.arena, child);
                return t.readable(child, seen, out);
            },
            .optional => |o| return t.readable(o.child.*, seen, out),
            .error_union => |e| return t.readable(e.payload.*, seen, out),
            .array => |a| return t.readable(a.elem.*, seen, out),
            .structure, .tagged_union => {
                for (seen.items) |s| if (s.same(ty)) return true;
                try seen.append(t.c.arena, ty);
                for (try t.membersOf(ty)) |m| if (!try t.readable(m.ty.*, seen, out)) return false;
                return true;
            },
            .unknown => return false,
            else => return true,
        }
    }

    /// Whether code given a value of type `ty` may write to memory through
    /// it.
    fn mayWrite(t: *Translation, ty: Type) Allocator.Error!bool {
        var seen: std.ArrayList(Type) = .empty;
        var out: std.ArrayList(Type) = .empty;
        try t.writable(ty, &seen, &out);
        return out.items.len > 0;
    }

    /// Binds a parameter, followed by two erased ones whose types are the
    /// bounds of an integer's value or of a slice's length. The type that
    /// `comptime T: type` or `anytype` stands for is the instance's
    /// (`File.instance`), and `T` binds nothing.
    fn parameter(t: *Translation, param: Ast.full.FnProto.Param) Error!void {
        const tree = t.file.tree;
        const name = if (param.name_token) |token| tree.tokenSlice(token) else "_";
        if (typeParameter(tree, param)) return;
        const ty: Type = if (param.anytype_ellipsis3) |token| ty: {
            if (tree.tokenTag(token) != .keyword_anytype) return t.unsupportedAt(token, "'{s}' parameter", .{tree.tokenSlice(token)});
            break :ty t.binding(name, .value) orelse return t.unsupportedAt(token, "'{s}' parameter", .{tree.tokenSlice(token)});
        } else ty: {
            if (param.comptime_noalias) |token| if (tree.tokenTag(token) != .keyword_comptime) return t.unsupportedAt(token, "'{s}' parameter", .{tree.tokenSlice(token)});
            const type_expr = param.type_expr.?;
            const ty = try t.typeOf(type_expr);
            try t.bindName(.{ .name = name, .ty = ty, .kind = .value });
            break :ty ty;
        };
        const level = try t.bind(.lambda, .many, name, try t.coreType(ty));
        const x: Operand = .{ .level = level };
        try t.locals.append(t.c.arena, .{ .name = name, .value = .{ .operand = x, .ty = ty }, .mutable = false, .known = if (param.comptime_noalias == null) false else null });
        try t.rangeFacts(x, ty);
        try t.ruleFacts(.{ .operand = x, .ty = ty }, .lambda);
    }

    /// Binds two erased lambdas whose types are the bounds of the value `x`
    /// of type `ty`: of an integer's value or of a slice's length.
    fn rangeFacts(t: *Translation, x: Operand, ty: Type) Allocator.Error!void {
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
            .slice => |slice| t.call(.len, &.{ try t.refined(slice.elem.*), try t.ref(x) }),
            else => t.ref(x),
        };
    }

    fn returnType(t: *Translation, proto: Ast.full.FnProto) Error!Type {
        const node = proto.ast.return_type.unwrap().?;
        return t.inferredErrors(t.file.tree, node, try t.typeOf(node));
    }

    /// The return type `ty` of the return type expression `node` of `tree`, or `!ty`
    /// if a `!` comes first: `!T` infers its error set, and the error union
    /// has no node of its own.
    fn inferredErrors(t: *Translation, tree: Ast, node: Node.Index, ty: Type) Allocator.Error!Type {
        if (tree.tokenTag(tree.firstToken(node) - 1) != .bang) return ty;
        const name = try std.fmt.allocPrint(t.file.arena, "!{s}", .{nodeText(tree, node)});
        return .{ .error_union = .{ .name = name, .payload = try t.typePointer(ty) } };
    }

    /// Adds `b` to the bindings, in a list of its own: a `Context` or a
    /// caller may hold the old one, to go back to.
    fn bindName(t: *Translation, b: TypeBinding) Allocator.Error!void {
        const old = t.bindings.items;
        t.bindings = try .initCapacity(t.c.arena, old.len + 1);
        t.bindings.appendSliceAssumeCapacity(old);
        t.bindings.appendAssumeCapacity(b);
    }

    /// The type that the generic parameter or parameter `name` stands for.
    fn binding(t: *Translation, name: []const u8, kind: @FieldType(TypeBinding, "kind")) ?Type {
        return bindingIn(t.bindings.items, name, kind);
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
            .slice => |slice| t.call(if (slice.mutable) .Slice else .SliceConst, &.{try t.refined(slice.elem.*)}),
            .array => |array| t.call(.Array, &.{ try t.arrayLength(array), try t.refined(array.elem.*) }),
            .void => t.c.recordType(&.{}),
            .optional => |o| t.call(.Option, &.{try t.refined(o.child.*)}),
            .error_union => |e| t.call(.Result, &.{ try t.c.recordType(&.{}), try t.refined(e.payload.*) }),
            .error_set => t.c.recordType(&.{}),
            .structure, .enumeration, .tagged_union, .unknown => t.named_types.items[try t.namedType(ty)].term,
            .pointer => |ptr| t.call(if (ptr.mutable) .Ptr else .PtrConst, &.{try t.refined(ptr.child.*)}),
        };
    }

    /// The fields of the record or the variants of the sum that stand for
    /// a struct's fields or a union's variants.
    fn memberTypes(t: *Translation, members: []const Type.Member) Allocator.Error![]const core.Field {
        const fields = try t.c.arena.alloc(core.Field, members.len);
        for (members, fields) |m, *f| f.* = .{ .name = m.name, .term = try t.refined(m.ty.*) };
        return fields;
    }

    /// The property of the values of `ty` that a join keeps, a closed term:
    /// the range of an integer, or of a slice's length. Null if there is
    /// none.
    fn predicate(t: *Translation, ty: Type) Allocator.Error!?Term {
        const range = try t.rangeFields(ty, try t.c.variable(0)) orelse return null;
        return try t.c.lambda("r", try t.c.recordType(try t.c.arena.dupe(core.Field, &range)));
    }

    /// The fields `low` and `high` that bound `r`, a value of `ty`: the
    /// range of an integer, or of a slice's length. Null if there are none.
    fn rangeFields(t: *Translation, ty: Type, r: Term) Allocator.Error!?[2]core.Field {
        const x, const range = switch (ty) {
            .int => |int| .{ r, int },
            .slice => |slice| .{ try t.call(.len, &.{ try t.refined(slice.elem.*), r }), usize_type },
            else => return null,
        };
        return .{
            .{ .name = "low", .term = try t.call(.le, &.{ try t.c.int(range.min), x }) },
            .{ .name = "high", .term = try t.call(.le, &.{ x, try t.c.int(range.max) }) },
        };
    }

    /// The core type of a joined value of `ty`: a `Subset` by its
    /// predicate, if it has one.
    fn refined(t: *Translation, ty: Type) Allocator.Error!Term {
        const p = try t.predicate(ty) orelse return t.coreType(ty);
        return t.call(.Subset, &.{ try t.coreType(ty), p });
    }

    /// Binds `term`, of type `refined(ty)`, and its value and proof.
    fn unpack(t: *Translation, term: Term, ty: Type) Allocator.Error!Value {
        return t.unpackBy(term, ty, &.{}, &.{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // With no postcondition, there is nothing to translate.
            error.Split, error.Unsupported => unreachable,
        };
    }

    /// Binds `term`, a call's result of type `refined(ty)` that also meets
    /// `post`, with the callee's names of `scope`, and its value and proof.
    fn unpackBy(t: *Translation, term: Term, ty: Type, post: []const Ensures, scope: []const Local) Error!Value {
        const s: Operand = .{ .level = try t.bind(.let, .many, "_", term) };
        const for_proof = try t.resultPredicate(ty, post, scope, t.depth()) orelse {
            try t.ruleFacts(.{ .operand = s, .ty = ty }, .let);
            return .{ .operand = s, .ty = ty };
        };
        const a = try t.coreType(ty);
        _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ a, for_proof, try t.ref(s) }));
        const for_value = (try t.resultPredicate(ty, post, scope, t.depth())).?;
        const v = try t.bind(.let, .many, "_", try t.call(.value, &.{ a, for_value, try t.ref(s) }));
        const value: Value = .{ .operand = .{ .level = v }, .ty = ty };
        try t.ruleFacts(value, .let);
        return value;
    }

    /// The rules that the declaration of `ty` gives its values.
    fn rulesOf(t: *Translation, ty: Type) []const StructRule {
        if (!t.ruled or ty != .structure or ty.structure.table()) return &.{};
        const rules = t.file.unitAt(ty.structure.unit).rules;
        for (rules, 0..) |rule, i| {
            if (rule.node != ty.structure.node) continue;
            var end = i + 1;
            while (end < rules.len and rules[end].node == rule.node) end += 1;
            return rules[i..end];
        }
        return &.{};
    }

    /// Binds the rules of `value` as facts, or as hypotheses if `kind` is
    /// `lambda`. Each value that the code gets comes through here: the
    /// code that made it, or changed it last, proved them. Provisional name.
    fn ruleFacts(t: *Translation, value: Value, kind: @FieldType(Binder, "kind")) Allocator.Error!void {
        if (t.bare or t.open.len > 0) return;
        for (t.rulesOf(value.ty)) |rule| {
            const holds = try t.ruleHolds(rule, value, kind) orelse continue;
            if (kind == .let) try t.fact(t.start, holds) else _ = try t.bind(.lambda, .zero, "_", holds);
        }
    }

    /// The proposition that `rule` holds of `value`, or null if zct cannot
    /// state it, which `File.checkRules` reports. It binds what it reads of
    /// `value`, or its ranges as hypotheses if `kind` is `lambda`.
    /// Provisional name.
    fn ruleHolds(t: *Translation, rule: StructRule, value: Value, kind: @FieldType(Binder, "kind")) Allocator.Error!?Term {
        const scope = [_]Local{.{ .name = rule.capture, .value = value, .mutable = false }};
        if (kind == .let) {
            for (rule.parts) |part| try t.readPart(value, part);
        } else try t.fieldFacts(rule.expr, &scope, kind);
        const quiet = t.quiet;
        const reading = t.reading;
        defer {
            t.quiet = quiet;
            t.reading = reading;
        }
        t.quiet = true;
        t.reading = kind == .let;
        return t.proposition(rule.expr, &scope, t.depth()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Split => unreachable,
            error.Unsupported => null,
        };
    }

    /// States `rule` of any value, for the errors of what zct cannot state.
    /// Provisional name.
    fn stateRule(t: *Translation, rule: StructRule) Error!void {
        try t.begin();
        const ty: Type = .{ .structure = .{ .name = rule.name, .unit = t.file.index, .node = rule.node } };
        const scope = [_]Local{.{ .name = rule.capture, .value = try t.anyValue(ty, rule.capture), .mutable = false }};
        _ = try t.proposition(rule.expr, &scope, t.depth());
    }

    /// The first field that the function assigns and that a rule names, as
    /// far as the types of its parameters and declarations tell: it reads
    /// the body without translating it. Provisional name.
    fn assignsRuled(t: *Translation) Error!?RuledField {
        const tree = t.file.tree;
        try t.begin();
        var buffer: [1]Node.Index = undefined;
        var params = tree.fullFnProto(&buffer, t.node).?.iterate(&tree);
        while (params.next()) |param| t.parameter(param) catch |err| if (err != error.Unsupported) return err;
        for (0..tree.nodes.len) |i| {
            const node: Node.Index = @fromBackingInt(@intCast(i));
            const token = tree.nodeMainToken(node);
            if (token < tree.firstToken(t.node) or token > tree.lastToken(t.node)) continue;
            if (tree.fullVarDecl(node)) |decl| {
                const init = decl.ast.init_node.unwrap() orelse continue;
                const ty = if (decl.ast.type_node.unwrap()) |type_node| try t.typeOf(type_node) else try t.staticType(init) orelse try t.literalType(init) orelse continue;
                try t.locals.append(t.c.arena, .{ .name = tree.tokenSlice(decl.ast.mut_token + 1), .value = .{ .operand = .{ .int = 0 }, .ty = ty }, .mutable = true });
            } else if (tree.nodeTag(node) == .assign_destructure) {
                for (tree.assignDestructure(node).ast.variables) |target| if (try t.ruledField(target)) |field| return field;
            } else if (isAssignmentNode(tree.nodeTag(node))) {
                if (try t.ruledField(tree.nodeData(node).node_and_node[0])) |field| return field;
            }
        }
        return null;
    }

    /// Claims the rules of the value that the declaration `decl` of a file
    /// or type starts with. Provisional name.
    fn declaredRules(t: *Translation, decl: Ast.full.VarDecl) Error!void {
        const init = decl.ast.init_node.unwrap().?;
        try t.begin();
        const mark = t.binders.items.len;
        const ty = (if (decl.ast.type_node.unwrap()) |type_node| try t.typeOf(type_node) else try t.literalType(init)) orelse return;
        if (!try t.holdsRuled(ty)) return;
        t.return_type = .void;
        t.return_motive = try t.coreType(.void);
        t.step.s = .{ .node = init, .source = t.source };
        _ = try t.expressionAs(init, ty, .plain);
        // Zig checks the rest when it evaluates the value.
        for (t.obligations.items) |*o| if (!std.mem.eql(u8, o.kind, "struct rule")) {
            o.assumed = true;
        };
        try t.finish(try t.close(mark, try t.unit()));
    }

    /// Reads the part of `value` at the path `names`, as far as it goes
    /// through structs.
    fn readPart(t: *Translation, value: Value, names: []const []const u8) Allocator.Error!void {
        var v = value;
        for (names) |name| {
            if (v.ty != .structure) return;
            const m = memberNamed(try t.membersOf(v.ty), name) orelse return;
            v = try t.fieldOf(v, name, m.ty.*);
        }
    }

    /// Claims at `token` that `value`, which the code names `source`, meets
    /// the rules of its type: `after` the assignment there, if it made it.
    /// Provisional name.
    fn claimRules(t: *Translation, token: Ast.TokenIndex, value: Value, source: ?[]const u8, after: bool) Error!void {
        for (t.rulesOf(value.ty)) |rule| {
            const holds = try t.ruleHolds(rule, value, .let) orelse continue;
            const claim = if (source) |text_| try substitute(t.file.arena, rule.expr, &.{rule.capture}, &.{text_}) else rule.expr.text();
            const h = try t.holeAt(token, "{s}", .{claim}, "struct rule");
            const o = &t.obligations.items[t.obligations.items.len - 1];
            o.origin = rule.expr.base;
            o.origin_unit = t.file.unitOf(rule.expr.unit);
            o.origin_kind = "rule";
            o.callee = rule.name;
            o.after = after;
            _ = try t.bind(.let, .zero, "_", try t.c.ann(h, holds));
        }
    }

    /// `claimRules` for `value` and each struct in it, the innermost first.
    /// Provisional name.
    fn claimAll(t: *Translation, token: Ast.TokenIndex, value: Value, source: []const u8) Error!void {
        if (value.ty != .structure or value.ty.structure.table()) return;
        for (try t.membersOf(value.ty)) |m| {
            if (!try t.holdsRuled(m.ty.*)) continue;
            try t.claimAll(token, try t.fieldOf(value, m.name, m.ty.*), try std.fmt.allocPrint(t.file.arena, "{s}.{s}", .{ source, m.name }));
        }
        return t.claimRules(token, value, source, false);
    }

    /// Whether a value of type `ty` has a rule, or is a struct with a field
    /// that does.
    fn holdsRuled(t: *Translation, ty: Type) Allocator.Error!bool {
        if (!t.ruled or ty != .structure or ty.structure.table()) return false;
        if (t.rulesOf(ty).len > 0) return true;
        for (try t.membersOf(ty)) |m| if (try t.holdsRuled(m.ty.*)) return true;
        return false;
    }

    /// Whether one of `structs`, the structs that an assignment to a field
    /// goes through, has a rule.
    fn anyRuled(t: *Translation, structs: []const Type.Container) bool {
        if (!t.ruled) return false;
        for (structs) |st| if (t.rulesOf(.{ .structure = st }).len > 0) return true;
        return false;
    }

    /// The value `old`, of the struct `structs[0]`, with the field at the
    /// path `names` holding `value`, whose term of its type is `leaf`. `lhs`
    /// names that field, and the structs on the way are `structs`. Claims
    /// at the assignment `node` the rule of each of them that names the
    /// field, unless the code goes on to change the same struct (design D3)
    /// or `claims` is false. Provisional name.
    fn changed(t: *Translation, node: Node.Index, lhs: Node.Index, old: Value, structs: []const Type.Container, names: []const []const u8, value: Value, leaf: Term, claims_: bool) Error!Value {
        const tree = t.source.tree;
        const olds = try t.c.arena.alloc(Value, names.len);
        var ty: Type = undefined;
        var term: Operand = .{ .level = try t.bind(.let, .many, "_", leaf) };
        for (structs, names, olds, 0..) |st, name, *o, k| {
            o.* = if (k == 0) old else try t.fieldOf(olds[k - 1], names[k - 1], ty);
            ty = memberNamed(try t.membersOf(.{ .structure = st }), name).?.ty.*;
            // What the rule needs of the fields that stay as they are.
            for (t.rulesOf(.{ .structure = st })) |rule| for (rule.parts) |part| try t.readPart(o.*, part);
        }
        var new = value;
        var inner = lhs;
        var k = names.len;
        while (k > 0) {
            k -= 1;
            inner = tree.nodeData(inner).node_and_token[0];
            const st: Type = .{ .structure = structs[k] };
            const members = try t.membersOf(st);
            const fields = try t.c.arena.alloc(core.Field, members.len);
            for (members, fields) |m, *field| field.* = .{
                .name = m.name,
                .term = if (std.mem.eql(u8, m.name, names[k])) try t.ref(term) else try t.c.field(try t.ref(olds[k].operand), m.name),
            };
            term = .{ .level = try t.bind(.let, .many, "_", try t.c.ann(try t.c.record(fields), try t.coreType(st))) };
            for (members) |m| {
                const part = if (std.mem.eql(u8, m.name, names[k])) new else t.partRead(olds[k].operand, .{ .field = m.name }) orelse continue;
                _ = try t.notePart(term, .{ .field = m.name }, part);
            }
            new = .{ .operand = term, .ty = st };
            if (!claims_) continue;
            const source = t.text(inner);
            const was_open = for (t.open) |other| {
                if (std.mem.eql(u8, other, source)) break true;
            } else false;
            const named = for (t.rulesOf(st)) |rule| {
                if (rule.names(names[k..])) break true;
            } else false;
            if (!named and !was_open) continue;
            if (try t.goesOn(node, inner)) {
                if (!was_open) t.open = try std.mem.concat(t.c.arena, []const u8, &.{ t.open, &.{source} });
                continue;
            }
            if (was_open) {
                var left: std.ArrayList([]const u8) = .empty;
                for (t.open) |other| if (!std.mem.eql(u8, other, source)) try left.append(t.c.arena, other);
                t.open = left.items;
            }
            try t.claimRules(tree.firstToken(lhs), new, source, true);
        }
        return new;
    }

    /// The path of the assignment to `lhs` from the local, element or
    /// pointer that it goes through last: the value there, its structs and
    /// its fields. Null if no struct on it has a rule. Provisional name.
    fn ruledPath(t: *Translation, lhs: Node.Index) Error!?struct { old: Value, root: Node.Index, structs: []const Type.Container, names: []const []const u8 } {
        const tree = t.source.tree;
        if (!t.ruled) return null;
        var structs: std.ArrayList(Type.Container) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        var root = lhs;
        var pointer = false;
        while (!pointer and tree.nodeTag(root) == .field_access) {
            const inner, const field = tree.nodeData(root).node_and_token;
            var ty = try t.typeAt(inner) orelse break;
            pointer = ty == .pointer;
            if (pointer) ty = ty.pointer.child.*;
            if (ty != .structure) break;
            try structs.append(t.c.arena, ty.structure);
            try names.append(t.c.arena, tree.tokenSlice(field));
            root = inner;
        }
        if (!t.anyRuled(structs.items)) return null;
        std.mem.reverse(Type.Container, structs.items);
        std.mem.reverse([]const u8, names.items);
        const at = try t.expression(root);
        return .{ .old = if (pointer) try t.pointee(at) else at, .root = root, .structs = structs.items, .names = names.items };
    }

    /// The type of the place `node`, which may be in a variable of a file or
    /// type, unlike for `staticType`. Null if zct cannot tell, or `node`
    /// names a type. Provisional name.
    fn typeAt(t: *Translation, node: Node.Index) Error!?Type {
        if (try t.staticType(node)) |ty| return ty;
        switch (t.source.tree.nodeTag(node)) {
            .identifier, .field_access => {},
            else => return null,
        }
        if (try t.namedContainer(node) != null) return null;
        const quiet = t.quiet;
        defer t.quiet = quiet;
        t.quiet = true;
        const value = t.expression(node) catch |err| return if (err == error.Unsupported) null else err;
        return value.ty;
    }

    /// Whether the code after the assignment `node`, to a field of `whole`,
    /// assigns another field of it before anything else can see it: the next
    /// item of a destructuring, or the next statement, if evaluating what it
    /// assigns runs no other code and has one path (design D3). Provisional
    /// name.
    fn goesOn(t: *Translation, node: Node.Index, whole: Node.Index) Error!bool {
        const tree = t.source.tree;
        if (t.step.s.node != node or t.step.s.role != .own) return false;
        // The next assignment must not change what `whole` names, which it can
        // when `whole` goes through a pointer that is in memory.
        var root = whole;
        while (tree.nodeTag(root) == .field_access or tree.nodeTag(root) == .array_access) {
            const ty = try t.staticType(root) orelse return false;
            if (ty == .pointer) return false;
            if (tree.nodeTag(root) == .array_access) break;
            root = tree.nodeData(root).node_and_token[0];
        }
        switch (tree.nodeTag(root)) {
            .identifier => {},
            .deref => root = tree.nodeData(root).node,
            .array_access => {
                root, const index = tree.nodeData(root).node_and_node;
                switch (tree.nodeTag(index)) {
                    .identifier, .number_literal => {},
                    else => return false,
                }
            },
            else => return false,
        }
        if (tree.nodeTag(root) != .identifier or t.localIndex(tree.tokenSlice(tree.nodeMainToken(root))) == null) return false;
        const target, const rhs = if (tree.nodeTag(node) == .assign_destructure) next: {
            if (t.following.len == 0) return false;
            break :next t.following[0];
        } else next: {
            const after = t.step.rest.statements;
            if (after.len == 0 or after[0].source != t.source or after[0].role != .own or !isAssignmentNode(tree.nodeTag(after[0].node))) return false;
            break :next tree.nodeData(after[0].node).node_and_node;
        };
        if (!t.runsNoCode(rhs)) return false;
        var part = target;
        while (tree.nodeTag(part) == .field_access) {
            part = tree.nodeData(part).node_and_token[0];
            if (std.mem.eql(u8, t.text(part), t.text(whole))) return true;
            const ty = try t.staticType(part) orelse return false;
            if (ty == .pointer) return false;
        }
        return false;
    }

    /// Whether evaluating `node` calls nothing, takes no address and has one
    /// path. Provisional name.
    fn runsNoCode(t: *Translation, node: Node.Index) bool {
        const tree = t.source.tree;
        const operators = t.file.unitAt(t.source.unit).operators;
        var token = tree.firstToken(node);
        while (token <= tree.lastToken(node)) : (token += 1) switch (tree.tokenTag(token)) {
            .keyword_if, .keyword_switch, .keyword_orelse, .keyword_catch, .keyword_try, .keyword_and, .keyword_or, .keyword_for, .keyword_while, .keyword_return, .keyword_break, .keyword_continue, .keyword_unreachable, .keyword_asm, .keyword_comptime => return false,
            .l_paren => if (token >= operators.len or operators[token] != .none) return false,
            .ampersand => if ((token >= operators.len or operators[token] != .none) and tree.tokenTag(token + 1) != .period) return false,
            // A labeled block.
            .colon => if (tree.tokenTag(token + 1) == .l_brace) return false,
            else => {},
        };
        return true;
    }

    /// Before the statement `node`: the first use of a local declared as
    /// `undefined`, other than an assignment to a field of it, is where what
    /// code assigned must meet its rule. Provisional name.
    fn firstUses(t: *Translation, node: Node.Index) Error!void {
        const tree = t.source.tree;
        for (t.base..t.locals.items.len) |i| {
            const unset = t.locals.items[i].unset orelse continue;
            const name = t.locals.items[i].name;
            const token = usedAt(tree, node, name) orelse continue;
            if (unset == .part) try t.claimAll(token, t.locals.items[i].value, name);
            t.locals.items[i].unset = null;
        }
    }

    /// The first token of the statement `node` that uses the local `name`
    /// for more than to assign a field of it, from its other fields or
    /// from other values.
    fn usedAt(tree: Ast, node: Node.Index, name: []const u8) ?Ast.TokenIndex {
        const assigns = isAssignmentNode(tree.nodeTag(node)) and tree.nodeTag(tree.nodeData(node).node_and_node[0]) == .field_access;
        var token = tree.firstToken(node);
        while (token <= tree.lastToken(node)) : (token += 1) {
            if (tree.tokenTag(token) != .identifier or !std.mem.eql(u8, tree.tokenSlice(token), name)) continue;
            if (token > 0 and tree.tokenTag(token - 1) == .period) continue;
            if (!assigns or tree.tokenTag(token + 1) != .period) return token;
            var end = token;
            while (tree.tokenTag(end + 1) == .period and tree.tokenTag(end + 2) == .identifier) end += 2;
            if (tree.tokenTag(end + 1) == .l_paren or (token > 0 and tree.tokenTag(token - 1) == .ampersand)) return token;
        }
        return null;
    }

    /// The contract expression `e` as a proposition under `at` binders,
    /// whose names are those of `scope` and the file's constants
    /// (contracts spec). Its arithmetic is that of the integers, since no
    /// one evaluates it but the checker.
    fn proposition(t: *Translation, e: Expr, scope: []const Local, at: u32) Error!Term {
        const tree = e.tree;
        const node = e.node;
        const tag = tree.nodeTag(node);
        switch (tag) {
            .grouped_expression => return t.proposition(e.at(tree.nodeData(node).node_and_token[0]), scope, at),
            .bool_and, .bool_or => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const fields = try t.c.arena.dupe(core.Field, &.{
                    .{ .name = "left", .term = try t.proposition(e.at(lhs), scope, at) },
                    .{ .name = "right", .term = try t.proposition(e.at(rhs), scope, at) },
                });
                return if (tag == .bool_and) t.c.recordType(fields) else t.c.sumType(fields);
            },
            .bool_not => return t.not(try t.proposition(e.at(tree.nodeData(node).node), scope, at)),
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (std.mem.eql(u8, name, "true")) return t.c.recordType(&.{});
                if (std.mem.eql(u8, name, "false")) return t.c.sumType(&.{});
            },
            .less_than, .less_or_equal, .greater_than, .greater_or_equal, .equal_equal, .bang_equal => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const a = try t.atom(e.at(lhs), scope, at);
                const b = try t.atom(e.at(rhs), scope, at);
                const main = tree.nodeMainToken(node);
                if (a.float == null and b.float == null) return switch (tag) {
                    .less_than => t.call(.lt, &.{ a.term, b.term }),
                    .less_or_equal => t.call(.le, &.{ a.term, b.term }),
                    .greater_than => t.call(.lt, &.{ b.term, a.term }),
                    .greater_or_equal => t.call(.le, &.{ b.term, a.term }),
                    .equal_equal => t.intEq(a.term, b.term),
                    .bang_equal => t.not(try t.intEq(a.term, b.term)),
                    else => unreachable,
                };
                if (a.float != b.float) return t.unsupportedIn(e, main, "'{s}' on an integer and a float, or on floats of two widths, in a contract", .{tree.tokenSlice(main)});
                // Floats are opaque: their equality is a proposition that
                // nothing proves, and they have no order.
                if (tag != .equal_equal and tag != .bang_equal) return t.unsupportedIn(e, main, "'{s}' on floats in a contract", .{tree.tokenSlice(main)});
                const eq = try t.call(.Eq, &.{ try t.call(.Float, &.{try t.c.int(a.float.?)}), a.term, b.term });
                return if (tag == .equal_equal) eq else t.not(eq);
            },
            else => {},
        }
        return t.unsupportedIn(e, tree.firstToken(node), "'{s}' in a contract", .{e.text()});
    }

    /// An integer or float operand of a comparison in the contract
    /// expression `e`, as for `proposition`.
    fn atom(t: *Translation, e: Expr, scope: []const Local, at: u32) Error!Atom {
        const tree = e.tree;
        const node = e.node;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.atom(e.at(tree.nodeData(node).node_and_token[0]), scope, at),
            .identifier => if (try t.lookupIn(e, tree.nodeMainToken(node), scope)) |v| switch (v.ty) {
                .int, .comptime_int => return .{ .term = try t.refAt(v.operand, at) },
                .float => |float| return .{ .term = try t.refAt(v.operand, at), .float = float.bits },
                else => {},
            },
            .number_literal, .char_literal => if (literalValue(tree, node)) |n| return .{ .term = try t.c.int(n) },
            .negation => {
                const x = try t.atom(e.at(tree.nodeData(node).node), scope, at);
                if (x.float == null) return .{ .term = try t.call(.sub, &.{ try t.c.int(0), x.term }) };
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                if (std.mem.eql(u8, tree.tokenSlice(field), "len")) if (try t.placeIn(e.at(lhs), scope, at)) |p| switch (p.ty) {
                    .slice => |slice| return .{ .term = try t.call(.len, &.{ try t.refined(slice.elem.*), p.term }) },
                    .array => |array| return .{ .term = try t.arrayLength(array) },
                    else => {},
                };
                if (try t.placeIn(e, scope, at)) |p| switch (p.ty) {
                    .int => return .{ .term = p.term },
                    .float => |float| return .{ .term = p.term, .float = float.bits },
                    else => {},
                };
            },
            .call_one, .call_one_comma, .call, .call_comma, .div => if (try t.constantIn(e, scope)) |n| return .{ .term = try t.c.int(n) },
            .add, .sub, .mul => |tag| {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const a = try t.atom(e.at(lhs), scope, at);
                const b = try t.atom(e.at(rhs), scope, at);
                if (a.float == null and b.float == null) {
                    const op: core.Builtin = switch (tag) {
                        .add => .add,
                        .sub => .sub,
                        else => .mul,
                    };
                    return .{ .term = try t.call(op, &.{ a.term, b.term }) };
                }
                if (a.float != null and a.float == b.float) {
                    const op: core.Builtin = switch (tag) {
                        .add => .fadd,
                        .sub => .fsub,
                        else => .fmul,
                    };
                    return .{ .term = try t.call(op, &.{ try t.c.int(a.float.?), a.term, b.term }), .float = a.float };
                }
            },
            else => {},
        }
        return t.unsupportedIn(e, tree.firstToken(node), "'{s}' in a contract", .{e.text()});
    }

    /// The value that the contract expression `e` names under `at` binders,
    /// if it is a parameter, or a field of a struct that is one or part of
    /// one: not behind a pointer, since writes change what is there.
    /// Provisional name.
    fn placeIn(t: *Translation, e: Expr, scope: []const Local, at: u32) Allocator.Error!?struct { term: Term, ty: Type, operand: ?Operand = null } {
        const tree = e.tree;
        switch (tree.nodeTag(e.node)) {
            .grouped_expression => return t.placeIn(e.at(tree.nodeData(e.node).node_and_token[0]), scope, at),
            .identifier => {
                const v = try t.lookupIn(e, tree.nodeMainToken(e.node), scope) orelse return null;
                return .{ .term = try t.refAt(v.operand, at), .ty = v.ty, .operand = v.operand };
            },
            .field_access => {
                const lhs, const field = tree.nodeData(e.node).node_and_token;
                const outer = try t.placeIn(e.at(lhs), scope, at) orelse return null;
                if (outer.ty != .structure) return null;
                const name = tree.tokenSlice(field);
                const m = memberNamed(try t.membersOf(outer.ty), name) orelse return null;
                if (t.reading) if (outer.operand) |of| if (t.partRead(of, .{ .field = name })) |v| {
                    return .{ .term = try t.refAt(v.operand, at), .ty = v.ty, .operand = v.operand };
                };
                const term = try t.c.field(outer.term, name);
                const p = try t.predicate(m.ty.*) orelse return .{ .term = term, .ty = m.ty.* };
                return .{ .term = try t.call(.value, &.{ try t.coreType(m.ty.*), p, term }), .ty = m.ty.* };
            },
            else => return null,
        }
    }

    /// Binds the range of each struct field that the contract expression
    /// `e` names, as a fact: a hypothesis if `kind` is `lambda`.
    fn fieldFacts(t: *Translation, e: Expr, scope: []const Local, kind: @FieldType(Binder, "kind")) Allocator.Error!void {
        const tree = e.tree;
        switch (tree.nodeTag(e.node)) {
            .grouped_expression => return t.fieldFacts(e.at(tree.nodeData(e.node).node_and_token[0]), scope, kind),
            .bool_not, .negation => return t.fieldFacts(e.at(tree.nodeData(e.node).node), scope, kind),
            .bool_and, .bool_or, .less_than, .less_or_equal, .greater_than, .greater_or_equal, .equal_equal, .bang_equal, .add, .sub, .mul => {
                const lhs, const rhs = tree.nodeData(e.node).node_and_node;
                try t.fieldFacts(e.at(lhs), scope, kind);
                try t.fieldFacts(e.at(rhs), scope, kind);
            },
            .field_access => {
                const lhs, const field = tree.nodeData(e.node).node_and_token;
                if (std.mem.eql(u8, tree.tokenSlice(field), "len")) try t.fieldFacts(e.at(lhs), scope, kind);
                const outer = try t.placeIn(e.at(lhs), scope, t.depth()) orelse return;
                if (outer.ty != .structure) return;
                const name = tree.tokenSlice(field);
                const m = memberNamed(try t.membersOf(outer.ty), name) orelse return;
                const p = try t.predicate(m.ty.*) orelse return;
                const field_term = try t.c.field(outer.term, name);
                if (kind == .let) {
                    _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ try t.coreType(m.ty.*), p, field_term }));
                } else {
                    const range = (try t.rangeFields(m.ty.*, try t.call(.value, &.{ try t.coreType(m.ty.*), p, field_term }))).?;
                    _ = try t.bind(.lambda, .zero, "_", try t.c.recordType(try t.c.arena.dupe(core.Field, &range)));
                }
            },
            else => {},
        }
    }

    /// The value of the contract expression `e`, if zct knows it: an
    /// integer literal, a name whose value is known, or a call of a
    /// function zct evaluates, such as `std.math.maxInt(u32)`, joined by
    /// `+`, `-`, `*`, and `/` on numbers that are not negative, as Zig
    /// allows on `comptime_int`.
    fn constantIn(t: *Translation, e: Expr, scope: []const Local) Error!?Number {
        const tree = e.tree;
        const node = e.node;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.constantIn(e.at(tree.nodeData(node).node_and_token[0]), scope),
            .number_literal, .char_literal => return literalValue(tree, node),
            .identifier => {
                const v = try t.lookupIn(e, tree.nodeMainToken(node), scope) orelse return null;
                return if (v.operand == .int) v.operand.int else null;
            },
            .negation => {
                const x = try t.constantIn(e.at(tree.nodeData(node).node), scope) orelse return null;
                return std.math.negate(x) catch null;
            },
            .add, .sub, .mul, .div => |tag| {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const a = try t.constantIn(e.at(lhs), scope) orelse return null;
                const b = try t.constantIn(e.at(rhs), scope) orelse return null;
                return switch (tag) {
                    .add => std.math.add(Number, a, b) catch null,
                    .sub => std.math.sub(Number, a, b) catch null,
                    .mul => std.math.mul(Number, a, b) catch null,
                    else => if (a >= 0 and b > 0) @divTrunc(a, b) else null,
                };
            },
            .call_one, .call_one_comma, .call, .call_comma => {
                var buffer: [1]Node.Index = undefined;
                const full = tree.fullCall(&buffer, node).?;
                const fn_expr = full.ast.fn_expr;
                const token = switch (tree.nodeTag(fn_expr)) {
                    .identifier => tree.nodeMainToken(fn_expr),
                    .field_access => tree.nodeData(fn_expr).node_and_token[1],
                    else => return null,
                };
                // A contract names `std` as its own file does.
                const own = e.unit == t.file.index or e.unit == Table.std_unit;
                const decl_file = if (own) t.file else try t.file.visiting(e.unit);
                const decl = try decl_file.stdFunction(t.c.arena, tree, token, try t.membersAround(e)) orelse return null;
                if (!t.file.table.evaluated(decl) or full.ast.params.len != 1) return null;
                const arg = full.ast.params[0];
                if (tree.nodeTag(arg) != .identifier) return null;
                const name = tree.tokenSlice(tree.nodeMainToken(arg));
                const ty = bindingIn(e.bindings, name, .type) orelse t.binding(name, .type) orelse Type{ .int = Int.named(name) orelse return null };
                return if (ty == .int) t.file.table.bound(decl, ty.int) else null;
            },
            else => return null,
        }
    }

    /// The value that the name `token` of the contract expression `e`
    /// names: one of `scope`, latest first, or a constant that `e` sees where it
    /// stands.
    fn lookupIn(t: *Translation, e: Expr, token: Ast.TokenIndex, scope: []const Local) Allocator.Error!?Value {
        const name = totality.plainName(e.tree.tokenSlice(token));
        var i = scope.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, scope[i].name, name)) return scope[i].value;
        }
        if (e.unit == Table.std_unit) return null;
        const d = t.declaredIn(e.unit, name, e.offset(token)) orelse return null;
        if (e.unit == t.root) for (t.constants.items) |c| if (c.decl == d.decl) return c.value;
        const x = try t.constantAt(d) orelse return null;
        return x.typed();
    }

    /// The proposition that `p` does not hold.
    fn not(t: *Translation, p: Term) Allocator.Error!Term {
        return t.c.pi(.many, "_", p, try t.c.sumType(&.{}));
    }

    fn intEq(t: *Translation, a: Term, b: Term) Allocator.Error!Term {
        return t.call(.Eq, &.{ try t.c.builtin(.Int), a, b });
    }

    /// Translates statements until one returns, and wraps the `let`s they
    /// bind around what it returns.
    fn sequence(t: *Translation, start: Frame) Error!Term {
        const mark = t.binders.items.len;
        var frame = start;
        while (true) {
            if (frame.statements.len == 0) {
                if (frame.exit) |e| return t.close(mark, try t.leave(e.*));
                if (frame.back) |back| return t.close(mark, try t.backEdge(back.loop, back.via));
                if (frame.then) |k| return t.close(mark, try t.guard(k));
                const next = frame.next orelse return t.close(mark, try t.fallOff());
                frame = next.*;
                continue;
            }
            // The rest of a `defer`'s frame is not deferred again.
            const rest = try t.framePointer(.{ .statements = frame.statements[1..], .next = frame.next, .back = frame.back, .exit = frame.exit, .then = frame.then, .block = frame.block });
            t.translated += 1;
            if (t.partial and t.translated > max_partial) return t.enough();
            if (try t.statement(frame.statements[0], rest)) |term| return t.close(mark, term);
            frame = rest.*;
        }
    }

    /// Ends the path, since zct translated enough of a function that it
    /// reports as unread anyway, and says so once. Provisional name.
    fn enough(t: *Translation) Error {
        if (t.visit == null and !t.shortened) {
            t.shortened = true;
            const root = t.file.functions[t.index];
            try t.file.note(t.file.tree.tokenStart(t.fn_token), "zct checked only the first {d} statements of '{s}', counted on each path", .{ max_partial, root.name });
        }
        return error.Unsupported;
    }

    /// The deferred code that a path leaving the blocks of `from` runs,
    /// innermost first: each `defer`'s, and each `errdefer`'s too if
    /// `errors`. A path that goes back to the head of a loop, or leaves it,
    /// leaves the blocks inside its body only, and one that leaves a block
    /// leaves those inside it; with no target, it leaves the function.
    fn deferredCode(t: *Translation, from: *const Frame, errors: bool, until: ?Exited) Allocator.Error![]const Statement {
        var code: std.ArrayList(Statement) = .empty;
        var f: ?*const Frame = from;
        while (f) |frame| {
            if (frame.deferred) |d| if (errors or !d.errors) try code.append(t.c.arena, d.statement);
            if (until) |u| if (u == .block and u.block == frame) break;
            if (frame.back) |back| {
                if (until) |u| if (u == .loop and u.loop == back.loop) break;
                f = back.loop.rest;
            } else f = frame.next;
        }
        return code.items;
    }

    /// The path that leaves the function as `e` from the statement before
    /// `rest`: it runs the deferred code of the blocks it leaves, and of
    /// each `errdefer` there too if `errors`, and returns. What that code
    /// assigns stays on the path.
    fn exitAfter(t: *Translation, rest: *const Frame, errors: bool, e: Exit) Error!Term {
        const locals = try t.save();
        const exit = try t.c.arena.create(Exit);
        exit.* = e;
        const term = try t.sequence(.{ .statements = try t.deferredCode(rest, errors, null), .next = null, .exit = exit });
        try t.restore(locals);
        return term;
    }

    /// The function's result where the path `e` leaves it, once its
    /// deferred code has run, which comes before the postcondition. A visit
    /// goes on with the call instead.
    fn leave(t: *Translation, e: Exit) Error!Term {
        const source = t.source;
        defer t.source = source;
        t.source = t.real;
        if (t.visit != null) return t.handBack(try t.exitValue(e));
        switch (e) {
            .err => return t.finished(e),
            .value, .ok => |r| {
                const result = r.result orelse return t.promise(e, r.token, .nothing);
                const shown = try operandText(t.file.arena, t.real.tree, result.node);
                const optional = result.value.ty == .optional and t.contract.post.len + t.unstated_post.len > 0;
                if (!optional) return t.promise(e, r.token, .{ .value = .{ .value = result.value, .text = shown } });
                if (result.value.variant != null) return t.promise(e, r.token, .empty);
                const child = result.value.ty.optional.child.*;
                const held = switch (t.real.tree.nodeTag(result.node)) {
                    .@"if", .if_simple, .@"switch", .switch_comma => true,
                    else => if (try t.staticType(result.node)) |ty| ty == .optional else result.value.payload == null,
                };
                const payload_text = if (held) try std.fmt.allocPrint(t.file.arena, "{s}.?", .{shown}) else shown;
                if (result.value.payload) |payload| return t.promise(e, r.token, .{ .value = .{ .value = .{ .operand = payload, .ty = child }, .text = payload_text } });
                _ = try t.bind(.branch, .many, "_", undefined);
                const bare = t.binders.items.len;
                const none = try t.close(bare, try t.promise(e, r.token, .empty));
                t.pop();
                const level = try t.bind(.branch, .many, payload_text, undefined);
                const inner = t.binders.items.len;
                var payload = try t.unpack(try t.ref(.{ .level = level }), child);
                if (result.value.promised) |p| payload = try t.assumeEnsures(p.post, p.scope, payload, p.at);
                const some = try t.close(inner, try t.promise(e, r.token, .{ .value = .{ .value = payload, .text = payload_text } }));
                t.pop();
                const branches = try t.c.arena.dupe(core.Branch, &.{
                    .{ .name = "none", .binder = "_", .body = none },
                    .{ .name = "some", .binder = "_", .body = some },
                });
                return t.c.match(.many, try t.ref(result.value.operand), "_", t.return_motive, branches);
            },
        }
    }

    /// The function's result where the path `e` leaves it, whose
    /// postcondition holds.
    fn finished(t: *Translation, e: Exit) Error!Term {
        switch (e) {
            .err => |operand| return if (t.return_type == .error_set) t.ref(operand) else t.okReturnOf("err", try t.ref(operand)),
            .value, .ok => |r| {
                const result = r.result orelse return if (e == .ok) t.okReturn(try t.unit()) else t.unit();
                if (e == .value) return t.ref(result.value.operand);
                return t.okReturn(try t.refineValue(result.node, result.value, t.return_type.error_union.payload.*));
            },
        }
    }

    /// What a capture of a postcondition names: a value, which `text`
    /// spells; nothing, in a function that returns none; or the payload of
    /// a `null`, of which a condition with a capture says nothing.
    /// Provisional name.
    const Result = union(enum) { value: struct { value: Value, text: []const u8 }, nothing, empty };

    /// The path `e` at `token`, which leaves the function with `result`, or
    /// with what holds it: claims the postcondition of it first.
    fn promise(t: *Translation, e: Exit, token: Ast.TokenIndex, result: Result) Error!Term {
        try t.postconditions(token, result);
        if (t.unstated_post.len == 0) return t.finished(e);
        const locals = try t.save();
        var code: std.ArrayList(Statement) = .empty;
        for (t.unstated_post) |post| {
            var claim = post.expr.text();
            if (post.capture) |capture| switch (result) {
                .value => |r| {
                    claim = try substitute(t.file.arena, post.expr, &.{capture}, &.{r.text});
                    try t.locals.append(t.c.arena, .{ .name = capture, .value = r.value, .mutable = false, .ghost = true });
                },
                .nothing => {},
                .empty => continue,
            };
            const claimed_ = try t.c.arena.create(Claimed);
            claimed_.* = .{ .token = token, .claim = claim, .kind = "postcondition" };
            try code.append(t.c.arena, .{ .node = post.expr.node, .source = try t.conditionSource(post.expr), .role = .{ .claims = claimed_ } });
        }
        const term = try t.sequence(.{ .statements = code.items, .next = null, .then = try t.kPointer(.{ .left = e }) });
        try t.restore(locals);
        return term;
    }

    /// The value that the visited function returns where the path `e` leaves
    /// it.
    fn exitValue(t: *Translation, e: Exit) Error!Value {
        const ty = t.return_type;
        const nothing: Value = .{ .operand = .{ .level = try t.bind(.let, .many, "_", try t.unit()) }, .ty = .void };
        const variant: []const u8, const held: Value, const term = switch (e) {
            .value => |r| return if (r.result) |result| result.value else nothing,
            .err => |operand| err: {
                const value: Value = .{ .operand = operand, .ty = if (ty == .error_union) try t.errorSetOf(ty) else ty };
                if (ty == .error_set) return value;
                break :err .{ "err", value, try t.ref(operand) };
            },
            .ok => |r| ok: {
                const result = r.result orelse break :ok .{ "ok", nothing, try t.unit() };
                break :ok .{ "ok", result.value, try t.refineValue(result.node, result.value, ty.error_union.payload.*) };
            },
        };
        const level = try t.bind(.let, .many, "_", try t.c.ann(try t.c.inject(variant, term), try t.coreType(ty)));
        return .{ .operand = .{ .level = level }, .ty = ty, .variant = variant, .payload = held.operand };
    }

    /// The end of a function's body: the end of a `void` function returns.
    /// The last statement may be ghost code, so this reads the file's tree.
    fn fallOff(t: *Translation) Error!Term {
        const source = t.source;
        defer t.source = source;
        t.source = t.real;
        const errors = t.return_type == .error_union and t.return_type.error_union.payload.* == .void;
        // Zig rejects a `noreturn` function whose end a path may reach.
        if (never(t.return_type)) return t.absurdAt(t.fn_token, t.return_motive, "", "assumed", true, null);
        if (t.return_type != .void and !errors) return t.unsupportedAt(t.fn_token, "function without 'return'", .{});
        const end: Returned = .{ .token = t.file.tree.lastToken(t.node) };
        return t.leave(if (errors) .{ .ok = end } else .{ .value = end });
    }

    /// The `assert` statement `node` of condition `cond`, followed by
    /// `rest`: a branch whose failing path is impossible. That path is a
    /// claim, unless `assumed`, as for the precondition's asserts, which
    /// callers prove, and for a `comptime assert`, which Zig proves.
    fn assertion(t: *Translation, node: Node.Index, cond: Node.Index, rest: *const Frame, assumed: bool) Error!Term {
        const holds = try t.kPointer(.{ .frame = rest.* });
        const fails = try t.kPointer(.{ .absurd = .{ .token = t.source.tree.firstToken(node), .claim = t.text(cond), .kind = "assert", .assumed = assumed, .floor = t.depth() } });
        return t.branch(.{ .expr = cond }, holds, fails, t.return_motive);
    }

    /// A hole for each line of the function's postcondition, at the
    /// `return` at `token`, which returns `result` if the function returns
    /// a value, or its payload if that is an optional: the claim has the
    /// result's source in place of the capture.
    fn postconditions(t: *Translation, token: Ast.TokenIndex, result: Result) Error!void {
        for (t.contract.post) |e| {
            var scope = t.params;
            var claim = e.expr.text();
            switch (result) {
                .value => |r| {
                    scope = try t.withCapture(t.params, e.capture, r.value);
                    if (e.capture) |capture| claim = try substitute(t.file.arena, e.expr, &.{capture}, &.{r.text});
                },
                .nothing => {},
                .empty => if (e.capture != null) continue,
            }
            try t.fieldFacts(e.expr, scope, .let);
            const goal = try t.proposition(e.expr, scope, t.depth());
            const h = try t.holeAt(token, "{s}", .{claim}, "postcondition");
            _ = try t.bind(.let, .zero, "_", try t.c.ann(h, goal));
        }
    }

    fn unit(t: *Translation) Allocator.Error!Term {
        return t.c.ann(try t.c.record(&.{}), try t.c.recordType(&.{}));
    }

    /// Translates the statement `s`, followed by `rest`. Returns the rest
    /// of the function's term if the statement translates it, as a
    /// `return` or a branch does, or null to go on with `rest`.
    ///
    /// Ghost code is translated like real code, except that it may not
    /// change what real code does: it may not assign real variables, write
    /// memory or return, and it may not call functions yet, since tasks 5.3
    /// and 5.5 bring the ones it may call. Zig does not check it, so a
    /// `switch` in it needs a prong for each value, and a `comptime` is
    /// unsupported.
    fn statement(t: *Translation, s: Statement, rest: *const Frame) Error!?Term {
        const source = t.source;
        const step = t.step;
        defer {
            t.source = source;
            t.step = step;
        }
        const point = t.pointHere();
        t.source = s.source;
        t.step = .{ .s = s, .rest = rest };
        if (s.source.ghost and annotations.isLog(s.source.tree, s.node)) {
            if (s.role == .own) {
                try t.compileLog(s);
                return null;
            }
        } else try t.shareMemory(s.node);
        return t.stepOn() catch |err| switch (err) {
            error.Split => t.splitThen(&k_step) catch |e| try point.end(t, e),
            else => |e| try point.end(t, e),
        };
    }

    /// The compile log `s`, as a term of its own that the code after it
    /// knows nothing of, so that it changes nothing that zct proves.
    /// Provisional name.
    fn compileLog(t: *Translation, s: Statement) Error!void {
        // The callee's own check says what it knows there.
        if (t.visit != null or t.file.output.found != null) {
            t.translated -= 1;
            return;
        }
        const locals = try t.save();
        const motive = t.return_motive;
        // Without the log itself, which `sequence` counted.
        const translated = t.translated - 1;
        const first = t.obligations.items.len;
        var alone = s;
        alone.role = .{ .log = t.depth() };
        const int = try t.c.builtin(.Int);
        t.return_motive = int;
        defer {
            t.return_motive = motive;
            t.translated = translated;
        }
        const nothing = try t.kPointer(.{ .given = .{ .operand = .{ .int = 0 }, .ty = .comptime_int } });
        const term = try t.sequence(.{ .statements = try t.c.arena.dupe(Statement, &.{alone}), .next = null, .then = nothing });
        for (t.obligations.items[first..]) |*o| {
            if (o.log == null) o.assumed = true;
        }
        try t.restore(locals);
        _ = try t.bind(.let, .zero, "_", try t.c.ann(term, int));
    }

    /// Asks what the facts say of each value of the current compile log.
    /// Provisional name.
    fn logValues(t: *Translation, floor: u32) Error!void {
        const tree = t.source.tree;
        const node = t.step.s.node;
        var buffer: [2]Node.Index = undefined;
        const params = try t.c.arena.dupe(Node.Index, tree.builtinCallParams(&buffer, node).?);
        // A split starts the statement again, so they all come first.
        const values = try t.c.arena.alloc(Value, params.len);
        for (params, values) |param, *v| v.* = try t.expression(param);
        var memory: std.ArrayList(explain.Version) = .empty;
        for (t.locals.items) |local| if (local.memory != null) try memory.append(t.c.arena, switch (local.value.operand) {
            .int => |n| .{ .int = n },
            .level => |l| .{ .level = l },
            .boolean => continue,
        });
        var renamed: std.ArrayList(u32) = .empty;
        for (t.binders.items, 0..) |b, level| {
            const local = t.locals.items[t.localSeen(b.name, true) orelse continue];
            if (t.rootOf(local.value.operand) != level) try renamed.append(t.c.arena, @intCast(level));
        }
        const at = t.offset(tree.nodeMainToken(node));
        if (params.len == 0) {
            const one_ = try t.c.arena.create(Log);
            one_.* = .{ .at = at, .offset = at, .floor = floor };
            try t.askFor(null, one_);
        }
        for (params, values) |param, v| {
            var log: Log = .{ .at = at, .offset = t.offset(tree.firstToken(param)), .floor = floor, .source = try collapsed(t.file.arena, t.text(param)), .memory = memory.items, .renamed = renamed.items };
            var tests: std.ArrayList([]const u8) = .empty;
            var parts: std.ArrayList(Operand) = .empty;
            try t.logged(v, &log, &tests, &parts, true);
            if (log.only == null) log.tests = tests.items;
            log.whole = v.ty == .int or v.ty == .comptime_int;
            const one_ = try t.c.arena.create(Log);
            one_.* = log;
            // A hole that asks for no integer says whether a run gets here.
            if (v.ty == .optional and log.only == null and log.tests.len == 0) {
                try t.askNull(v, one_);
            } else if (parts.items.len == 0) try t.askFor(null, one_);
            for (parts.items) |part| try t.askFor(part, one_);
        }
    }

    /// The binder that `of` is the value of, itself or through `let`s that
    /// only give it a type, if it is one. Provisional name.
    fn rootOf(t: *Translation, of: Operand) ?usize {
        if (of != .level) return null;
        var level: usize = of.level;
        while (t.binders.items[level].kind == .let) {
            var term = t.binders.items[level].term;
            while (true) switch (t.c.get(term)) {
                .ann => |a| term = a.term,
                .app => |a| {
                    var head = a.func;
                    while (t.c.get(head) == .app) head = t.c.get(head).app.func;
                    if (t.c.get(head) != .builtin or t.c.get(head).builtin != .value) return level;
                    term = a.arg;
                },
                .variable => |index| {
                    level = level - 1 - index;
                    break;
                },
                else => return level,
            };
        }
        return level;
    }

    /// Reads what the tests on this path say of `v`, of the compile log
    /// `log`, and appends the integers in it to `parts`: itself, its length,
    /// or, if it is the `whole` value, those of its fields, of its payload
    /// or of what it points at. Provisional name.
    fn logged(t: *Translation, v: Value, log: *Log, tests: *std.ArrayList([]const u8), parts: *std.ArrayList(Operand), whole: bool) Error!void {
        const arena = t.file.arena;
        const active = if (v.operand == .boolean) (if (v.operand.boolean) "true" else "false") else v.variant orelse t.activeVariant(v.operand);
        switch (v.ty) {
            .int, .comptime_int => if (whole and v.operand == .int) {
                log.only = try std.fmt.allocPrint(arena, "{d}", .{v.operand.int});
            } else try parts.append(t.c.arena, v.operand),
            .slice => try parts.append(t.c.arena, (try t.length(v)).?.operand),
            .bool => if (whole) {
                log.only = active;
            },
            .optional => |o| if (whole) {
                const some = v.payload != null or if (active) |name| std.mem.eql(u8, name, "some") else false;
                if (some) {
                    try tests.append(t.c.arena, try std.fmt.allocPrint(arena, "{s} != null", .{log.source.?}));
                    if (v.payload) |p| try t.logged(.{ .operand = p, .ty = o.child.* }, log, tests, parts, false);
                } else if (active != null) log.only = "null";
            },
            .enumeration, .tagged_union => if (whole) {
                const members = try t.membersOf(v.ty);
                for (members) |m| {
                    const holds = if (active) |name| std.mem.eql(u8, name, m.name) else t.variantKnown(v.operand, members, m.name) orelse continue;
                    if (!holds and active != null) continue;
                    if (holds and v.ty == .enumeration) {
                        log.only = try std.fmt.allocPrint(arena, ".{s}", .{m.name});
                    } else {
                        try tests.append(t.c.arena, try std.fmt.allocPrint(arena, "{s} {s} .{s}", .{ log.source.?, if (holds) "==" else "!=", m.name }));
                    }
                }
            },
            .structure => if (whole) {
                for (try t.membersOf(v.ty)) |m| switch (m.ty.*) {
                    .int, .slice => try t.logged(try t.fieldOf(v, m.name, m.ty.*), log, tests, parts, false),
                    else => {},
                };
            },
            .pointer => |p| if (whole) switch (p.child.*) {
                .int, .slice => try t.logged(try t.pointee(v), log, tests, parts, false),
                .structure => try t.logged(try t.pointee(v), log, tests, parts, true),
                else => {},
            },
            else => {},
        }
    }

    /// A hole that only facts that contradict each other fill, which keeps
    /// `part`, an integer of the value `log` is about, for `tellLogs`.
    /// Provisional name.
    fn askFor(t: *Translation, part: ?Operand, log: *const Log) Allocator.Error!void {
        const p = part orelse {
            _ = try t.bind(.let, .zero, "_", try t.unreached(log));
            return;
        };
        const goal = try t.call(.lt, &.{ try t.ref(p), try t.ref(p) });
        const int = try t.c.builtin(.Int);
        // The type of the binder says nothing, so the next hole does not
        // rely on this one.
        const hidden = try t.c.ann(try t.c.lambda("_", try t.c.int(0)), try t.c.pi(.zero, "_", goal, int));
        _ = try t.bind(.let, .zero, "_", try t.c.app(hidden, try t.logHole(log)));
    }

    /// An integer that only a place that no run reaches gives, for the value
    /// `log`. Provisional name.
    fn unreached(t: *Translation, log: *const Log) Allocator.Error!Term {
        return t.call(.absurd, &.{ try t.c.builtin(.Int), try t.logHole(log) });
    }

    fn logHole(t: *Translation, log: *const Log) Allocator.Error!Term {
        const h = try t.holeAtOffset(log.offset, "", .{}, "compile log");
        t.obligations.items[t.obligations.items.len - 1].log = log;
        // What the procedure reads here must not change the notes of the
        // errors.
        try t.c.left.put(t.c.arena, t.c.get(h).hole, {});
        return h;
    }

    /// A hole for each case of the optional `v`, of which no run gets to one
    /// that the tests before rule out. Provisional name.
    fn askNull(t: *Translation, v: Value, log: *const Log) Allocator.Error!void {
        const names = [_][]const u8{ "none", "some" };
        var branches: [names.len]core.Branch = undefined;
        for (names, &branches) |name, *b| {
            _ = try t.bind(.branch, .many, "_", undefined);
            b.* = .{ .name = name, .binder = "_", .body = try t.unreached(log) };
            t.obligations.items[t.obligations.items.len - 1].case = name;
            t.pop();
        }
        const match = try t.c.match(.many, try t.ref(v.operand), "_", try t.c.builtin(.Int), try t.c.arena.dupe(core.Branch, &branches));
        _ = try t.bind(.let, .zero, "_", match);
    }

    /// Translates the current statement, as `statement` does, whose parts
    /// evaluated so far keep their values.
    fn stepOn(t: *Translation) Error!?Term {
        const s = t.step.s;
        const node = s.node;
        const ghost = s.source.ghost;
        const tree = t.source.tree;
        const tag = tree.nodeTag(node);
        if (s.role == .possible) {
            // The type of the binder says nothing, so no proof uses it.
            const nothing = try t.absurdAt(tree.firstToken(node), try t.c.builtin(.Int), "", "possible", false, s.role.possible);
            t.obligations.items[t.obligations.items.len - 1].possible = true;
            _ = try t.bind(.let, .zero, "_", nothing);
            t.source = t.real;
            return try t.sequence(t.step.rest.*);
        }
        if (s.role == .guess) {
            var asked = t.step.rest.*;
            asked.statements = try std.mem.concat(t.c.arena, Statement, &.{ &.{.{ .node = node, .source = s.source, .role = .{ .possible = t.depth() } }}, asked.statements });
            const fails = try t.kPointer(.{ .absurd = .{ .token = tree.firstToken(node), .claim = "", .kind = "assumed", .assumed = true } });
            return try t.branch(.{ .expr = node }, try t.kPointer(.{ .frame = asked }), fails, t.return_motive);
        }
        if (s.role == .log) {
            try t.logValues(s.role.log);
            return null;
        }
        if (s.role != .own) {
            const fails = try t.kPointer(switch (s.role) {
                .own, .guess, .possible, .log => unreachable,
                .holds => .{ .absurd = .{ .token = tree.firstToken(node), .claim = "", .kind = "assumed", .assumed = true } },
                .claims => |claimed_| .{ .refuted = .{ .claimed = claimed_, .floor = t.depth() } },
            });
            return try t.branch(.{ .expr = node }, try t.kPointer(.{ .frame = t.step.rest.* }), fails, t.return_motive);
        }
        const branches = switch (tag) {
            .@"if", .if_simple => true,
            .@"switch", .switch_comma => !totality.goesRound(tree, node),
            else => false,
        };
        const merge = branches and !ghost and pathsThrough(tree, node) > 1 and
            t.crowded() and
            (t.step.memo != null or !splitsFirst(tree, node));
        const rest = if (merge) try t.merged(t.step.rest, tree.firstToken(node), tree.lastToken(node)) else t.step.rest;
        const loop_tag = switch (tag) {
            .while_simple, .while_cont, .@"while", .for_simple, .@"for" => true,
            else => false,
        };
        if (!ghost and !loop_tag) try t.noBlockAt(tree.firstToken(node));
        if (!ghost and t.ruled) try t.firstUses(node);
        switch (tag) {
            .@"return" => {
                const token = tree.nodeMainToken(node);
                if (ghost) return t.failAt(token, "ghost code cannot return", .{});
                if (t.return_type == .error_union) return try t.errorReturn(node, rest);
                const operand = tree.nodeData(node).opt_node.unwrap() orelse {
                    if (t.return_type != .void) return t.unsupported(node);
                    return try t.exitAfter(rest, false, .{ .value = .{ .token = token } });
                };
                // The caller may branch on a test that a visited function
                // returns.
                if (t.visit != null and t.return_type == .bool and isTest(tree, operand)) {
                    const yes = try t.kPointer(.{ .decided = .{ .value = true, .token = token, .node = operand, .rest = rest } });
                    const no = try t.kPointer(.{ .decided = .{ .value = false, .token = token, .node = operand, .rest = rest } });
                    return try t.branch(.{ .expr = operand }, yes, no, t.return_motive);
                }
                const value = try t.returnedValue(operand, t.return_type, .{ .@"return" = token });
                return try t.exitAfter(rest, false, .{ .value = .{ .token = token, .result = .{ .node = operand, .value = value } } });
            },
            .@"defer", .@"errdefer" => {
                const token = tree.nodeMainToken(node);
                if (ghost) return t.unsupportedAt(token, "'{s}' in ghost code", .{tree.tokenSlice(token)});
                const errors = tag == .@"errdefer";
                const expr = tree.nodeData(node).node;
                // The block's statements after this one, then the deferred
                // code where the block ends: a `defer`'s only, since the
                // block ends without an error.
                const tail = try t.framePointer(.{
                    .statements = if (errors) &.{} else try t.one(expr),
                    .next = rest.next,
                    .back = rest.back,
                    .deferred = .{ .statement = .{ .node = expr, .source = s.source }, .errors = errors },
                    .exit = rest.exit,
                    .then = rest.then,
                    .block = rest.block,
                });
                return try t.sequence(.{ .statements = rest.statements, .next = tail });
            },
            .simple_var_decl, .aligned_var_decl, .local_var_decl, .global_var_decl => {
                const decl = tree.fullVarDecl(node).?;
                if (decl.comptime_token) |token| return t.unsupportedAt(token, "'comptime' declaration", .{});
                if (ghost and tree.tokenTag(decl.ast.mut_token) == .keyword_var) return t.unsupportedAt(decl.ast.mut_token, "'var' in ghost code", .{});
                if (decl.ast.align_node != .none or decl.ast.addrspace_node != .none or decl.ast.section_node != .none) return t.unsupported(node);
                const init = decl.ast.init_node.unwrap() orelse return t.unsupported(node);
                if (try t.typeNamed(decl, init)) |ty| {
                    try t.bindName(.{ .name = tree.tokenSlice(decl.ast.mut_token + 1), .ty = ty, .kind = .type });
                    return null;
                }
                const mutable = tree.tokenTag(decl.ast.mut_token) == .keyword_var;
                // A test that a `const` names is one that the code after it
                // may branch on.
                const typed = decl.ast.type_node != .none;
                if (!mutable and isTest(tree, init) and t.sparse() and t.remembered(init, typed) == null) return t.splitAt(init, .bool, typed, .plain);
                t.called_at = null;
                const value = if (decl.ast.type_node.unwrap()) |type_node| value: {
                    const ty = try t.typeOf(type_node);
                    break :value try t.expressionAs(init, ty, .plain);
                } else try t.expression(init);
                if (mutable and value.ty == .comptime_int) return t.unsupportedAt(decl.ast.mut_token, "'var' of type 'comptime_int'", .{});
                const name = tree.tokenSlice(decl.ast.mut_token + 1);
                // The arguments of a call come before it.
                var buffer: [1]Node.Index = undefined;
                if (!mutable and tree.fullCall(&buffer, init) != null) if (t.called_at) |level| {
                    t.binders.items[level].name = name;
                };
                const known = if (mutable) false else try t.comptimeKnown(init);
                try t.locals.append(t.c.arena, .{ .name = name, .value = value, .mutable = mutable, .ghost = ghost, .known = known, .unset = if (mutable and isUndefined(tree, init) and try t.holdsRuled(value.ty)) .whole else null });
                if (!mutable and !ghost) try t.ownMemory(name, value, init);
                return null;
            },
            .assign => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                try t.assign(node, lhs, rhs);
                return null;
            },
            .assign_destructure => {
                if (ghost) return t.unsupported(node);
                try t.destructure(node);
                return null;
            },
            .assign_add, .assign_sub, .assign_mul, .assign_add_wrap, .assign_sub_wrap, .assign_mul_wrap, .assign_add_sat, .assign_sub_sat, .assign_mul_sat, .assign_bit_and, .assign_bit_or, .assign_bit_xor, .assign_div, .assign_mod, .assign_shl, .assign_shr => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                if (try t.globalAssigned(lhs)) {
                    try t.mayAssign(lhs);
                    try t.globalWrite(node, lhs, rhs, opOf(tag).?);
                    return null;
                }
                if (try t.writesMemory(lhs)) {
                    try t.mayAssign(lhs);
                    if (ghost) return t.failAt(tree.firstToken(lhs), "ghost code cannot assign '{s}'", .{t.text(lhs)});
                    try t.memoryWrite(node, lhs, rhs, opOf(tree.nodeTag(node)).?);
                    return null;
                }
                if (tree.nodeTag(lhs) == .field_access or tree.nodeTag(lhs) == .array_access) {
                    try t.fieldAssign(node, lhs, rhs, opOf(tree.nodeTag(node)).?);
                    return null;
                }
                const index = try t.assignee(lhs);
                const old = t.locals.items[index].value;
                const claim = try t.compoundText(node, lhs, rhs);
                const result = try t.operation(node, opOf(tree.nodeTag(node)).?, lhs, rhs, claim);
                t.locals.items[index].value = try t.assignedAs(node, result, old.ty);
                try t.localWritten(index);
                return null;
            },
            .if_simple, .@"if" => {
                const full = tree.fullIf(node).?;
                const yes = try t.kPointer(.{ .frame = .{ .statements = try t.one(full.ast.then_expr), .next = rest } });
                const else_statements = if (full.ast.else_expr.unwrap()) |e| try t.one(e) else &.{};
                const no = try t.kPointer(.{ .frame = .{ .statements = else_statements, .next = rest } });
                if (full.payload_token) |token| return try t.captureBranch(full.ast.cond_expr, token, full.error_token, yes, no, t.return_motive);
                return try t.branch(.{ .expr = full.ast.cond_expr }, yes, no, t.return_motive);
            },
            .@"switch", .switch_comma => return try t.switchNode(node, .{ .statement = rest }),
            .call_one, .call_one_comma, .call, .call_comma => {
                if (try t.file.assertCondition(tree, node)) |cond| {
                    const pre = !ghost and std.mem.indexOfScalar(Node.Index, t.contract.asserts, node) != null;
                    return try t.assertion(node, cond, rest, pre);
                }
                if (try t.stopped(node, t.return_motive)) |end| return end;
                _ = try t.callExpression(node);
                return null;
            },
            .@"comptime" => {
                if (ghost) return t.unsupportedAt(tree.nodeMainToken(node), "'comptime' in ghost code", .{});
                const child = tree.nodeData(node).node;
                const cond = try t.file.assertCondition(tree, child) orelse {
                    // Zig runs the block, which can change nothing at run time.
                    var buffer: [2]Node.Index = undefined;
                    return if (tree.blockStatements(&buffer, child) != null) null else t.unsupported(node);
                };
                return try t.assertion(node, cond, rest, true);
            },
            .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => {
                var buffer: [2]Node.Index = undefined;
                const params = tree.builtinCallParams(&buffer, node).?;
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (try t.stopped(node, t.return_motive)) |end| return end;
                for ([_][]const u8{ "@branchHint", "@setEvalBranchQuota", "@setRuntimeSafety", "@setFloatMode" }) |builtin| {
                    if (std.mem.eql(u8, name, builtin)) return null;
                }
                const set = std.mem.eql(u8, name, "@memset");
                if ((!set and !std.mem.eql(u8, name, "@memcpy") and !std.mem.eql(u8, name, "@memmove")) or params.len != 2) return t.unsupported(node);
                if (ghost) return t.failAt(tree.nodeMainToken(node), "ghost code cannot write to '{s}'", .{t.text(params[0])});
                if (set) try t.memset(node, params[0], params[1]) else try t.memcpy(node, params[0], params[1]);
                return null;
            },
            .unreachable_literal => return try t.stopped(node, t.return_motive),
            .@"try", .@"catch", .@"orelse" => {
                _ = try t.expression(node);
                return null;
            },
            .block_two, .block_two_semicolon, .block, .block_semicolon => {
                const label = blockLabel(tree, node) orelse return try t.sequence(.{ .statements = try t.statements(node), .next = rest });
                const end = try t.framePointer(.{ .statements = &.{}, .next = rest, .block = .{ .label = label } });
                return try t.sequence(.{ .statements = try t.statements(node), .next = end });
            },
            .while_simple, .while_cont, .@"while", .for_simple, .@"for" => return try t.loop(node, rest, null),
            .@"break", .@"continue" => {
                const token = tree.nodeMainToken(node);
                const word = tree.tokenSlice(token);
                if (ghost) return t.failAt(token, "ghost code cannot {s}", .{word});
                const opt_label, const opt_rhs = tree.nodeData(node).opt_token_and_opt_node;
                const target = try t.exited(rest, opt_label.unwrap(), node);
                if (opt_rhs.unwrap()) |rhs| {
                    if (tag == .@"continue") {
                        const l = switch (target) {
                            .loop => null,
                            .block => |frame| frame.block.?.again,
                        } orelse return t.unsupportedAt(tree.firstToken(rhs), "'{s}' with a value", .{word});
                        const ty = t.locals.items[l.tested.?].value.ty;
                        const value = try t.expressionAs(rhs, ty, .plain);
                        t.locals.items[l.tested.?].value = try t.assignedAs(rhs, value, ty);
                        return try t.sequence(.{ .statements = try t.deferredCode(rest, false, target), .next = try t.framePointer(.{
                            .statements = &.{},
                            .next = null,
                            .back = .{ .loop = l, .via = .{ .offset = t.offset(token), .kind = .@"continue" } },
                        }) });
                    }
                    const yields = switch (target) {
                        .loop => |l| l.yields,
                        .block => |frame| frame.block.?.yields,
                    };
                    const y = yields orelse return t.unsupported(node);
                    const value = if (y.of.ty) |ty| try t.expressionAs(rhs, ty, y.of.mode) else try t.expression(rhs);
                    const k = try t.kPointer(.{ .yield = .{ .value = value, .to = y } });
                    return try t.sequence(.{ .statements = try t.deferredCode(rest, false, target), .next = null, .then = k });
                }
                const code = try t.deferredCode(rest, false, target);
                switch (target) {
                    .block => |frame| return try t.sequence(.{ .statements = code, .next = frame }),
                    .loop => |l| {
                        if (tag == .@"break") return try t.sequence(.{ .statements = code, .next = l.rest });
                        return try t.sequence(.{ .statements = code, .next = try t.framePointer(.{
                            .statements = l.cont,
                            .next = null,
                            .back = .{ .loop = l, .via = .{ .offset = t.offset(token), .kind = .@"continue" } },
                        }) });
                    },
                }
            },
            else => return t.unsupported(node),
        }
    }

    /// The type that the declaration `decl` in a body gives a name, if its
    /// value `init` is one.
    fn typeNamed(t: *Translation, decl: Ast.full.VarDecl, init: Node.Index) Allocator.Error!?Type {
        const tree = t.source.tree;
        var buffer: [2]Node.Index = undefined;
        if (decl.ast.type_node.unwrap()) |type_node| {
            if (!isType(tree, type_node)) return null;
        } else if (tree.fullContainerDecl(&buffer, init) == null) switch (tree.nodeTag(init)) {
            .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range, .array_type, .array_type_sentinel, .optional_type, .error_union, .error_set_decl, .merge_error_sets => {},
            .identifier => if (Int.named(t.text(init)) == null and !(try t.namesNoValue(init) and try t.readType(init) != null)) return null,
            .field_access, .call_one, .call_one_comma, .call, .call_comma => return t.namedContainer(init),
            else => return null,
        };
        return try t.typeOf(init);
    }

    /// `lhs = rhs`, of the statement `node`.
    fn assign(t: *Translation, node: Node.Index, lhs: Node.Index, rhs: Node.Index) Error!void {
        const tree = t.source.tree;
        if (tree.nodeTag(lhs) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), "_")) {
            _ = try t.expression(rhs);
            return;
        }
        if (try t.globalAssigned(lhs)) {
            try t.mayAssign(lhs);
            return t.globalWrite(node, lhs, rhs, null);
        }
        if (try t.writesMemory(lhs)) {
            try t.mayAssign(lhs);
            if (t.source.ghost) return t.failAt(tree.firstToken(lhs), "ghost code cannot assign '{s}'", .{t.text(lhs)});
            return t.memoryWrite(node, lhs, rhs, null);
        }
        if (tree.nodeTag(lhs) == .field_access or tree.nodeTag(lhs) == .array_access) return t.fieldAssign(node, lhs, rhs, null);
        const index = try t.assignee(lhs);
        const value = try t.expressionAs(rhs, t.locals.items[index].value.ty, .plain);
        try t.assignLocal(index, value);
    }

    /// Reports the assignment to `lhs`, which is no local, in a spec
    /// function. Provisional name.
    fn mayAssign(t: *Translation, lhs: Node.Index) Error!void {
        if (t.kind != .spec or t.visit != null or t.source.ghost) return;
        return t.failAt(t.source.tree.firstToken(lhs), "a spec function cannot assign '{s}'", .{t.text(lhs)});
    }

    fn assignLocal(t: *Translation, index: usize, value: Value) Allocator.Error!void {
        t.locals.items[index].value = value;
        t.locals.items[index].narrowed = &.{};
        try t.localWritten(index);
    }

    /// `a, const b = rhs;`. Zig stores the items of a literal `.{ x, y }`
    /// one at a time, so a later item sees what an earlier one assigned.
    /// It evaluates another value whole. Provisional name.
    fn destructure(t: *Translation, node: Node.Index) Error!void {
        const tree = t.source.tree;
        const full = tree.assignDestructure(node);
        if (full.comptime_token) |token| return t.unsupportedAt(token, "'comptime' declaration", .{});
        const targets = try t.c.arena.dupe(Node.Index, full.ast.variables);
        var rhs = full.ast.value_expr;
        while (tree.nodeTag(rhs) == .grouped_expression) rhs = tree.nodeData(rhs).node_and_token[0];
        const items: ?[]const Node.Index = if (dotLiteral(tree, rhs)) try t.literalElements(rhs) else null;
        if (items) |list| if (list.len != targets.len) return t.unsupported(node);
        const whole: ?Value = if (items == null) try t.tuple(rhs) else null;
        var declared: std.ArrayList(Local) = .empty;
        for (targets, 0..) |target, i| {
            const decl = tree.fullVarDecl(target);
            const ty: ?Type = if (decl) |d| if (d.ast.type_node.unwrap()) |type_node| try t.typeOf(type_node) else null else null;
            if (items) |list| if (decl == null) {
                t.following = if (i + 1 < targets.len) try t.c.arena.dupe([2]Node.Index, &.{.{ targets[i + 1], list[i + 1] }}) else &.{};
                try t.assign(node, target, list[i]);
                continue;
            };
            const value: Value = if (items) |list|
                if (ty) |x| try t.expressionAs(list[i], x, .plain) else try t.expression(list[i])
            else value: {
                const item = try t.itemOf(rhs, whole.?, i);
                break :value if (ty) |x| try t.wrapped(rhs, item, x, .plain) else item;
            };
            if (decl) |d| {
                const mutable = tree.tokenTag(d.ast.mut_token) == .keyword_var;
                if (mutable and value.ty == .comptime_int) return t.unsupportedAt(d.ast.mut_token, "'var' of type 'comptime_int'", .{});
                const known = if (mutable or items == null) false else try t.comptimeKnown(items.?[i]);
                try declared.append(t.c.arena, .{ .name = tree.tokenSlice(d.ast.mut_token + 1), .value = value, .mutable = mutable, .known = known });
                continue;
            }
            if (tree.nodeTag(target) != .identifier) return t.unsupportedAt(tree.firstToken(target), "assignment of a part of a value to '{s}'", .{t.text(target)});
            if (std.mem.eql(u8, t.text(target), "_")) continue;
            if (try t.globalAssigned(target)) {
                try t.mayAssign(target);
                try t.written((try t.expression(target)).ty);
                continue;
            }
            const index = try t.assignee(target);
            try t.assignLocal(index, try t.wrapped(rhs, value, t.locals.items[index].value.ty, .plain));
        }
        try t.locals.appendSlice(t.c.arena, declared.items);
    }

    /// The value of `node`, whose items a destructuring takes: an `if` or
    /// `switch` that gives literals splits the statement, so that each path
    /// knows its items.
    fn tuple(t: *Translation, node: Node.Index) Error!Value {
        if (t.remembered(node, false)) |value| return value;
        return switch (t.source.tree.nodeTag(node)) {
            .@"if", .if_simple, .@"switch", .switch_comma => if (givesLiteral(t.source.tree, node)) t.splitAt(node, null, false, .plain) else t.expression(node),
            else => t.expression(node),
        };
    }

    /// The item `i` of `value`, the value of `node`: an array, a tuple
    /// literal, or a value of a type zct cannot read, such as a tuple.
    fn itemOf(t: *Translation, node: Node.Index, value: Value, i: usize) Error!Value {
        const how: Part.How = .{ .element = .{ .version = null, .index = .{ .int = i } } };
        if (t.partRead(value.operand, how)) |item| return item;
        return switch (value.ty) {
            .array => |array| if (i < array.len and array.named == null) t.notePart(value.operand, how, try t.anyValue(array.elem.*, try std.fmt.allocPrint(t.file.arena, "{s}[{d}]", .{ try collapsed(t.file.arena, t.text(node)), i }))) else t.unsupported(node),
            .unknown => t.partOf(node, value.ty),
            else => t.unsupportedAt(t.source.tree.firstToken(node), "destructuring of '{s}'", .{value.ty.name()}),
        };
    }

    /// `s.a.b = rhs`, or `s.a.b op= rhs` if `op` is given, for a local `s`
    /// and fields of structs: `s` takes a copy of its value with the field
    /// changed.
    fn fieldAssign(t: *Translation, node: Node.Index, lhs: Node.Index, rhs: Node.Index, op: ?Op) Error!void {
        const tree = t.source.tree;
        var names: std.ArrayList([]const u8) = .empty;
        var fields: std.ArrayList(Ast.TokenIndex) = .empty;
        const array = try t.arrayAssigned(lhs);
        var root = array orelse lhs;
        while (tree.nodeTag(root) == .field_access) {
            const inner, const field = tree.nodeData(root).node_and_token;
            try names.append(t.c.arena, tree.tokenSlice(field));
            try fields.append(t.c.arena, field);
            root = inner;
        }
        std.mem.reverse([]const u8, names.items);
        std.mem.reverse(Ast.TokenIndex, fields.items);
        // The field of a `const` may be written only where it is a pointer.
        if (tree.nodeTag(root) == .identifier) if (t.localIndex(tree.tokenSlice(tree.nodeMainToken(root)))) |i| {
            const local = t.locals.items[i];
            if (!local.mutable and local.value.ty == .unknown and !t.source.ghost) return t.unreadWrite(tree.firstToken(lhs), rhs, local.value.ty);
        };
        const index = try t.assignee(root);
        const bare = t.bare;
        defer t.bare = bare;
        const unset = t.locals.items[index].unset != null;
        t.bare = bare or unset;
        const structs = try t.c.arena.alloc(Type.Container, names.items.len);
        var ty = t.locals.items[index].value.ty;
        for (names.items, fields.items, structs, 0..) |name, field, *st, k| {
            if (ty == .unknown) {
                try t.unreadWrite(field, rhs, ty);
                const whole = t.locals.items[index].value;
                const part = try t.anyValue(ty, "_");
                const value: Value = if (k == 0) part else .{
                    .operand = .{ .level = try t.bind(.let, .many, "_", try t.c.ann(try t.rebuilt(try t.ref(whole.operand), structs, names.items[0..k], try t.ref(part.operand)), try t.coreType(whole.ty))) },
                    .ty = whole.ty,
                };
                t.locals.items[index].value = value;
                t.locals.items[index].narrowed = &.{};
                return t.localWritten(index);
            }
            if (ty != .structure) return t.unsupportedAt(field, "assignment to a field of '{s}'", .{ty.name()});
            st.* = ty.structure;
            ty = (memberNamed(try t.membersOf(ty), name) orelse return t.unsupportedAt(field, "field '{s}' of '{s}'", .{ name, st.name })).ty.*;
        }
        const value = if (array != null) try t.elementAssigned(node, lhs, rhs, op, ty) else if (op) |o| value: {
            const claim = try t.compoundText(node, lhs, rhs);
            break :value try t.assignedAs(node, try t.operation(node, o, lhs, rhs, claim), ty);
        } else try t.expressionAs(rhs, ty, .plain);
        const leaf = try t.refineValue(if (op == null) rhs else lhs, value, ty);
        // Read now: evaluating the value may have written the other fields.
        const old = t.locals.items[index].value;
        if (names.items.len == 0) {
            t.locals.items[index].value = value;
            t.locals.items[index].narrowed = &.{};
            return t.localWritten(index);
        }
        const new: Value = if (array == null and t.anyRuled(structs)) try t.changed(node, lhs, old, structs, names.items, value, leaf, !unset) else .{
            .operand = .{ .level = try t.bind(.let, .many, "_", try t.c.ann(try t.rebuilt(try t.ref(old.operand), structs, names.items, leaf), try t.coreType(old.ty))) },
            .ty = old.ty,
        };
        const local = &t.locals.items[index];
        local.value = new;
        if (unset) local.unset = .part;
        if (names.items.len == 1) _ = try t.notePart(local.value.operand, .{ .field = names.items[0] }, value);
        // What tests showed about the fields assigned no longer holds, but
        // a known payload or variant of the value assigned does.
        var path: []const u8 = "";
        for (names.items) |name| path = try std.fmt.allocPrint(t.c.arena, "{s}.{s}", .{ path, name });
        var kept: std.ArrayList(Narrowed) = .empty;
        for (local.narrowed) |n| {
            const within = std.mem.startsWith(u8, n.path, path) and (n.path.len == path.len or n.path[path.len] == '.');
            if (!within) try kept.append(t.c.arena, n);
        }
        if (value.payload != null or value.variant != null) try kept.append(t.c.arena, .{ .path = path, .value = value });
        local.narrowed = kept.items;
        try t.localWritten(index);
    }

    /// The result of the operator of the compound assignment `node`, as the
    /// value of what it assigns to, of type `ty`.
    fn assignedAs(t: *Translation, node: Node.Index, result: Value, ty: Type) Error!Value {
        if (hasUnknown(result.ty) or hasUnknown(ty)) return t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
        if (!result.coerces(ty)) return t.unsupportedAt(t.source.tree.nodeMainToken(node), "'{s}' where '{s}' is expected", .{ result.ty.name(), ty.name() });
        return .{ .operand = result.operand, .ty = ty };
    }

    /// Whether the assignment to `lhs` assigns a variable of a file or type,
    /// a part of one or what one points at.
    fn globalAssigned(t: *Translation, lhs: Node.Index) Allocator.Error!bool {
        const tree = t.source.tree;
        var root = lhs;
        while (true) root = switch (tree.nodeTag(root)) {
            .field_access, .grouped_expression, .unwrap_optional => tree.nodeData(root).node_and_token[0],
            .array_access => tree.nodeData(root).node_and_node[0],
            .deref => tree.nodeData(root).node,
            .identifier => break,
            else => return false,
        };
        if (t.source.ghost) return false;
        const token = tree.nodeMainToken(root);
        return t.localIndex(tree.tokenSlice(token)) == null and try t.declaredAt(token) != null;
    }

    /// `lhs = rhs`, or `lhs op= rhs` if `op` is given, where `lhs` is
    /// `globalAssigned`: zct keeps nothing about variables, so only memory
    /// changes, which may be the variable's own.
    fn globalWrite(t: *Translation, node: Node.Index, lhs: Node.Index, rhs: Node.Index, op: ?Op) Error!void {
        // For its claims, such as that an index is in bounds.
        const old = try t.expression(lhs);
        const value = if (op) |o|
            try t.assignedAs(node, try t.operationOn(node, o, old, lhs, rhs, try t.compoundText(node, lhs, rhs)), old.ty)
        else
            try t.expressionAs(rhs, old.ty, .plain);
        if (try t.ruledPath(lhs)) |w| _ = try t.changed(node, lhs, w.old, w.structs, w.names, value, try t.refineValue(if (op == null) rhs else lhs, value, old.ty), true);
        try t.written(old.ty);
    }

    /// What the compound assignment `node` of `rhs` to `lhs` computes, as
    /// messages give it: `x + 1` for `x += 1`.
    fn compoundText(t: *Translation, node: Node.Index, lhs: Node.Index, rhs: Node.Index) Allocator.Error![]const u8 {
        const operator = t.source.tree.tokenSlice(t.source.tree.nodeMainToken(node));
        return std.fmt.allocPrint(t.file.arena, "{s} {s} {s}", .{ t.text(lhs), operator[0 .. operator.len - 1], t.text(rhs) });
    }

    /// Notes that zct assumes that the operation at `token` on a value of
    /// the opaque type `ty` does not trap.
    fn assumeSafe(t: *Translation, token: Ast.TokenIndex, ty: Type) Allocator.Error!void {
        if (t.source.ghost or t.source.unit != t.file.index) return;
        var name = ty.name();
        const part = "a part of '";
        while (std.mem.startsWith(u8, name, part)) name = name[part.len .. name.len - 1];
        try t.file.output.unread.put(t.file.arena, t.offset(token), try t.file.arena.dupe(u8, name));
    }

    /// The outermost array, or pointer to one, an element of which `lhs` is
    /// or is a part of; null if there is none.
    fn arrayAssigned(t: *Translation, lhs: Node.Index) Allocator.Error!?Node.Index {
        const tree = t.source.tree;
        var array: ?Node.Index = null;
        var root = lhs;
        while (true) switch (tree.nodeTag(root)) {
            .field_access => root = tree.nodeData(root).node_and_token[0],
            .array_access => {
                const base = tree.nodeData(root).node_and_node[0];
                const ty = try t.staticType(base) orelse return array;
                if (ty != .array and (ty != .pointer or ty.pointer.child.* != .array)) return array;
                array = base;
                root = base;
            },
            else => return array,
        };
    }

    /// Evaluates `lhs = rhs`, or `lhs op= rhs`, where `lhs` is an element of
    /// an array of type `ty` or a part of one, and gives the array after
    /// it: any array, of which only the element assigned is known.
    fn elementAssigned(t: *Translation, node: Node.Index, lhs: Node.Index, rhs: Node.Index, op: ?Op, ty: Type) Error!Value {
        const tree = t.source.tree;
        // For its claims, such as that an index is in bounds.
        const old = try t.expression(lhs);
        const value = if (op) |o| value: {
            const claim = try t.compoundText(node, lhs, rhs);
            break :value try t.assignedAs(node, try t.operationOn(node, o, old, lhs, rhs, claim), old.ty);
        } else try t.expressionAs(rhs, old.ty, .plain);
        const whole = try t.ruledPath(lhs);
        const item = if (whole) |w| try t.changed(node, lhs, w.old, w.structs, w.names, value, try t.refineValue(if (op == null) rhs else lhs, value, old.ty), true) else null;
        const array = try t.anyValue(ty, "_");
        if (whole) |w| if (tree.nodeTag(w.root) == .array_access and item.?.ty.same(ty.array.elem.*)) {
            const i = try t.expressionAs(tree.nodeData(w.root).node_and_node[1], .{ .int = usize_type }, .plain);
            _ = try t.notePart(array.operand, .{ .element = .{ .version = null, .index = i.operand } }, item.?);
        };
        if (tree.nodeTag(lhs) == .array_access and old.ty.same(ty.array.elem.*)) {
            const i = try t.expressionAs(tree.nodeData(lhs).node_and_node[1], .{ .int = usize_type }, .plain);
            _ = try t.notePart(array.operand, .{ .element = .{ .version = null, .index = i.operand } }, value);
        }
        return array;
    }

    /// The record `old`, a value of `structs[0]`, with the field at the
    /// path `names` replaced by `leaf`: the struct of each field on the
    /// path follows in `structs`.
    fn rebuilt(t: *Translation, old: Term, structs: []const Type.Container, names: []const []const u8, leaf: Term) Allocator.Error!Term {
        const members = try t.membersOf(.{ .structure = structs[0] });
        const fields = try t.c.arena.alloc(core.Field, members.len);
        for (members, fields) |f, *field| {
            const kept = try t.c.field(old, f.name);
            field.* = .{ .name = f.name, .term = if (!std.mem.eql(u8, f.name, names[0]))
                kept
            else if (names.len == 1)
                leaf
            else
                try t.rebuilt(kept, structs[1..], names[1..], leaf) };
        }
        return t.c.record(fields);
    }

    fn assignee(t: *Translation, node: Node.Index) Error!usize {
        const tree = t.source.tree;
        if (tree.nodeTag(node) != .identifier) return t.unsupported(node);
        const token = tree.nodeMainToken(node);
        const name = tree.tokenSlice(token);
        const index = t.localIndex(name) orelse return t.undeclared(node);
        const local = t.locals.items[index];
        if (t.source.ghost and !local.ghost) return t.failAt(token, "ghost code cannot assign the real variable '{s}'", .{name});
        if (!local.mutable) return t.unsupportedAt(token, "assignment to '{s}'", .{name});
        return index;
    }

    /// The latest local called `name` that the code being translated sees:
    /// real code does not see ghost ones.
    pub fn localIndex(t: *Translation, name: []const u8) ?usize {
        return t.localSeen(name, t.source.ghost);
    }

    /// The latest local called `name` that real code sees, or ghost code
    /// if `ghost`.
    fn localSeen(t: *Translation, name: []const u8, ghost: bool) ?usize {
        var i = t.locals.items.len;
        while (i > t.base) {
            i -= 1;
            const local = t.locals.items[i];
            if (local.ghost and !ghost) continue;
            if (std.mem.eql(u8, local.name, name)) return i;
        }
        return null;
    }

    /// The identifier `node`, which names no local that the code sees: an
    /// error as Zig's if only ghost code declares it, since the Zig
    /// compiler never sees that declaration, or else unsupported.
    fn undeclared(t: *Translation, node: Node.Index) Error {
        const tree = t.source.tree;
        const token = tree.nodeMainToken(node);
        const name = tree.tokenSlice(token);
        for (t.locals.items) |local| {
            if (local.ghost and std.mem.eql(u8, local.name, name)) return t.failAt(token, "use of undeclared identifier '{s}'", .{name});
        }
        return t.unsupported(node);
    }

    /// What the `break` or `continue` `node`, followed by `rest`, leaves:
    /// the innermost loop, or the loop or block called `label`.
    fn exited(t: *Translation, rest: *const Frame, label: ?Ast.TokenIndex, node: Node.Index) Error!Exited {
        const tree = t.source.tree;
        const name = if (label) |token| tree.tokenSlice(token) else null;
        var f: ?*const Frame = rest;
        while (f) |frame| {
            if (frame.block) |b| if (name != null and b.label != null and std.mem.eql(u8, b.label.?, name.?)) return .{ .block = frame };
            const back = frame.back orelse {
                f = frame.next;
                continue;
            };
            const n = name orelse return .{ .loop = back.loop };
            if (back.loop.label) |l| if (std.mem.eql(u8, l, n)) return .{ .loop = back.loop };
            f = back.loop.rest;
        }
        const token = label orelse return t.unsupported(node);
        return t.unsupportedAt(token, "'{s}' to label '{s}'", .{ tree.tokenSlice(tree.nodeMainToken(node)), name.? });
    }

    /// The `while` or `for` loop `node`, followed by `rest`, as a call of a
    /// local recursive function over the locals the loop assigns (design
    /// D3). The function's parameters are those locals, each with the range
    /// of its type, the iteration counter, and a proof of each invariant;
    /// its body runs an iteration and calls the function again, or runs the
    /// loop's `else` and then `rest`, or, where the loop yields a value, goes
    /// on after the split `yields`. So a local the loop assigns keeps only
    /// the range of its type and the invariants at the loop's head. A labeled
    /// `switch` that a `continue` names is such a loop too, over what it
    /// tests as well, and each of its prongs that ends goes on with `rest`.
    fn loop(t: *Translation, node: Node.Index, rest: *const Frame, yields: ?*const Yield) Error!Term {
        const tree = t.source.tree;
        const first = tree.firstToken(node);
        const main = tree.nodeMainToken(node);
        if (t.source.ghost) return t.unsupportedAt(main, "'{s}' loop in ghost code", .{tree.tokenSlice(main)});
        const usize_ty: Type = .{ .int = usize_type };

        var label: ?Ast.TokenIndex = null;
        var then_expr: Node.Index = undefined;
        var else_expr: ?Node.Index = null;
        var cond_expr: ?Node.Index = null;
        var cont_expr: ?Node.Index = null;
        var cond_capture: ?Ast.TokenIndex = null;
        var error_capture: ?Ast.TokenIndex = null;
        var for_inputs: []const Node.Index = &.{};
        var capture: Ast.TokenIndex = undefined;
        var tested: ?usize = null;
        if (tree.fullSwitch(node)) |full| {
            label = full.label_token;
            then_expr = node;
            const value = try t.expression(full.ast.condition);
            // No Zig name has a space.
            const name = try std.fmt.allocPrint(t.file.arena, "value of '{s}'", .{tree.tokenSlice(full.label_token.?)});
            tested = t.locals.items.len;
            try t.locals.append(t.c.arena, .{ .name = name, .value = .{ .operand = value.operand, .ty = value.ty }, .mutable = true });
        } else if (tree.fullFor(node)) |full| {
            if (full.inline_token) |token| return t.unsupportedAt(token, "'inline' loop", .{});
            label = full.label_token;
            then_expr = full.ast.then_expr;
            else_expr = full.ast.else_expr.unwrap();
            for_inputs = full.ast.inputs;
            capture = full.payload_token;
        } else {
            const full = tree.fullWhile(node).?;
            if (full.inline_token) |token| return t.unsupportedAt(token, "'inline' loop", .{});
            cond_capture = full.payload_token;
            error_capture = full.error_token;
            label = full.label_token;
            then_expr = full.ast.then_expr;
            else_expr = full.ast.else_expr.unwrap();
            cond_expr = full.ast.cond_expr;
            cont_expr = full.ast.cont_expr.unwrap();
        }

        var invariants: std.ArrayList(Invariant) = .empty;
        var measure: ?Expr = null;
        for (t.file.blocks) |block| {
            if (block.token != first or block.start < t.start or block.start >= t.end) continue;
            const word = block.word orelse continue;
            if (word == .ignore) continue;
            const at = wordOffset(t.file.tree.source, block.start);
            // A malformed block keeps the function from being translated.
            const e = block.text orelse continue;
            const expr: Expr = .{ .tree = e.tree, .base = e.base, .node = e.node, .unit = t.file.index };
            switch (word) {
                .invariant => try invariants.append(t.c.arena, .{ .capture = block.capture, .expr = expr }),
                .decreases => {
                    if (measure != null) {
                        return t.refuse(at, "unsupported construct: a second 'decreases'", .{}, false);
                    }
                    measure = expr;
                },
                else => {
                    return t.refuse(at, "unsupported construct: '{t}'", .{word}, false);
                },
            }
        }

        // The locals the loop assigns. Ghost code assigns none.
        var vars: std.ArrayList(usize) = .empty;
        if (tested) |index| try vars.append(t.c.arena, index);
        const last = tree.lastToken(then_expr);
        try t.assignedIn(&vars, first, last);

        // The inputs of a `for` loop, and the number of iterations: the
        // length of the first input that has one, which each other input
        // with a length must have too.
        var inputs: std.ArrayList(Input) = .empty;
        var count: ?Value = null;
        var count_text: []const u8 = "";
        var counter_name: ?[]const u8 = null;
        for (for_inputs) |input| {
            const by_pointer = tree.tokenTag(capture) == .asterisk;
            if (by_pointer) capture += 1;
            const capture_name = tree.tokenSlice(capture);
            const name: ?[]const u8 = if (std.mem.eql(u8, capture_name, "_")) null else capture_name;
            capture += 2;
            var len: ?Value = null;
            var len_text: []const u8 = undefined;
            if (tree.nodeTag(input) == .for_range) {
                const start_node, const end_node = tree.nodeData(input).node_and_opt_node;
                const start = try t.expressionAs(start_node, usize_ty, .plain);
                try inputs.append(t.c.arena, .{ .capture = name, .node = input, .source = .{ .range = start } });
                if (start.operand == .int and start.operand.int == 0 and counter_name == null) counter_name = name;
                if (end_node.unwrap()) |end| {
                    const stop = try t.expressionAs(end, usize_ty, .plain);
                    len_text = try std.fmt.allocPrint(t.file.arena, "{s} - {s}", .{ try t.looseText(end), try operandText(t.file.arena, tree, start_node) });
                    if (start.operand == .int and stop.operand == .int and start.operand.int <= stop.operand.int) {
                        len = .{ .operand = .{ .int = stop.operand.int - start.operand.int }, .ty = usize_ty };
                    } else {
                        const h = try t.holeAt(tree.firstToken(input), "{s} <= {s}", .{ try t.looseText(start_node), try t.looseText(end) }, "range start after end");
                        _ = try t.bind(.let, .zero, "_", try t.c.ann(h, try t.call(.le, &.{ try t.ref(start.operand), try t.ref(stop.operand) })));
                        len = .{ .operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.sub, &.{ try t.ref(stop.operand), try t.ref(start.operand) })) }, .ty = usize_ty };
                    }
                }
            } else {
                var items = try t.expression(input);
                if (try t.arraySlice(input, items)) |slice| items = slice;
                if (items.ty == .unknown) {
                    len = try t.anyValue(usize_ty, try std.fmt.allocPrint(t.file.arena, "{s}.len", .{t.text(input)}));
                    if (for_inputs.len == 1) count = len;
                    try inputs.append(t.c.arena, .{ .capture = name, .node = input, .source = .{ .unread = items } });
                    // Zig checks that the lengths are equal.
                    if (for_inputs.len > 1) try t.assumeSafe(tree.firstToken(input), items.ty);
                    continue;
                }
                len = try t.length(items) orelse return t.unsupportedAt(tree.firstToken(input), "'for' over '{s}'", .{items.ty.name()});
                len_text = try std.fmt.allocPrint(t.file.arena, "{s}.len", .{t.text(input)});
                if (by_pointer and items.ty != .slice) return t.unsupportedAt(capture - 1, "pointer capture", .{});
                try inputs.append(t.c.arena, .{ .capture = name, .node = input, .source = if (by_pointer) .{ .pointers = items } else .{ .items = items } });
            }
            const l = len orelse continue;
            const c = count orelse {
                count = l;
                count_text = len_text;
                continue;
            };
            if (c.operand == .int and l.operand == .int and c.operand.int == l.operand.int) continue;
            const h = try t.holeAt(tree.firstToken(input), "{s} == {s}", .{ len_text, count_text }, "unequal lengths");
            _ = try t.bind(.let, .zero, "_", try t.c.ann(h, try t.intEq(try t.ref(l.operand), try t.ref(c.operand))));
        }
        if (for_inputs.len > 0 and count == null) for (inputs.items) |input| {
            if (input.source == .unread) {
                count = try t.anyValue(usize_ty, try std.fmt.allocPrint(t.file.arena, "{s}.len", .{t.text(input.node)}));
                break;
            }
        };
        if (for_inputs.len > 0 and count == null) return t.unsupportedAt(main, "'for' loop over unbounded ranges only", .{});
        if (counter_name == null) for (invariants.items) |inv| {
            counter_name = inv.capture orelse continue;
            break;
        };

        try t.memoryIn(&vars, tree, first, last);
        try t.invariantFacts(invariants.items);

        // The function's type, from its parameters, and its measure.
        const d = t.depth();
        const entry = try t.c.arena.dupe(Local, t.locals.items);
        const counter_text = counter_name orelse try t.counterName();
        const bounds = try t.boundsIn(vars.items, first, last);
        const counter = try t.loopParams(vars.items, count, bounds, invariants.items, counter_text);
        var loop_ty = t.return_motive;
        var i = t.binders.items.len;
        while (i > d) {
            i -= 1;
            const b = t.binders.items[i];
            loop_ty = try t.c.pi(b.multiplicity, b.name, b.term, loop_ty);
        }
        var measure_term: ?Term = null;
        if (measure) |m| {
            const a = try t.atom(m, t.locals.items, t.depth());
            if (a.float != null) return t.unsupportedIn(m, m.tree.firstToken(m.node), "'decreases' of a float", .{});
            measure_term = a.term;
        } else if (count) |c| {
            measure_term = try t.call(.sub, &.{ try t.ref(c.operand), try t.ref(.{ .level = counter }) });
        }
        if (measure_term) |*m| {
            i = t.binders.items.len;
            while (i > d) {
                i -= 1;
                m.* = try t.c.lambda(t.binders.items[i].name, m.*);
            }
        }
        t.unbind(d);
        t.locals.clearRetainingCapacity();
        try t.locals.appendSlice(t.c.arena, entry);

        // The function's body, under the function itself.
        const name = if (label) |token| tree.tokenSlice(token) else "loop";
        const self = try t.bind(.lambda, .many, name, loop_ty);
        const head_counter = try t.loopParams(vars.items, count, bounds, invariants.items, counter_text);
        const params_end = t.binders.items.len;
        try t.assignedRules(vars.items);
        try t.invariantFacts(invariants.items);
        const end = t.offset(last);
        const l = try t.c.arena.create(Loop);
        const cont = try t.framePointer(.{
            .statements = if (cont_expr) |e| try t.one(e) else &.{},
            .next = null,
            .back = .{ .loop = l, .via = .{ .offset = end, .kind = .end } },
        });
        l.* = .{
            .label = if (label) |token| tree.tokenSlice(token) else null,
            .rest = rest,
            .cont = cont.statements,
            .yields = yields,
            .self = self,
            .vars = vars.items,
            .counter = head_counter,
            .count = count,
            .head = try t.c.arena.dupe(Local, t.locals.items),
            .invariants = invariants.items,
            .bounds = bounds,
            .measure = measure,
            .end = end,
            .body = .{ .statements = try t.one(then_expr), .next = cont },
            .inputs = inputs.items,
            .tested = tested,
        };
        t.loops += 1;
        const iterate = try t.kPointer(.{ .iteration = l });
        const exit = try t.kPointer(if (yields != null and else_expr != null)
            .{ .arm = .{ .node = else_expr.?, .to = yields.? } }
        else
            .{ .frame = .{ .statements = if (else_expr) |e| try t.one(e) else &.{}, .next = rest } });
        var body = if (tested) |index| body: {
            const step = t.step;
            defer t.step = step;
            const end_ = try t.framePointer(.{
                .statements = &.{},
                .next = if (yields) |y| y.step.rest else rest,
                .then = if (yields) |y| try t.kPointer(.{ .ended = y }) else null,
                .block = .{ .label = l.label, .yields = yields, .again = l },
            });
            if (yields != null) t.step.rest = end_;
            break :body try t.prongsOf(node, if (yields) |y| .{ .split = y } else .{ .statement = end_ }, t.locals.items[index].value);
        } else if (cond_expr) |cond| if (cond_capture) |token|
            try t.guard(try t.kPointer(.{ .captured = .{ .node = cond, .capture = token, .err = error_capture, .yes = iterate, .no = exit } }))
        else
            try t.branch(.{ .expr = cond }, iterate, exit, t.return_motive) else try t.decide(.{ .decide = .decideLt, .a = .{ .operand = .{ .level = head_counter }, .ty = usize_ty }, .b = count.? }, iterate, exit, t.return_motive);
        body = try t.close(params_end, body);
        i = t.binders.items.len;
        while (i > d + 1) {
            i -= 1;
            std.debug.assert(t.binders.items[i].kind == .lambda);
            body = try t.c.lambda(t.binders.items[i].name, body);
        }
        const rec = try t.c.rec(name, loop_ty, measure_term, body);
        t.unbind(d);
        t.locals.clearRetainingCapacity();
        try t.locals.appendSlice(t.c.arena, entry);
        t.loops -= 1;

        var term = rec;
        const zero: Value = .{ .operand = .{ .int = 0 }, .ty = usize_ty };
        for (try t.loopArgs(l, zero, .{ .offset = t.offset(first), .kind = .entry })) |arg| term = try t.c.app(term, arg);
        return term;
    }

    /// The bounds of the locals `vars` in the loop whose tokens are `first`
    /// to `last`. The operand of `+=` and `-=` has the local's type, so it is
    /// not negative, and Zig checks that the result fits.
    fn boundsIn(t: *Translation, vars: []const usize, first: Ast.TokenIndex, last: Ast.TokenIndex) Allocator.Error![]const Bound {
        const tree = t.file.tree;
        var bounds: std.ArrayList(Bound) = .empty;
        for (vars) |index| {
            const local = t.locals.items[index];
            // Code may write a local whose address is taken in other ways.
            if (local.value.ty != .int or local.value.ty.int.min < 0 or local.address != null) continue;
            var grows: ?bool = null;
            const steady = steady: for (first..last) |token| {
                for (try t.assignedAt(@intCast(token))) |lhs| {
                    if (t.localUnder(lhs) != index) continue;
                    const up = switch (tree.nodeTag(t.file.operators[token].unwrap().?)) {
                        .assign_add, .assign_add_sat => true,
                        .assign_sub, .assign_sub_sat => false,
                        else => break :steady false,
                    };
                    if (grows != null and grows.? != up) break :steady false;
                    grows = up;
                }
            } else true;
            if (steady) if (grows) |up| try bounds.append(t.c.arena, .{ .local = index, .entry = local.value.operand, .grows = up });
        }
        return bounds.items;
    }

    /// Appends to `vars`, once each, the mutable locals that the tokens
    /// `first` to `last` assign, or a part of which they assign.
    fn assignedIn(t: *Translation, vars: *std.ArrayList(usize), first: Ast.TokenIndex, last: Ast.TokenIndex) Allocator.Error!void {
        var token = first;
        while (token < last) : (token += 1) {
            for (try t.assignedAt(token)) |lhs| {
                const index = t.localUnder(lhs) orelse continue;
                if (!t.locals.items[index].mutable) continue;
                if (std.mem.indexOfScalar(usize, vars.items, index) == null) try vars.append(t.c.arena, index);
            }
        }
    }

    /// What the assignment whose operator is `token` assigns to, but for the
    /// names it declares; nothing if `token` is no such operator.
    fn assignedAt(t: *Translation, token: Ast.TokenIndex) Allocator.Error![]const Node.Index {
        const tree = t.file.tree;
        const node = t.file.operators[token].unwrap() orelse return &.{};
        const tag = tree.nodeTag(node);
        if (isAssignmentNode(tag)) return t.c.arena.dupe(Node.Index, &.{tree.nodeData(node).node_and_node[0]});
        if (tag != .assign_destructure) return &.{};
        var list: std.ArrayList(Node.Index) = .empty;
        for (tree.assignDestructure(node).ast.variables) |variable| {
            if (tree.fullVarDecl(variable) == null) try list.append(t.c.arena, variable);
        }
        return list.items;
    }

    /// Appends to `vars`, once each, what the loop whose tokens are `first`
    /// to `last` of `tree` may change besides the locals it assigns: if it
    /// may write to memory, every memory and every escaped local. Each
    /// mutable local `x` whose address `&x` it takes, or that is the
    /// receiver of a method call `x.f(`, which may take it, escapes from
    /// the loop's start, since a later pass may write through the pointer
    /// an earlier one kept. Whether it writes is judged
    /// from its tokens alone, erring towards yes: an assignment to an
    /// element, to `p.*`, to a field of either or of what a pointer points
    /// at, or to an escaped local, `@memcpy`, `@memmove`, or a call of a function that
    /// may write through its arguments. Invariants never read memory, so
    /// memory first read in the loop needs no parameter.
    fn memoryIn(t: *Translation, vars: *std.ArrayList(usize), tree: Ast, first: Ast.TokenIndex, last: Ast.TokenIndex) Allocator.Error!void {
        t.ahead = .{ first, last };
        defer t.ahead = null;
        var token = first;
        while (token < last) : (token += 1) {
            // What `&x` or a call with the receiver `x` points at is `x`
            // or a part of it, unless that is behind a pointer; if code
            // may write there, the loop writes and `x` joins the loop's
            // variables below.
            const node = t.file.operators[token].unwrap() orelse continue;
            const operand = switch (tree.nodeTag(node)) {
                .address_of => tree.nodeData(node).node,
                // `@field(x, name)`, which code may write.
                .builtin_call_two, .builtin_call_two_comma => tree.nodeData(node).opt_node_and_opt_node[0].unwrap() orelse continue,
                // A slice of an array points at the array.
                .slice_open, .slice, .slice_sentinel => sliced: {
                    const sliced = tree.fullSlice(node).?.ast.sliced;
                    if (try t.staticType(sliced)) |ty| if (ty != .array) continue;
                    break :sliced sliced;
                },
                .call_one, .call_one_comma, .call, .call_comma => try t.receiverAhead(node) orelse continue,
                else => continue,
            };
            const index = t.localUnder(operand) orelse continue;
            const local = &t.locals.items[index];
            if (!local.mutable or local.address != null) continue;
            const k = t.newVersion();
            try t.addresses.put(t.c.arena, k, local.name);
            local.address = k;
        }
        // `if (x) |*y|`, `while` and the prong of a `switch` take the address
        // of a local too. zct does not look for which one.
        token = first;
        while (token < last) : (token += 1) {
            if (tree.tokenTag(token) != .pipe or tree.tokenTag(token + 1) != .asterisk) continue;
            if (captures_items: {
                if (tree.tokenTag(token - 1) != .r_paren) break :captures_items false;
                var at = token - 1;
                var open: usize = 1;
                while (open > 0) {
                    at -= 1;
                    switch (tree.tokenTag(at)) {
                        .r_paren => open += 1,
                        .l_paren => open -= 1,
                        else => {},
                    }
                }
                break :captures_items tree.tokenTag(at - 1) == .keyword_for;
            }) continue;
            for (t.locals.items) |*local| {
                if (!local.mutable or local.address != null or local.memory != null) continue;
                const k = t.newVersion();
                try t.addresses.put(t.c.arena, k, local.name);
                local.address = k;
            }
        }
        var writes = false;
        token = first;
        while (token < last) : (token += 1) {
            switch (tree.tokenTag(token)) {
                .builtin => for ([_][]const u8{ "@memcpy", "@memmove", "@memset" }) |name| {
                    if (std.mem.eql(u8, tree.tokenSlice(token), name)) writes = true;
                },
                .identifier => if (tree.tokenTag(token + 1) == .l_paren) {
                    if (tree.tokenTag(token - 1) != .keyword_fn and try t.callMayWrite(token)) writes = true;
                },
                else => for (try t.assignedAt(token)) |lhs| {
                    if (try t.assignsMemory(lhs)) writes = true;
                },
            }
        }
        if (!writes) return;
        for (t.locals.items, 0..) |local, index| {
            if (local.memory == null and local.address == null) continue;
            if (std.mem.indexOfScalar(usize, vars.items, index) == null) try vars.append(t.c.arena, index);
        }
    }

    /// Whether the call whose callee's last name is `token` may write
    /// through its arguments: through a parameter whose type, with each
    /// `comptime T: type` parameter bound to its argument, may be written
    /// through, or whose type zct cannot tell, `anytype` included. A method
    /// whose receiver's type is not yet known may write.
    fn callMayWrite(t: *Translation, token: Ast.TokenIndex) Allocator.Error!bool {
        const tree = t.file.tree;
        const node = t.file.operators[token + 1].unwrap() orelse return true;
        var call_buffer: [1]Node.Index = undefined;
        const full = tree.fullCall(&call_buffer, node) orelse return true;
        const receiver = try t.receiverOf(full.ast.fn_expr);
        const f = switch (try t.targetOf(full.ast.fn_expr, receiver) orelse return true) {
            .function => |f| f,
            .gap => return true,
        };
        const args = if (receiver) |r| try std.mem.concat(t.c.arena, Node.Index, &.{ &.{r.node}, full.ast.params }) else full.ast.params;
        var own: std.ArrayList(TypeBinding) = .empty;
        try own.appendSlice(t.c.arena, f.args);
        const decl_source = try t.sourceOf(f.unit);
        const decl_tree = decl_source.tree;
        var buffer: [1]Node.Index = undefined;
        const proto = decl_tree.fullFnProto(&buffer, f.decl).?;
        var it = proto.iterate(&decl_tree);
        var i: usize = 0;
        while (it.next()) |param| : (i += 1) {
            if (i == args.len) return true;
            const param_name = if (param.name_token) |name| decl_tree.tokenSlice(name) else "_";
            if (typeParameter(decl_tree, param)) {
                const ty = try t.typeOf(args[i]);
                try own.append(t.c.arena, .{ .name = param_name, .ty = ty, .kind = .type });
                continue;
            }
            const type_expr = param.type_expr orelse return true;
            const ty = try t.declType(decl_source, &own, type_expr);
            if (try t.mayWrite(ty)) return true;
            try own.append(t.c.arena, .{ .name = param_name, .ty = ty, .kind = .value });
        }
        return false;
    }

    /// The receiver of the call `node`, if it is a method call that may
    /// take the receiver's address.
    fn receiverAhead(t: *Translation, node: Node.Index) Allocator.Error!?Node.Index {
        const tree = t.file.tree;
        var call_buffer: [1]Node.Index = undefined;
        const fn_expr = tree.fullCall(&call_buffer, node).?.ast.fn_expr;
        if (tree.nodeTag(fn_expr) != .field_access or try t.namedContainer(tree.nodeData(fn_expr).node_and_token[0]) != null) return null;
        const lhs = tree.nodeData(fn_expr).node_and_token[0];
        const receiver = try t.receiverOf(fn_expr) orelse return lhs;
        const f = switch (try t.targetOf(fn_expr, receiver) orelse return lhs) {
            .function => |f| f,
            .gap => return lhs,
        };
        const source = try t.sourceOf(f.unit);
        var buffer: [1]Node.Index = undefined;
        const proto = source.tree.fullFnProto(&buffer, f.decl).?;
        var it = proto.iterate(&source.tree);
        const type_expr = (it.next() orelse return lhs).type_expr orelse return lhs;
        var own: std.ArrayList(TypeBinding) = .empty;
        try own.appendSlice(t.c.arena, f.args);
        return switch (try t.declType(source, &own, type_expr)) {
            .pointer, .unknown => lhs,
            else => null,
        };
    }

    /// The local that the expression `node` names, or whose part it may
    /// name, erring towards yes.
    fn localUnder(t: *Translation, node: Node.Index) ?usize {
        const tree = t.source.tree;
        var root = node;
        while (true) root = switch (tree.nodeTag(root)) {
            .field_access, .grouped_expression, .unwrap_optional => tree.nodeData(root).node_and_token[0],
            .array_access => tree.nodeData(root).node_and_node[0],
            .identifier => return t.localSeen(tree.tokenSlice(tree.nodeMainToken(root)), false),
            else => return null,
        };
    }

    /// Whether the loop that `ahead` holds declares `name`: after `const`,
    /// `var`, `|`, `*` or `,`, which may be another use of it.
    fn declaredAhead(t: *Translation, name: []const u8) bool {
        const range = t.ahead orelse return false;
        const tree = t.file.tree;
        var token = range[0];
        while (token <= range[1]) : (token += 1) {
            if (tree.tokenTag(token) != .identifier or !std.mem.eql(u8, tree.tokenSlice(token), name)) continue;
            switch (tree.tokenTag(token - 1)) {
                .keyword_const, .keyword_var, .pipe, .asterisk, .comma => return true,
                else => {},
            }
        }
        return false;
    }

    /// The type of the expression `node`, where it follows from its names
    /// alone, without translating it: of a local, and of a field, an
    /// element, a payload, what a pointer points at or a call's result.
    /// Provisional name.
    pub fn staticType(t: *Translation, node: Node.Index) Allocator.Error!?Type {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (t.declaredAhead(name)) return null;
                const index = t.localIndex(name) orelse return null;
                return t.locals.items[index].value.ty;
            },
            .grouped_expression => return t.staticType(tree.nodeData(node).node_and_token[0]),
            .unwrap_optional => return switch (try t.staticType(tree.nodeData(node).node_and_token[0]) orelse return null) {
                .optional => |o| o.child.*,
                else => null,
            },
            .deref => return switch (try t.staticType(tree.nodeData(node).node) orelse return null) {
                .pointer => |p| p.child.*,
                else => null,
            },
            .@"try" => return switch (try t.staticType(tree.nodeData(node).node) orelse return null) {
                .error_union => |e| e.payload.*,
                else => null,
            },
            .array_access => return switch (try t.staticType(tree.nodeData(node).node_and_node[0]) orelse return null) {
                .slice => |s| s.elem.*,
                .array => |a| a.elem.*,
                else => null,
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                var outer = try t.staticType(lhs) orelse return null;
                if (outer == .pointer) outer = outer.pointer.child.*;
                const name = tree.tokenSlice(field);
                return switch (outer) {
                    .structure, .tagged_union => (memberNamed(try t.membersOf(outer), name) orelse return null).ty.*,
                    .slice, .array => if (std.mem.eql(u8, name, "len")) .{ .int = usize_type } else null,
                    else => null,
                };
            },
            .call_one, .call_one_comma, .call, .call_comma => {
                const ret = try t.calledType(node) orelse return null;
                return if (ret == .unknown and ret.unknown.node == null) null else ret;
            },
            else => return null,
        }
    }

    /// The type of the result of the call `node`, by its callee's
    /// declaration, or null if zct does not find it. It translates nothing.
    fn calledType(t: *Translation, node: Node.Index) Allocator.Error!?Type {
        var buffer: [1]Node.Index = undefined;
        const full = t.source.tree.fullCall(&buffer, node).?;
        const receiver = try t.receiverOf(full.ast.fn_expr);
        const f = switch (try t.targetOf(full.ast.fn_expr, receiver) orelse return null) {
            .function => |f| f,
            .gap => return null,
        };
        return (try t.signatureOf(f, receiver, full.ast.params) orelse return null).ret;
    }

    /// The types of the parameters that the arguments `params_` of a call of
    /// `f`, after its `receiver`, are for, null for one that no declaration
    /// tells, and of its result. Null if the call does not fit `f`. It
    /// translates nothing.
    pub fn signatureOf(t: *Translation, f: Target.Function, receiver: ?Receiver, params_: []const Node.Index) Allocator.Error!?struct { params: []const ?Type, ret: Type } {
        const source = try t.sourceOf(f.unit);
        const tree = source.tree;
        const args = if (receiver) |r| try std.mem.concat(t.c.arena, Node.Index, &.{ &.{r.node}, params_ }) else params_;
        const types = try t.c.arena.alloc(?Type, args.len);
        var own: std.ArrayList(TypeBinding) = .empty;
        try own.appendSlice(t.c.arena, f.args);
        var buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, f.decl).?;
        var it = proto.iterate(&tree);
        var i: usize = 0;
        while (it.next()) |param| : (i += 1) {
            if (i == args.len) return null;
            types[i] = null;
            const name = if (param.name_token) |token| tree.tokenSlice(token) else "_";
            if (typeParameter(tree, param)) {
                try own.append(t.c.arena, .{ .name = name, .ty = try t.typeOf(args[i]), .kind = .type });
                continue;
            }
            const ty = if (param.type_expr) |type_expr|
                try t.declType(source, &own, type_expr)
            else if (receiver != null and i == 0) receiver.?.ty else try t.staticType(args[i]) orelse continue;
            types[i] = ty;
            try own.append(t.c.arena, .{ .name = name, .ty = ty, .kind = .value });
        }
        if (i != args.len) return null;
        const ret = proto.ast.return_type.unwrap() orelse return null;
        return .{ .params = types, .ret = try t.inferredErrors(tree, ret, try t.declType(source, &own, ret)) };
    }

    /// The receiver of a call of `fn_expr`, `x` of `x.f`, if it is a
    /// method call: what is before the `.` is a value and not a type or an
    /// `@import`, and its type follows from its names.
    pub fn receiverOf(t: *Translation, fn_expr: Node.Index) Allocator.Error!?Receiver {
        const tree = t.source.tree;
        if (tree.nodeTag(fn_expr) != .field_access) return null;
        const lhs = tree.nodeData(fn_expr).node_and_token[0];
        if (try t.namedContainer(lhs) != null) return null;
        return .{ .node = lhs, .ty = try t.staticType(lhs) orelse return null };
    }

    /// What a call of `fn_expr` calls, where `receiver` is the call's, if it
    /// has one. Null if that is a method and its receiver's type is not
    /// known.
    pub fn targetOf(t: *Translation, fn_expr: Node.Index, receiver: ?Receiver) Allocator.Error!?Target {
        const tree = t.source.tree;
        const named: ?Named = switch (tree.nodeTag(fn_expr)) {
            .identifier => named: {
                const token = tree.nodeMainToken(fn_expr);
                // A local that holds a function.
                if (t.localIndex(tree.tokenSlice(token)) != null) return .{ .gap = .unread };
                break :named try t.functionNamed(fn_expr);
            },
            .field_access => named: {
                const lhs, const token = tree.nodeData(fn_expr).node_and_token;
                if (t.unresolvedImportAt(tree, token)) |import| return .{ .gap = .{ .import = import } };
                if (receiver) |r| {
                    const ty = if (r.ty == .pointer) r.ty.pointer.child.* else r.ty;
                    const c = switch (ty) {
                        .structure, .enumeration, .tagged_union => |c| c,
                        .unknown => |u| try t.unreadContainer(u) orelse break :named null,
                        else => break :named null,
                    };
                    break :named try t.followed(try t.memberOf(c, tree.tokenSlice(token)) orelse return .{ .gap = if (c.table()) .std else .unread });
                }
                const ty = try t.namedContainer(lhs) orelse return null;
                if (try t.functionNamed(fn_expr)) |named| break :named named;
                return .{ .gap = if (ty == .structure and ty.structure.table()) .std else .unread };
            },
            else => null,
        };
        switch (named orelse return .{ .gap = .unread }) {
            .std => |path| {
                if (t.file.table.function(try t.namesUnderStd(path))) |decl| return .{ .function = .{ .unit = Table.std_unit, .decl = decl, .args = &.{} } };
                const found = try t.followed(try t.libraryMember(path) orelse return .{ .gap = .std }) orelse return .{ .gap = .std };
                if (found == .std) return .{ .gap = .std };
                return .{ .function = .{ .unit = found.declared.unit, .decl = found.declared.decl, .args = found.declared.args } };
            },
            .declared => |d| return .{ .function = .{ .unit = d.unit, .decl = d.decl, .args = d.args } },
        }
    }

    /// Whether an assignment to `lhs` in a loop that is not translated yet
    /// may write to memory: it does not if it assigns a local whose address
    /// nothing took, or a part of one.
    fn assignsMemory(t: *Translation, lhs: Node.Index) Allocator.Error!bool {
        const tree = t.file.tree;
        var root = lhs;
        while (true) root = switch (tree.nodeTag(root)) {
            .field_access, .grouped_expression, .unwrap_optional => tree.nodeData(root).node_and_token[0],
            .array_access => tree.nodeData(root).node_and_node[0],
            .identifier => break,
            else => return true,
        };
        const name = tree.tokenSlice(tree.nodeMainToken(root));
        if (std.mem.eql(u8, name, "_")) return false;
        // A local that the loop declares may hold a pointer. One that it
        // seems to declare may be an outer one, as in `|_| x = 1`.
        const ahead = t.declaredAhead(name);
        if (ahead and root != lhs) return true;
        const index = try t.localHolding(lhs) orelse return !ahead;
        return t.locals.items[index].address != null;
    }

    /// The name of a loop's counter when no capture or invariant names it:
    /// `n`, or else `n2`, `n3` and so on, the first that no binder in scope,
    /// constant, identifier of the function or name in its annotations
    /// uses, so that the notes never show two values under one name.
    fn counterName(t: *Translation) Allocator.Error![]const u8 {
        var k: u32 = 1;
        while (true) : (k += 1) {
            const name = if (k == 1) "n" else try std.fmt.allocPrint(t.file.arena, "n{d}", .{k});
            if (!t.nameUsed(name)) return name;
        }
    }

    fn nameUsed(t: *Translation, name: []const u8) bool {
        for (t.binders.items) |b| if (std.mem.eql(u8, b.name, name)) return true;
        for (t.constants.items) |c| if (std.mem.eql(u8, c.name, name)) return true;
        const tree = &t.file.tree;
        const first = tree.firstToken(t.node);
        const last = tree.lastToken(t.node);
        if (identifierIn(tree, first, last, name)) return true;
        for (t.file.blocks) |block| {
            if (block.token < first or block.token > last) continue;
            if (block.capture) |capture| if (std.mem.eql(u8, capture, name)) return true;
            const ghost = block.text orelse continue;
            if (identifierIn(&ghost.tree, 0, @intCast(ghost.tree.tokens.len - 1), name)) return true;
        }
        return false;
    }

    /// Binds the parameters of a loop's function: each local of `vars`,
    /// with the range of its type, the iteration counter `name`, at most
    /// `count`, and a proof of each bound and invariant. Points each local of `vars`
    /// at its parameter, and returns the counter's level.
    fn loopParams(t: *Translation, vars: []const usize, count: ?Value, bounds: []const Bound, invariants: []const Invariant, name: []const u8) Error!u32 {
        try t.assignedParams(vars);
        const n: Operand = .{ .level = try t.bind(.lambda, .many, name, try t.c.builtin(.Int)) };
        _ = try t.bind(.lambda, .zero, "_", try t.call(.le, &.{ try t.c.int(0), try t.ref(n) }));
        if (count) |c| _ = try t.bind(.lambda, .zero, "_", try t.call(.le, &.{ try t.ref(n), try t.ref(c.operand) }));
        for (bounds) |b| {
            const now = try t.ref(t.locals.items[b.local].value.operand);
            const entry = try t.ref(b.entry);
            _ = try t.bind(.lambda, .zero, "_", try t.call(.le, &if (b.grows) .{ entry, now } else .{ now, entry }));
        }
        for (invariants) |inv| {
            const scope = try t.withCapture(t.locals.items, inv.capture, .{ .operand = n, .ty = .{ .int = usize_type } });
            _ = try t.bind(.lambda, .zero, "_", try t.proposition(inv.expr, scope, t.depth()));
        }
        return n.level;
    }

    /// `fieldFacts` for what each of `invariants` names now.
    fn invariantFacts(t: *Translation, invariants: []const Invariant) Allocator.Error!void {
        for (invariants) |inv| try t.fieldFacts(inv.expr, t.locals.items, .let);
    }

    /// The arguments of a call of `l`'s function, on the path to the loop's
    /// head that `via` names: each local the loop assigns, with assumed
    /// proofs of its range, the counter `n`, with assumed proofs of its
    /// bounds and those of `l.bounds`, and a hole for each invariant.
    fn loopArgs(t: *Translation, l: *const Loop, n: Value, via: Via) Allocator.Error![]const Term {
        var args: std.ArrayList(Term) = .empty;
        for (l.vars) |index| {
            try args.appendSlice(t.c.arena, try t.assignedArgs(t.locals.items[index].value));
        }
        try args.append(t.c.arena, try t.ref(n.operand));
        try args.append(t.c.arena, try t.assumedHole(via.offset));
        if (l.count != null) try args.append(t.c.arena, try t.assumedHole(via.offset));
        for (l.bounds) |_| try args.append(t.c.arena, try t.assumedHole(via.offset));
        for (l.invariants) |inv| {
            const e = inv.expr;
            try args.append(t.c.arena, try t.holeAtOffset(e.offset(e.tree.firstToken(e.node)), "{s}", .{e.text()}, "loop invariant"));
            t.obligations.items[t.obligations.items.len - 1].via = via;
        }
        return args.items;
    }

    /// An iteration of the loop `l`: binds the captures of a `for` loop,
    /// then runs the body. An item's index is in bounds, since the counter
    /// is less than the number of iterations, each input's length.
    fn iteration(t: *Translation, l: *const Loop) Error!Term {
        const mark = t.binders.items.len;
        const usize_ty: Type = .{ .int = usize_type };
        const n: Operand = .{ .level = l.counter };
        for (l.inputs) |input| {
            const name = input.capture orelse continue;
            const at = t.offset(t.source.tree.firstToken(input.node));
            const value: Value = switch (input.source) {
                .items => |xs| switch (xs.ty) {
                    .slice => |slice| try t.unpack(try t.call(.at, &.{ try t.refined(slice.elem.*), try t.ref(xs.operand), try t.memoryOf(slice.elem.*, xs.operand), try t.ref(n), try t.assumedHole(at), try t.assumedHole(at) }), slice.elem.*),
                    .array => |array| try t.unpack(try t.call(.atArray, &.{ try t.arrayLength(array), try t.refined(array.elem.*), try t.ref(xs.operand), try t.ref(n), try t.assumedHole(at), try t.assumedHole(at) }), array.elem.*),
                    else => unreachable,
                },
                // Which element it points at does not matter to what zct
                // knows of memory.
                .pointers => |xs| try t.anyValue(try t.pointerTo(xs.ty.slice.elem.*, xs.ty.slice.mutable), try std.fmt.allocPrint(t.file.arena, "&{s}[..]", .{t.text(input.node)})),
                .unread => |xs| try t.partOf(input.node, xs.ty),
                .range => |start| range: {
                    if (start.operand == .int and start.operand.int == 0) break :range .{ .operand = n, .ty = usize_ty };
                    const x: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.add, &.{ try t.ref(start.operand), try t.ref(n) })) };
                    // The value fits: a range without an end counts no
                    // further than another input's length allows.
                    _ = try t.bind(.let, .zero, "_", try t.c.ann(try t.assumedHole(at), try t.call(.le, &.{ try t.ref(x), try t.c.int(usize_type.max) })));
                    break :range .{ .operand = x, .ty = usize_ty };
                },
            };
            try t.locals.append(t.c.arena, .{ .name = name, .value = value, .mutable = false, .known = false });
        }
        return t.close(mark, try t.sequence(l.body));
    }

    /// The way back to the head of the loop `l` at the end of an iteration
    /// that `via` names: the loop's `decreases`, if it has one, must be at
    /// least 0 at the head and less now, then the loop's function calls
    /// itself with the next count.
    fn backEdge(t: *Translation, l: *const Loop, via: Via) Error!Term {
        const mark = t.binders.items.len;
        const next: Value = .{
            .operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.add, &.{ try t.ref(.{ .level = l.counter }), try t.c.int(1) })) },
            .ty = .{ .int = usize_type },
        };
        if (l.measure) |m| {
            const at = m.offset(m.tree.firstToken(m.node));
            // Each term is built at the depth of the binder that holds it.
            const nonnegative = try t.holeAtOffset(at, "{s} >= 0", .{m.text()}, "loop measure");
            t.obligations.items[t.obligations.items.len - 1].via = via;
            const old = (try t.atom(m, l.head, t.depth())).term;
            _ = try t.bind(.let, .zero, "_", try t.c.ann(nonnegative, try t.call(.le, &.{ try t.c.int(0), old })));
            const smaller = try t.holeAtOffset(at, "{s} decreases", .{m.text()}, "loop measure");
            t.obligations.items[t.obligations.items.len - 1].via = via;
            const new = (try t.atom(m, t.locals.items, t.depth())).term;
            const head = (try t.atom(m, l.head, t.depth())).term;
            _ = try t.bind(.let, .zero, "_", try t.c.ann(smaller, try t.call(.lt, &.{ new, head })));
        }
        try t.invariantFacts(l.invariants);
        var term = try t.ref(.{ .level = l.self });
        for (try t.loopArgs(l, next, via)) |arg| term = try t.c.app(term, arg);
        return t.close(mark, term);
    }

    /// A hole that the translation knows is filled, such as the range of a
    /// value of a variable's type: it is never reported.
    fn assumedHole(t: *Translation, at: usize) Allocator.Error!Term {
        std.debug.assert(t.obligations.items.len == t.c.holes);
        try t.obligations.append(t.c.arena, .{ .offset = at, .claim = "", .kind = "assumed", .assumed = true });
        return t.c.hole();
    }

    /// Decides `cond`, then goes on with `yes` or `no`, each in a prong
    /// whose type is `motive`.
    fn branch(t: *Translation, cond: Cond, yes: *const K, no: *const K, motive: Term) Error!Term {
        switch (cond) {
            .expr => |node| return t.branchExpr(node, yes, no, motive),
            .compare => |cmp| return t.decide(cmp, yes, no, motive),
            .within => |w| return t.decideWithin(w, yes, no, motive),
            .any_bool => {
                const mark = t.binders.items.len;
                return t.close(mark, try t.branchBool(try t.anyValue(.bool, "_"), yes, no, motive));
            },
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
        const mark = t.binders.items.len;
        return t.branchOnce(node, yes, no, motive) catch |err| switch (err) {
            error.Split => {
                const again = try t.kPointer(.{ .cond = .{ .cond = .{ .expr = node }, .then = yes, .@"else" = no } });
                return t.close(mark, try t.splitThen(again));
            },
            else => |e| return e,
        };
    }

    fn branchOnce(t: *Translation, node: Node.Index, yes: *const K, no: *const K, motive: Term) Error!Term {
        const tree = t.source.tree;
        if (nullTested(tree, node)) |x| {
            const is_null = tree.nodeTag(node) == .equal_equal;
            return t.nullBranch(node, x, null, if (is_null) yes else no, if (is_null) no else yes, motive);
        }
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
                    .boolean => |b| bool: {
                        var holds, var fails = if (b.negate) .{ no, yes } else .{ yes, no };
                        if (b.tested) |x| {
                            holds = try t.noting(holds, x.of, try t.c.arena.dupe([]const u8, &.{x.name}), true);
                            fails = try t.noting(fails, x.of, try t.c.arena.dupe([]const u8, &.{x.name}), false);
                        }
                        break :bool try t.branchBool(b.value, holds, fails, motive);
                    },
                    .variant => |v| try t.branchVariant(v, yes, no, motive),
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
        const tree = t.source.tree;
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
            if (b.ty == .tagged_union) return t.variantTest(node, rhs, b, lhs);
            a = try t.expressionAs(lhs, b.ty, .plain);
        } else if (rhs_literal) {
            a = try t.expression(lhs);
            if (a.ty == .tagged_union) return t.variantTest(node, lhs, a, rhs);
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
        const equality = tag == .equal_equal or tag == .bang_equal;
        // The result of comparing a value zct cannot read, or comparing
        // optionals, pointers or errors, is any bool.
        const unread = if (equality) switch (a.ty) {
            .unknown, .optional, .pointer, .error_set => true,
            else => b.ty == .unknown or b.ty == .optional,
        } else a.ty == .unknown or b.ty == .unknown;
        if (unread) return .{ .boolean = .{ .value = try t.anyValue(.bool, try collapsed(t.file.arena, t.text(node))), .negate = false } };
        if (!equality) return t.mismatch(node, a.ty, b.ty);
        const unequal = tag == .bang_equal;
        if (a.ty == .bool and b.ty == .bool) {
            if (a.operand == .boolean and b.operand == .boolean) return .{ .known = (a.operand.boolean == b.operand.boolean) != unequal };
            return .{ .boolean = .{ .value = try t.sumEquality(a, b, &.{ "false", "true" }), .negate = unequal } };
        }
        if (a.ty == .enumeration and a.ty.coerces(b.ty)) {
            if (std.meta.eql(a.operand, b.operand)) return .{ .known = !unequal };
            const members = try t.membersOf(a.ty);
            if (t.activeVariant(a.operand) orelse t.activeVariant(b.operand)) |name| {
                const x = if (t.activeVariant(a.operand) != null) b else a;
                if (t.variantKnown(x.operand, members, name)) |holds| return .{ .known = holds != unequal };
                return .{ .boolean = .{ .value = try t.isVariant(x, members, name), .negate = unequal, .tested = .{ .of = x.operand, .name = name } } };
            }
            const variants = try t.c.arena.alloc([]const u8, members.len);
            for (members, variants) |m, *v| v.* = m.name;
            return .{ .boolean = .{ .value = try t.sumEquality(a, b, variants), .negate = unequal } };
        }
        return t.mismatch(node, a.ty, b.ty);
    }

    /// `u == .a` or `u != .a` (`node`), where `u` is `value`, which
    /// `operand` gives, and `.a` is `tag_literal`.
    fn variantTest(t: *Translation, node: Node.Index, operand: Node.Index, value: Value, tag_literal: Node.Index) Error!Comparison {
        const tree = t.source.tree;
        const tag = tree.nodeTag(node);
        if (tag != .equal_equal and tag != .bang_equal) return t.mismatch(node, value.ty, value.ty);
        const token = tree.nodeMainToken(tag_literal);
        const name = tree.tokenSlice(token);
        const u = value.ty.tagged_union;
        _ = memberNamed(try t.membersOf(value.ty), name) orelse return t.unsupportedAt(token, "field '{s}' of '{s}'", .{ name, u.name });
        return .{ .variant = .{ .value = value, .node = operand, .name = name, .negate = tag == .bang_equal } };
    }

    /// Goes on with `yes` if the test `v` holds and `no` if not. Each prong
    /// knows which variant is active, as a `switch` on the union does.
    fn branchVariant(t: *Translation, v: VariantTest, yes: *const K, no: *const K, motive: Term) Error!Term {
        const holds, const fails = if (v.negate) .{ no, yes } else .{ yes, no };
        if (v.value.variant) |active| return t.runK(if (std.mem.eql(u8, active, v.name)) holds else fails, motive);
        const place = try t.placeOf(v.node);
        const scrutinee = try operandText(t.file.arena, t.source.tree, v.node);
        const variants = try t.membersOf(v.value.ty);
        if (t.variantKnown(v.value.operand, variants, v.name) == false) return t.runK(fails, motive);
        const none = try t.noting(fails, v.value.operand, try t.c.arena.dupe([]const u8, &.{v.name}), false);
        const others = try t.shared(none, variants.len - 1, motive);
        const branches = try t.c.arena.alloc(core.Branch, variants.len);
        for (variants, branches) |variant, *b| {
            if (t.variantKnown(v.value.operand, variants, variant.name) == false) {
                b.* = .{ .name = variant.name, .binder = "_", .body = try t.excludedArm(motive) };
                continue;
            }
            const narrow: Narrowing = .{ .place = place, .value = v.value, .variant = variant.name };
            const k = if (std.mem.eql(u8, variant.name, v.name)) holds else others;
            const name = try std.fmt.allocPrint(t.file.arena, "{s}.{s}", .{ scrutinee, variant.name });
            b.* = .{ .name = variant.name, .binder = "_", .body = try t.armWith(k, motive, variant.ty.*, name, narrow, null, null) };
        }
        return t.c.match(.many, try t.ref(v.value.operand), "_", motive, branches);
    }

    /// Whether the variant of `a`, of a sum type with unit variants
    /// `members`, is `name`, as a bound bool.
    fn isVariant(t: *Translation, a: Value, members: []const Type.Member, name: []const u8) Allocator.Error!Value {
        const branches = try t.c.arena.alloc(core.Branch, members.len);
        for (members, branches) |m, *b| b.* = .{ .name = m.name, .binder = "_", .body = try t.ref(.{ .boolean = std.mem.eql(u8, m.name, name) }) };
        const level = try t.bind(.let, .many, "_", try t.c.match(.many, try t.ref(a.operand), "_", try t.c.builtin(.Bool), branches));
        return .{ .operand = .{ .level = level }, .ty = .bool };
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
    fn decideWithin(t: *Translation, w: Within, yes: *const K, no: *const K, motive: Term) Error!Term {
        const c = t.c;
        const mark = t.binders.items.len;
        const low: Value = .{ .operand = .{ .int = w.low }, .ty = .comptime_int };
        const high: Value = .{ .operand = .{ .int = w.high }, .ty = .comptime_int };
        // match (low <= x) { false p => .{ .false = .{ .below = p } }, true p =>
        //     match (x <= high) { false q => .{ .false = .{ .above = q } },
        //         true q => .{ .true = .{ .low = p, .high = q } } } }
        const first = try t.call(.decideLe, &.{ try t.ref(low.operand), try t.ref(w.value.operand) });
        _ = try t.bind(.branch, .many, "_", undefined);
        const outer = try t.withinType(w);
        const second = try t.call(.decideLe, &.{ try t.ref(w.value.operand), try t.ref(high.operand) });
        _ = try t.bind(.branch, .many, "_", undefined);
        const inner = try t.withinType(w);
        t.pop();
        t.pop();
        const upper = try c.match(.many, second, "_", inner, try c.arena.dupe(core.Branch, &.{
            .{ .name = "false", .binder = "_", .body = try c.inject("false", try c.inject("above", try c.variable(0))) },
            .{ .name = "true", .binder = "_", .body = try c.inject("true", try c.record(try c.arena.dupe(core.Field, &.{
                .{ .name = "low", .term = try c.variable(1) },
                .{ .name = "high", .term = try c.variable(0) },
            }))) },
        }));
        const decision = try c.match(.many, first, "_", outer, try c.arena.dupe(core.Branch, &.{
            .{ .name = "false", .binder = "_", .body = try c.inject("false", try c.inject("below", try c.variable(0))) },
            .{ .name = "true", .binder = "_", .body = upper },
        }));
        const branches = try c.arena.dupe(core.Branch, &.{
            .{ .name = "false", .binder = "_", .body = try t.arm(no, motive) },
            .{ .name = "true", .binder = "_", .body = try t.arm(yes, motive) },
        });
        return t.close(mark, try c.match(.many, decision, "_", motive, branches));
    }

    /// The outcome of the test `w`: which of its bounds fails, or both.
    fn withinType(t: *Translation, w: Within) Allocator.Error!Term {
        const c = t.c;
        const x = try t.ref(w.value.operand);
        const outside = try c.sumType(try c.arena.dupe(core.Field, &.{
            .{ .name = "below", .term = try t.call(.lt, &.{ x, try c.int(w.low) }) },
            .{ .name = "above", .term = try t.call(.lt, &.{ try c.int(w.high), x }) },
        }));
        const inside = try c.recordType(try c.arena.dupe(core.Field, &.{
            .{ .name = "low", .term = try t.call(.le, &.{ try c.int(w.low), x }) },
            .{ .name = "high", .term = try t.call(.le, &.{ x, try c.int(w.high) }) },
        }));
        return c.sumType(try c.arena.dupe(core.Field, &.{ .{ .name = "false", .term = outside }, .{ .name = "true", .term = inside } }));
    }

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
        if (t.activeVariant(value.operand)) |name| return t.runK(if (std.mem.eql(u8, name, "true")) yes else no, motive);
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "false", .binder = "_", .body = try t.arm(try t.noting(no, value.operand, &.{"false"}, true), motive) },
            .{ .name = "true", .binder = "_", .body = try t.arm(try t.noting(yes, value.operand, &.{"true"}, true), motive) },
        });
        return t.c.match(.many, try t.ref(value.operand), "_", motive, branches);
    }

    /// The prong of a `switch` in the core that goes on with `k`. A prong's
    /// assignments stay in it.
    fn arm(t: *Translation, k: *const K, motive: Term) Error!Term {
        const locals = try t.save();
        const step = t.step;
        _ = try t.bind(.branch, .many, "_", undefined);
        const body = try t.runK(k, motive);
        t.pop();
        t.step = step;
        try t.restore(locals);
        return body;
    }

    fn runK(t: *Translation, k: *const K, motive: Term) Error!Term {
        return switch (k.*) {
            .frame => |frame| t.sequence(frame),
            .cond => |c| t.branch(c.cond, c.then, c.@"else", motive),
            .value => |v| t.joinArm(v.node, v.ty, v.mode),
            .boolean => |b| t.ref(.{ .boolean = b }),
            .absurd => |a| t.absurdAt(a.token, motive, a.claim, a.kind, a.assumed, a.floor),
            .iteration => |l| t.iteration(l),
            .step => try t.stepOn() orelse try t.sequence(t.step.rest.*),
            .split => |y| t.splitPaths(y),
            .arm => |a| {
                const mark = t.binders.items.len;
                const term = t.splitArm(a.node, a.to) catch |err| switch (err) {
                    error.Split => try t.splitThen(k),
                    else => |e| return e,
                };
                return t.close(mark, term);
            },
            .yield => |v| t.yielded(v.value, v.to),
            .ended => |y| {
                const ty = y.of.ty orelse y.seen.* orelse .void;
                if (ty == .void) {
                    const mark = t.binders.items.len;
                    const nothing: Value = .{ .operand = .{ .level = try t.bind(.let, .many, "_", try t.unit()) }, .ty = .void };
                    return t.close(mark, try t.yielded(nothing, y));
                }
                // Zig checks that a block that yields nothing where a value
                // is expected never ends.
                return t.absurdAt(y.step.s.source.tree.lastToken(y.of.node), motive, "the block never ends", "unreachable", true, null);
            },
            .captured => |c| t.captureBranch(c.node, c.capture, c.err, c.yes, c.no, motive),
            .named => |n| t.withPayload(n.k, motive, n.value, null, n.capture),
            .noted => |n| {
                for (n.names) |name| try t.noteVariant(n.of, name, n.holds);
                return t.runK(n.k, motive);
            },
            .failed => |rest| {
                const mark = t.binders.items.len;
                const err: Operand = .{ .level = try t.bind(.let, .many, "_", try t.unit()) };
                return t.close(mark, try t.exitAfter(rest, true, .{ .err = err }));
            },
            .given => |v| t.ref(v.operand),
            .jump => |jump| t.jumpWith(jump, null),
            .back => t.handBack(null),
            .refuted => |x| t.refuted(x.claimed, x.floor, motive),
            .calling => |y| t.callMade(y),
            .returned => |x| t.resumed(x.call, x.value),
            .handed => |x| t.handed(x.call, x.value),
            .linked => |x| t.unfolded(x.call, x.value),
            .decided => |d| {
                const value: Value = .{ .operand = .{ .boolean = d.value }, .ty = .bool };
                return t.exitAfter(d.rest, false, .{ .value = .{ .token = d.token, .result = .{ .node = d.node, .value = value } } });
            },
            .left => |e| {
                const source = t.source;
                defer t.source = source;
                t.source = t.real;
                return t.finished(e);
            },
        };
    }

    /// `k` for `count` prongs that each go on with it and know nothing it
    /// needs: from `max_repeats` up, a function translated once, since the
    /// code after a prong would be translated once for each otherwise.
    fn shared(t: *Translation, k: *const K, count: usize, motive: Term) Error!*const K {
        if (count < max_repeats) return k;
        const body = try t.c.lambda("_", try t.arm(k, motive));
        const ty = try t.c.pi(.many, "_", try t.c.recordType(&.{}), motive);
        return t.kPointer(.{ .jump = .{ .level = try t.bind(.let, .many, "_", try t.c.ann(body, ty)) } });
    }

    /// Whether the function has so many paths that they should merge.
    fn crowded(t: *const Translation) bool {
        return t.translated > if (t.kind == .code and t.visit == null) @as(usize, max_statements) else max_unfolded;
    }

    /// `rest`, translated once for all the paths of a statement, whose
    /// tokens are `first` to `last`, or `rest` itself if it is as short. As
    /// after a loop, what the statement assigns is then known by its type
    /// only.
    fn merged(t: *Translation, rest: *const Frame, first: Ast.TokenIndex, last: Ast.TokenIndex) Error!*const Frame {
        if (rest.statements.len == 0 and rest.then == null and rest.next == null) return rest;
        const jump = try t.kPointer(.{ .jump = try t.jumpTo(.{ .frame = rest }, first, last) });
        return t.framePointer(.{ .statements = &.{}, .next = rest, .then = jump });
    }

    /// A function of the locals that the tokens `first` to `last` assign,
    /// and of the value of the split if `to` is one, that goes on with `to`.
    fn jumpTo(t: *Translation, to: union(enum) { frame: *const Frame, yield: *const Yield }, first: Ast.TokenIndex, last: Ast.TokenIndex) Error!Jump {
        var vars: std.ArrayList(usize) = .empty;
        try t.assignedIn(&vars, first, last);
        try t.memoryIn(&vars, t.file.tree, first, last);
        const locals = try t.save();
        const step = t.step;
        const mark = t.binders.items.len;
        try t.assignedParams(vars.items);
        const params = t.binders.items.len;
        const body = switch (to) {
            .frame => |frame| frame: {
                _ = try t.bind(.lambda, .many, "_", try t.c.recordType(&.{}));
                const inner = t.binders.items.len;
                try t.assignedRules(vars.items);
                break :frame try t.close(inner, try t.sequence(frame.*));
            },
            .yield => |y| yield: {
                const ty = y.of.ty.?;
                const x: Operand = .{ .level = try t.bind(.lambda, .many, "_", try t.coreType(ty)) };
                try t.rangeFacts(x, ty);
                const inner = t.binders.items.len;
                try t.assignedRules(vars.items);
                try t.ruleFacts(.{ .operand = x, .ty = ty }, .let);
                break :yield try t.close(inner, try t.yielded(.{ .operand = x, .ty = ty }, y));
            },
        };
        std.debug.assert(t.binders.items.len > params);
        var term = body;
        var ty = t.return_motive;
        while (t.binders.items.len > mark) {
            const b = t.binders.items[t.binders.items.len - 1];
            std.debug.assert(b.kind == .lambda);
            term = try t.c.lambda(b.name, term);
            ty = try t.c.pi(b.multiplicity, b.name, b.term, ty);
            t.unbind(t.binders.items.len - 1);
        }
        t.step = step;
        try t.restore(locals);
        return .{ .level = try t.bind(.let, .many, "_", try t.c.ann(term, ty)), .vars = vars.items };
    }

    /// The call of `jump` where a path reaches it, with the value of the
    /// split if it takes one.
    fn jumpWith(t: *Translation, jump: Jump, value: ?Value) Error!Term {
        var term = try t.ref(.{ .level = jump.level });
        for (jump.vars) |index| for (try t.assignedArgs(t.locals.items[index].value)) |arg| {
            term = try t.c.app(term, arg);
        };
        const v = value orelse return t.c.app(term, try t.unit());
        for (try t.assignedArgs(v)) |arg| term = try t.c.app(term, arg);
        return term;
    }

    /// Binds a parameter for each of the locals `vars`, of which only its
    /// type is known.
    fn assignedParams(t: *Translation, vars: []const usize) Allocator.Error!void {
        for (vars) |index| {
            const local = &t.locals.items[index];
            const x: Operand = .{ .level = try t.bind(.lambda, .many, local.name, try t.coreType(local.value.ty)) };
            if (local.memory != null) t.binders.items[x.level].stamp = t.newVersion();
            local.value.operand = x;
            local.value.payload = null;
            local.value.variant = null;
            local.narrowed = &.{};
            try t.rangeFacts(x, local.value.ty);
        }
    }

    /// The rules of those locals, once each has its parameter: where they
    /// change, zct proves them. Provisional name.
    fn assignedRules(t: *Translation, vars: []const usize) Allocator.Error!void {
        for (vars) |index| if (t.locals.items[index].memory == null) try t.ruleFacts(t.locals.items[index].value, .let);
    }

    /// The arguments for such a parameter: the value and its range.
    fn assignedArgs(t: *Translation, v: Value) Allocator.Error![]const Term {
        var args: std.ArrayList(Term) = .empty;
        try args.append(t.c.arena, try t.ref(v.operand));
        switch (v.ty) {
            .int, .slice => for (0..2) |_| try args.append(t.c.arena, try t.assumedHole(t.start)),
            else => {},
        }
        return args.items;
    }

    /// On how many paths the expression `cond` holds, and on how many it
    /// does not: `a and b` fails on two.
    fn condPaths(tree: Ast, cond: Node.Index) [2]usize {
        switch (tree.nodeTag(cond)) {
            .grouped_expression => return condPaths(tree, tree.nodeData(cond).node_and_token[0]),
            .bool_not => {
                const x = condPaths(tree, tree.nodeData(cond).node);
                return .{ x[1], x[0] };
            },
            .bool_and, .bool_or => |tag| {
                const lhs, const rhs = tree.nodeData(cond).node_and_node;
                const a = condPaths(tree, lhs);
                const b = condPaths(tree, rhs);
                return if (tag == .bool_and) .{ a[0] *| b[0], a[1] +| a[0] *| b[1] } else .{ a[0] +| a[1] *| b[0], a[1] *| b[1] };
            },
            else => return .{ 1, 1 },
        }
    }

    /// About how many paths of the statement or expression `node` go on
    /// with what follows it. A wrong count costs time or precision only.
    fn pathsThrough(tree: Ast, node: Node.Index) usize {
        switch (tree.nodeTag(node)) {
            .@"return", .@"break", .@"continue", .unreachable_literal => return 0,
            .grouped_expression => return pathsThrough(tree, tree.nodeData(node).node_and_token[0]),
            .@"try" => return 1,
            .@"catch", .@"orelse" => return 1 +| pathsThrough(tree, tree.nodeData(node).node_and_node[1]),
            .@"if", .if_simple => {
                const full = tree.fullIf(node).?;
                const cond = if (full.payload_token == null) condPaths(tree, full.ast.cond_expr) else .{ 1, 1 };
                const no = if (full.ast.else_expr.unwrap()) |e| pathsThrough(tree, e) else 1;
                return cond[0] *| pathsThrough(tree, full.ast.then_expr) +| cond[1] *| no;
            },
            .@"switch", .switch_comma => {
                var n: usize = 0;
                for (tree.fullSwitch(node).?.ast.cases) |case_node| {
                    const case = tree.fullSwitchCase(case_node).?;
                    n +|= pathsThrough(tree, case.ast.target_expr) *| @as(usize, if (case.ast.values.len == 1) 1 else 2);
                }
                return n;
            },
            .block_two, .block_two_semicolon, .block, .block_semicolon => {
                if (blockLabel(tree, node) != null) return 2;
                var buffer: [2]Node.Index = undefined;
                const statements_ = tree.blockStatements(&buffer, node).?;
                return if (statements_.len == 0) 1 else @min(pathsThrough(tree, statements_[statements_.len - 1]), 2);
            },
            else => return 1,
        }
    }

    /// Whether the branch `node` splits before its first test, so that its
    /// paths merge once it did, and the code after it knows more. After a
    /// first test, as in `a and try b()`, each path splits on its own.
    fn splitsFirst(tree: Ast, node: Node.Index) bool {
        const cond = if (tree.fullIf(node)) |full| full.ast.cond_expr else tree.fullSwitch(node).?.ast.condition;
        const holds, const fails = condPaths(tree, cond);
        return holds == 1 and fails == 1 and mayExit(tree, cond);
    }

    /// Runs `k`, code of the current statement, once for each path of a
    /// split in it.
    fn guard(t: *Translation, k: *const K) Error!Term {
        const mark = t.binders.items.len;
        const point = t.pointHere();
        const term = t.runK(k, t.return_motive) catch |err| switch (err) {
            error.Split => t.splitThen(k) catch |e| try point.end(t, e),
            else => |e| try point.end(t, e),
        };
        return t.close(mark, term);
    }

    /// A place where the rest of a path starts, which ends the path if zct
    /// cannot read what follows. Null in the code of a callee, where the
    /// caller falls back to the contract, in a law, and while zct looks for a
    /// rule, which needs the whole function. Provisional name.
    fn pointHere(t: *Translation) Point {
        return .{ .context = if (t.kind == .code and t.visit == null and t.file.output.found == null) .of(t) else null, .mark = t.binders.items.len, .joining = t.joining };
    }

    const Point = struct {
        context: ?Context,
        mark: usize,
        joining: @FieldType(Translation, "joining"),

        /// The end of the path that started at `p` and met `err`, after what
        /// it claimed first. Nothing is known of what follows, so this
        /// claims nothing.
        fn end(p: Point, t: *Translation, err: Error) Error!Term {
            const context = p.context orelse return err;
            if (err != error.Unsupported) return err;
            context.enter(t);
            t.joining = p.joining;
            t.expected = null;
            t.following = &.{};
            t.failed = std.math.maxInt(u32);
            t.partial = true;
            // What an expression that the path is inside of claims in one of
            // its own paths goes with that expression.
            for (t.binders.items[p.mark..], p.mark..) |b, i| if (b.kind != .let) {
                t.unbind(i);
                break;
            };
            t.source = t.real;
            defer t.source = context.source;
            const term = try t.absurdAt(t.fn_token, t.return_motive, "", "assumed", true, null);
            try t.c.left.put(t.c.arena, @intCast(t.obligations.items.len - 1), {});
            return term;
        }
    };

    /// The paths of the current split, each going on with `k`, which
    /// translates again the code that the split is in.
    fn splitThen(t: *Translation, k: *const K) Error!Term {
        const y = try t.c.arena.create(Yield);
        const seen = try t.c.arena.create(?Type);
        seen.* = null;
        y.* = .{ .step = t.step, .of = t.split, .k = k, .seen = seen };
        const tree = t.source.tree;
        if (y.of.ty != null and !y.of.apart and !t.source.ghost and t.crowded() and pathsThrough(tree, y.of.node) > 1) {
            y.jump = try t.jumpTo(.{ .yield = y }, tree.firstToken(y.of.node), tree.lastToken(y.of.node));
        }
        return t.guard(try t.kPointer(.{ .split = y }));
    }

    /// Whether the statement splits at its part `node`: where a path may
    /// leave it, or at an `if`, `switch`, `orelse` or `catch` whose paths
    /// keep their own values while the function has few paths. Once it has
    /// many, only the type of such a value is known.
    fn splitsHere(t: *Translation, node: Node.Index) bool {
        const tree = t.source.tree;
        if (splits(tree, node)) return true;
        return switch (tree.nodeTag(node)) {
            // `catch unreachable` is one claim about the value.
            .@"orelse", .@"catch" => tree.nodeTag(tree.nodeData(node).node_and_node[1]) != .unreachable_literal and t.sparse(),
            .@"if", .if_simple, .@"switch", .switch_comma => t.sparse(),
            else => false,
        };
    }

    /// Whether the code being translated may split where it need not.
    fn sparse(t: *const Translation) bool {
        return !t.source.ghost and t.joining == 0 and !t.crowded();
    }

    /// Splits the current statement at its part `node`, of which the code
    /// expects the type `ty`, if it is given.
    fn splitAt(t: *Translation, node: Node.Index, ty: ?Type, typed: bool, mode: Mode) Error {
        // An expression that joins its paths has no split in it.
        if (t.joining > 0 or t.source.ghost) {
            const main = t.source.tree.nodeMainToken(node);
            return t.unsupportedAt(main, "'{s}' inside an expression", .{t.source.tree.tokenSlice(main)});
        }
        t.split = .{ .node = node, .ty = ty, .typed = typed, .mode = mode };
        t.expected = null;
        return error.Split;
    }

    /// Records the value of `node`, evaluated in the current statement.
    fn remember(t: *Translation, node: Node.Index, value: Value, typed: bool) Allocator.Error!void {
        if (t.ours()) try t.types.put(t.c.arena, node, value.ty);
        if (t.joining > 0) return;
        const memo = try t.c.arena.create(Memo);
        memo.* = .{ .node = node, .value = value, .typed = typed, .next = t.step.memo };
        t.step.memo = memo;
    }

    /// Whether the code being translated is the function's own, and not a
    /// callee's or ghost code.
    fn ours(t: *const Translation) bool {
        return t.visit == null and !t.source.ghost and t.source.unit == t.root;
    }

    /// Records what the call `node` calls: `f`, with parameters of the types
    /// `params`, which leave out those that are types.
    fn makes(t: *Translation, node: Node.Index, f: ?Target.Function, checked: bool, receiver: ?Receiver, params: []const ?Type, ret: ?Type) Allocator.Error!void {
        if (!t.ours()) return;
        var buffer: [1]Node.Index = undefined;
        const count = t.source.tree.fullCall(&buffer, node).?.ast.params.len + @intFromBool(receiver != null);
        const types = try t.c.arena.alloc(?Type, count);
        const values = try t.c.arena.alloc(bool, count);
        const kept = try t.c.arena.alloc(bool, count);
        @memset(types, null);
        @memset(values, true);
        @memset(kept, false);
        // No declaration says that the result is new.
        var stored = true;
        if (f) |function| {
            const tree = (try t.sourceOf(function.unit)).tree;
            const proto = tree.fullFnProto(&buffer, function.decl).?;
            var it = proto.iterate(&tree);
            var names: std.ArrayList([]const u8) = .empty;
            for (function.args) |b| try names.append(t.c.arena, b.name);
            var i: usize = 0;
            var next: usize = 0;
            while (it.next()) |param| : (i += 1) {
                if (i == count) break;
                if (typeParameter(tree, param)) {
                    try names.append(t.c.arena, tree.tokenSlice(param.name_token orelse continue));
                    values[i] = false;
                    continue;
                }
                const at = if (params.len == count) i else next;
                if (at < params.len) types[i] = params[at];
                next += 1;
                const type_expr = param.type_expr orelse continue;
                if (tree.nodeTag(type_expr) != .identifier) continue;
                for (names.items) |name| {
                    // A hash map only calls the methods of its `ctx`.
                    if (std.mem.eql(u8, name, "Context")) continue;
                    if (std.mem.eql(u8, name, tree.tokenSlice(tree.nodeMainToken(type_expr)))) kept[i] = true;
                }
            }
            const last = tree.lastToken(proto.ast.return_type.unwrap() orelse proto.ast.proto_node);
            stored = for (names.items) |name| {
                if (std.mem.eql(u8, name, tree.tokenSlice(last)) and (last == 0 or tree.tokenTag(last - 1) != .period)) break true;
            } else false;
        }
        try t.made.put(t.c.arena, node, .{ .function = f, .checked = checked, .receiver = if (receiver) |r| r.ty else null, .params = types, .values = values, .generic = kept, .stored = stored, .ret = ret });
    }

    /// The value of `node`, if the current statement evaluated it already.
    fn remembered(t: *Translation, node: Node.Index, typed: bool) ?Value {
        if (!t.step.again) return null;
        var memo = t.step.memo;
        while (memo) |m| : (memo = m.next) {
            if (m.node == node and m.typed == typed) return m.value;
        }
        return null;
    }

    /// The payload `value`, which the split `y` unwraps, as its value.
    fn yieldedAs(t: *Translation, value: Value, y: *const Yield) Error!Value {
        return if (y.of.ty) |ty| t.wrapped(y.of.node, value, ty, y.of.mode) else value;
    }

    /// Goes on after the split `y` with its value.
    fn yielded(t: *Translation, value: Value, y: *const Yield) Error!Term {
        if (y.jump) |jump| {
            const ty = y.of.ty.?;
            const v = if (value.coerces(ty)) value else try t.wrapped(y.of.node, value, ty, y.of.mode);
            return t.jumpWith(jump, .{ .operand = v.operand, .ty = ty });
        }
        const step = t.step;
        const source = t.source;
        defer {
            t.step = step;
            t.source = source;
        }
        t.step = y.step;
        t.source = y.step.s.source;
        if (y.of.ty == null) {
            if (y.seen.*) |ty| {
                if (!ty.coerces(value.ty) or !value.ty.coerces(ty)) return t.unsupportedAt(t.source.tree.firstToken(y.of.node), "an expression that is '{s}' on one path and '{s}' on another", .{ ty.name(), value.ty.name() });
            } else y.seen.* = value.ty;
        }
        try t.remember(y.of.node, value, y.of.typed);
        t.step.again = true;
        return t.guard(y.k);
    }

    /// The paths of the split `y`: each gives `y.of.node` a value and goes
    /// on after it, or leaves the statement.
    fn splitPaths(t: *Translation, y: *const Yield) Error!Term {
        const tree = t.source.tree;
        const node = y.of.node;
        switch (tree.nodeTag(node)) {
            .@"try", .@"catch", .@"orelse" => return t.unwrapPaths(y),
            .call_one, .call_one_comma, .call, .call_comma => return t.callPaths(y),
            .@"return", .@"break", .@"continue", .@"if", .if_simple, .@"switch", .switch_comma, .block_two, .block_two_semicolon, .block, .block_semicolon => return t.splitArm(node, y),
            .while_simple, .while_cont, .@"while", .for_simple, .@"for" => {
                const end = try t.framePointer(.{ .statements = &.{}, .next = t.step.rest, .then = try t.kPointer(.{ .ended = y }) });
                return t.loop(node, end, y);
            },
            else => {
                const yes = try t.kPointer(.{ .yield = .{ .value = .{ .operand = .{ .boolean = true }, .ty = .bool }, .to = y } });
                const no = try t.kPointer(.{ .yield = .{ .value = .{ .operand = .{ .boolean = false }, .ty = .bool }, .to = y } });
                return t.branch(.{ .expr = node }, yes, no, t.return_motive);
            },
        }
    }

    /// The prong `node` of the split `y`: a value, after which the path goes
    /// on after the split, or code that leaves the statement or is a block.
    fn splitArm(t: *Translation, node: Node.Index, y: *const Yield) Error!Term {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.splitArm(tree.nodeData(node).node_and_token[0], y),
            .@"return", .@"break", .@"continue" => return t.sequence(.{ .statements = try t.one(node), .next = t.step.rest }),
            .block_two, .block_two_semicolon, .block, .block_semicolon => {
                const end = try t.framePointer(.{
                    .statements = &.{},
                    .next = t.step.rest,
                    .then = try t.kPointer(.{ .ended = y }),
                    .block = .{ .label = blockLabel(tree, node), .yields = y },
                });
                return t.sequence(.{ .statements = try t.statements(node), .next = end });
            },
            .@"if", .if_simple => if ((y.of.node == node or y.of.apart or t.splitsHere(node) or givesLiteral(tree, node)) and t.remembered(node, y.of.typed) == null) {
                const full = tree.fullIf(node).?;
                const yes = try t.kPointer(.{ .arm = .{ .node = full.ast.then_expr, .to = y } });
                const no = try t.kPointer(if (full.ast.else_expr.unwrap()) |e| .{ .arm = .{ .node = e, .to = y } } else .{ .ended = y });
                if (full.payload_token) |token| return t.captureBranch(full.ast.cond_expr, token, full.error_token, yes, no, t.return_motive);
                return t.branch(.{ .expr = full.ast.cond_expr }, yes, no, t.return_motive);
            },
            .@"switch", .switch_comma => if ((y.of.node == node or y.of.apart or t.splitsHere(node) or givesLiteral(tree, node)) and t.remembered(node, y.of.typed) == null) return t.switchNode(node, .{ .split = y }),
            else => {},
        }
        if (try t.stopped(node, t.return_motive)) |end| return end;
        const value = if (y.of.ty) |ty| try t.expressionAs(node, ty, y.of.mode) else try t.expression(node);
        return t.yielded(value, y);
    }

    /// The `if` or `switch` `node`, or a prong of one, as a value of type
    /// `refined(ty)`.
    fn joinArm(t: *Translation, node: Node.Index, ty: Type, mode: Mode) Error!Term {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.joinArm(tree.nodeData(node).node_and_token[0], ty, mode),
            .@"if" => {
                const full = tree.fullIf(node).?;
                const yes = try t.kPointer(.{ .value = .{ .node = full.ast.then_expr, .ty = ty, .mode = mode } });
                const no = try t.kPointer(.{ .value = .{ .node = full.ast.else_expr.unwrap().?, .ty = ty, .mode = mode } });
                if (full.payload_token) |token| return t.captureBranch(full.ast.cond_expr, token, full.error_token, yes, no, try t.refined(ty));
                return t.branch(.{ .expr = full.ast.cond_expr }, yes, no, try t.refined(ty));
            },
            .if_simple => return t.unsupported(node),
            .@"switch", .switch_comma => return t.switchNode(node, .{ .value = .{ .ty = ty, .mode = mode } }),
            else => {
                if (try t.stopped(node, try t.refined(ty))) |end| return end;
                const mark = t.binders.items.len;
                const value = try t.expressionAs(node, ty, mode);
                return t.close(mark, try t.refineValue(node, value, ty));
            },
        }
    }

    /// Records `source` as the text of each `match` that `join` makes of a
    /// condition, keeping the text of an inner join already recorded.
    fn nameJoin(t: *Translation, join: Term, source: []const u8) Allocator.Error!void {
        switch (t.c.get(join)) {
            .let => |n| try t.nameJoin(n.body, source),
            .match => |n| {
                const entry = try t.joins.getOrPut(t.c.arena, join);
                if (!entry.found_existing) entry.value_ptr.* = source;
                for (n.branches) |b| try t.nameJoin(b.body, source);
            },
            else => {},
        }
    }

    /// `value`, the prong `node` of a join, as a value of type
    /// `refined(ty)`, with a hole that claims its predicate.
    fn refineValue(t: *Translation, node: Node.Index, value: Value, ty: Type) Allocator.Error!Term {
        const p = try t.predicate(ty) orelse return t.ref(value.operand);
        const token = t.source.tree.firstToken(node);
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
        if (t.remembered(node, true)) |value| return value;
        const value = try t.evaluateAs(node, ty, mode);
        try t.remember(node, value, true);
        return value;
    }

    fn evaluateAs(t: *Translation, node: Node.Index, ty: Type, mode: Mode) Error!Value {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .@"if", .if_simple, .@"switch", .switch_comma, .@"catch", .@"orelse", .block_two, .block_two_semicolon, .block, .block_semicolon, .while_simple, .while_cont, .@"while", .for_simple, .@"for" => {
                if (t.remembered(node, false)) |value| return t.wrapped(node, value, ty, mode);
                if (t.splitsHere(node)) return t.splitAt(node, ty, true, mode);
            },
            // `try .init(x)` is a function of the type `ty`.
            .@"try" => if (declLiteral(tree, tree.nodeData(node).node)) return t.splitAt(node, ty, true, mode),
            else => {},
        }
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.expressionAs(tree.nodeData(node).node_and_token[0], ty, mode),
            .@"if", .if_simple, .@"switch", .switch_comma => {
                const w = t.writes;
                t.joining += 1;
                const join = try t.joinArm(node, ty, mode);
                t.leaveJoin(w);
                try t.nameJoin(join, try collapsed(t.file.arena, t.text(node)));
                const value = try t.unpack(join, ty);
                try t.afterJoin(w);
                return value;
            },
            else => if (try t.stopped(node, try t.coreType(ty))) |end| {
                return .{ .operand = .{ .level = try t.bind(.let, .many, "_", end) }, .ty = ty };
            },
        }
        // Any value: zct does not see a read of what nothing set yet.
        if (isUndefined(tree, node)) return t.anyValue(ty, t.text(node));
        if (ty == .optional) return t.optionalAs(node, ty, mode);
        if (ty == .error_union) return t.errorUnionAs(node, ty, mode);
        if (dotLiteral(tree, node)) return t.dotLiteralAs(node, ty);
        switch (tree.nodeTag(node)) {
            .enum_literal => {
                if (ty == .unknown) return t.anyValue(ty, t.text(node));
                if (ty == .tagged_union) return t.unionValue(ty.tagged_union, tree.nodeMainToken(node), null);
                if (ty == .structure and ty.structure.table()) return t.tableConstant(node, ty.structure);
                if (ty == .structure or (ty == .enumeration and memberNamed(try t.membersOf(ty), tree.tokenSlice(tree.nodeMainToken(node))) == null)) {
                    const c = if (ty == .structure) ty.structure else ty.enumeration;
                    if (try t.memberOf(c, tree.tokenSlice(tree.nodeMainToken(node))) == null) return t.unsupported(node);
                    return t.anyValue(ty, t.text(node));
                }
                if (ty != .enumeration) return t.unsupported(node);
                return t.enumValue(node, ty.enumeration, tree.tokenSlice(tree.nodeMainToken(node)));
            },
            .address_of => if (ty == .pointer and tree.nodeTag(tree.nodeData(node).node) == .enum_literal) {
                _ = try t.expressionAs(tree.nodeData(node).node, ty.pointer.child.*, .plain);
                return t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
            } else if (dotLiteral(tree, tree.nodeData(node).node)) return t.literalAddress(node, tree.nodeData(node).node, ty),
            .identifier => if (ty == .unknown and isNull(tree, node)) return t.anyValue(ty, "null"),
            .builtin_call_two, .builtin_call_two_comma => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                var buffer: [2]Node.Index = undefined;
                const params = tree.builtinCallParams(&buffer, node).?;
                if (std.mem.eql(u8, name, "@fromBackingInt") and params.len == 1 and (ty == .enumeration or ty == .unknown)) {
                    // zct does not see whether the enum has such a tag.
                    _ = if (tree.nodeTag(params[0]) == .builtin_call_two) try t.expressionAs(params[0], t.untyped(), .plain) else try t.expression(params[0]);
                    try t.assumeSafe(tree.nodeMainToken(node), ty);
                    return t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
                }
                // Comptime integers, which Zig checks to fit.
                for ([_][]const u8{ "@sizeOf", "@alignOf", "@bitSizeOf" }) |builtin| {
                    if (std.mem.eql(u8, name, builtin) and (ty == .int or ty == .unknown)) return t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
                }
                const truncate = std.mem.eql(u8, name, "@truncate");
                if ((truncate or std.mem.eql(u8, name, "@intCast")) and params.len == 1) return t.cast(node, truncate, params[0], ty);
                if (std.mem.eql(u8, name, "@splat") and params.len == 1 and (ty == .array or ty == .unknown)) {
                    _ = try t.expressionAs(params[0], if (ty == .array) ty.array.elem.* else t.untyped(), .plain);
                    return t.anyValue(ty, t.text(node));
                }
            },
            else => {},
        }
        if (declLiteral(tree, node)) t.expected = ty;
        defer t.expected = null;
        return t.coerced(node, try t.expression(node), ty, mode);
    }

    /// The literal `.{ ... }`, of type `ty`.
    fn dotLiteralAs(t: *Translation, node: Node.Index, ty: Type) Error!Value {
        const tree = t.source.tree;
        const elements = try t.literalElements(node);
        switch (ty) {
            .structure, .tagged_union => {
                var buffer: [2]Node.Index = undefined;
                if (tree.fullStructInit(&buffer, node) == null) return t.unsupported(node);
                return t.initValue(node, ty);
            },
            .array => |array| {
                if (elements.len != array.len or array.named != null) return t.unsupported(node);
                return t.arrayValue(node, elements, ty);
            },
            .unknown => {
                const values = try t.c.arena.alloc(Value, elements.len);
                for (elements, values) |element_, *v| v.* = if (isNull(tree, element_) or tree.nodeTag(element_) == .enum_literal or isUndefined(tree, element_) or typedByPlace(tree, element_))
                    try t.expressionAs(element_, t.untyped(), .plain)
                else
                    try t.expression(element_);
                const literal_ = try t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
                for (values[0..@min(values.len, max_known)], 0..) |v, i| {
                    _ = try t.notePart(literal_.operand, .{ .element = .{ .version = null, .index = .{ .int = i } } }, v);
                }
                return literal_;
            },
            else => return t.unsupported(node),
        }
    }

    /// The type of a literal with no type of its own: each is opaque.
    fn untyped(t: *Translation) Type {
        return .{ .unknown = .{ .name = "a literal", .unit = t.source.unit } };
    }

    /// The elements of a literal of an array or tuple, or the values of the
    /// fields of one of a struct.
    fn literalElements(t: *Translation, node: Node.Index) Allocator.Error![]const Node.Index {
        const tree = t.source.tree;
        var buffer: [2]Node.Index = undefined;
        if (tree.fullArrayInit(&buffer, node)) |full| return t.c.arena.dupe(Node.Index, full.ast.elements);
        return t.c.arena.dupe(Node.Index, tree.fullStructInit(&buffer, node).?.ast.fields);
    }

    /// The array of `elements`, of type `ty`, that the literal `node` gives:
    /// any array, whose first elements are known.
    fn arrayValue(t: *Translation, node: Node.Index, elements: []const Node.Index, ty: Type) Error!Value {
        const elem = ty.array.elem.*;
        const values = try t.c.arena.alloc(Value, elements.len);
        for (elements, values) |element_, *v| v.* = try t.expressionAs(element_, elem, .plain);
        const array = try t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
        for (values[0..@min(values.len, max_known)], 0..) |v, i| {
            _ = try t.notePart(array.operand, .{ .element = .{ .version = null, .index = .{ .int = i } } }, v);
        }
        return array;
    }

    /// `[_]T{ ... }` or `[n]T{ ... }`, or a literal of a named type.
    fn typedArray(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        var buffer: [2]Node.Index = undefined;
        const type_expr = tree.fullArrayInit(&buffer, node).?.ast.type_expr.unwrap() orelse return t.unsupported(node);
        const elements = try t.literalElements(node);
        const ty: Type = if (tree.fullArrayType(type_expr)) |array| .{ .array = .{
            .name = try std.fmt.allocPrint(t.file.arena, "[{d}]{s}", .{ elements.len, t.text(array.ast.elem_type) }),
            .len = elements.len,
            .elem = try t.typePointer(try t.typeOf(array.ast.elem_type)),
        } } else try t.typeOf(type_expr);
        if (ty != .array or ty.array.len != elements.len or ty.array.named != null) return t.unsupported(node);
        return t.arrayValue(node, elements, ty);
    }

    /// `&.{ ... }` (`node`), where a value of type `ty` is expected. What it
    /// points at is known only at the first read.
    fn literalAddress(t: *Translation, node: Node.Index, operand: Node.Index, ty: Type) Error!Value {
        const source = try collapsed(t.file.arena, t.text(node));
        switch (ty) {
            .slice => |slice| {
                const elements = try t.literalElements(operand);
                for (elements) |element_| _ = try t.expressionAs(element_, slice.elem.*, .plain);
                return t.anySlice(node, ty, try t.c.int(elements.len), source);
            },
            .pointer => |pointer| {
                _ = try t.expressionAs(operand, pointer.child.*, .plain);
                return t.anyValue(ty, source);
            },
            .unknown => {
                _ = try t.dotLiteralAs(operand, ty);
                return t.anyValue(ty, source);
            },
            else => return t.unsupported(node),
        }
    }

    /// Any slice of type `ty` with `len` items, printed as `source`.
    fn anySlice(t: *Translation, node: Node.Index, ty: Type, len: Term, source: []const u8) Allocator.Error!Value {
        const value = try t.anyValue(ty, source);
        const l = (try t.length(value)).?;
        try t.fact(t.offset(t.source.tree.firstToken(node)), try t.intEq(try t.ref(l.operand), len));
        return value;
    }

    /// The string literal `node`: a slice of so many bytes. zct keeps
    /// nothing about what they are.
    fn string(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        var len: usize = 0;
        if (tree.nodeTag(node) == .string_literal) {
            const bytes = std.zig.string_literal.parseAlloc(t.c.arena, tree.tokenSlice(tree.nodeMainToken(node))) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return t.unsupported(node),
            };
            len = bytes.len;
        } else {
            const first, const last = tree.nodeData(node).token_and_token;
            // Each line after `\\`, and a line feed between two.
            for (first..last + 1) |token| len += std.mem.trimEnd(u8, tree.tokenSlice(@intCast(token)), "\r\n").len - 2;
            len += last - first;
        }
        return t.anySlice(node, .{ .slice = .{ .name = "[]const u8", .elem = &byte, .mutable = false } }, try t.c.int(len), try collapsed(t.file.arena, t.text(node)));
    }

    /// `value`, a pointer to an array, as the slice of all of it, or null if
    /// it is another kind of value.
    fn arraySlice(t: *Translation, node: Node.Index, value: Value) Allocator.Error!?Value {
        if (value.ty != .pointer or value.ty.pointer.child.* != .array) return null;
        const array = value.ty.pointer.child.array;
        const mutable = value.ty.pointer.mutable;
        const name = try std.fmt.allocPrint(t.file.arena, "[]{s}{s}", .{ if (mutable) "" else "const ", array.elem.name() });
        return try t.anySlice(node, .{ .slice = .{ .name = name, .elem = array.elem, .mutable = mutable } }, try t.arrayLength(array), try collapsed(t.file.arena, t.text(node)));
    }

    /// `value`, of the expression `node`, as a value of type `ty`, which
    /// Zig must coerce it to.
    fn coerced(t: *Translation, node: Node.Index, from: Value, ty: Type, mode: Mode) Error!Value {
        const value = if (ty == .slice) try t.arraySlice(node, from) orelse from else from;
        if (value.exact and ty == .int) {
            const kind = try std.fmt.allocPrint(t.file.arena, "{s} range", .{ty.name()});
            const x = value.operand;
            try t.obligation(node, try t.call(.le, &.{ try t.c.int(ty.int.min), try t.ref(x) }), "{d} <= {s}", .{ ty.int.min, t.text(node) }, kind);
            try t.obligation(node, try t.call(.le, &.{ try t.ref(x), try t.c.int(ty.int.max) }), "{s} <= {d}", .{ t.text(node), ty.int.max }, kind);
            return .{ .operand = x, .ty = ty };
        }
        if (!value.coerces(ty)) {
            // Zig coerces it, or the file would not compile, but zct cannot
            // tell how.
            if (hasUnknown(value.ty) or hasUnknown(ty)) return t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
            return t.mismatchAs(node, value.ty, ty, mode);
        }
        return .{ .operand = value.operand, .ty = ty, .payload = value.payload, .variant = value.variant, .promised = value.promised };
    }

    /// `value`, the value of `node`, as a value of `ty`, which Zig coerces
    /// it to or wraps it in.
    fn wrapped(t: *Translation, node: Node.Index, value: Value, ty: Type, mode: Mode) Error!Value {
        switch (ty) {
            .optional => |o| if (value.ty != .optional and value.coerces(o.child.*)) return t.someOf(node, .{ .operand = value.operand, .ty = o.child.* }, ty),
            .error_union => if (value.ty != .unknown) return t.resultOf(node, value, ty, mode),
            else => {},
        }
        return t.coerced(node, value, ty, mode);
    }

    /// The expression `node`, of type `from`, where Zig expects `to`.
    fn mismatchAs(t: *Translation, node: Node.Index, from: Type, to: Type, mode: Mode) Error {
        return switch (mode) {
            .plain => t.unsupportedAt(t.source.tree.firstToken(node), "'{s}' where '{s}' is expected", .{ from.name(), to.name() }),
            .@"return" => |token| t.unsupportedAt(token, "'return' of '{s}' from a function returning '{s}'", .{ from.name(), to.name() }),
        };
    }

    /// `node` as a value of the optional type `ty`: `null`, an optional of
    /// the same child type, or a value of the child type, which Zig wraps.
    fn optionalAs(t: *Translation, node: Node.Index, ty: Type, mode: Mode) Error!Value {
        const tree = t.source.tree;
        const child = ty.optional.child.*;
        if (isNull(tree, node)) {
            const none = try t.c.ann(try t.c.inject("none", try t.c.record(&.{})), try t.coreType(ty));
            return .{ .operand = .{ .level = try t.bind(.let, .many, "_", none) }, .ty = ty, .variant = "none" };
        }
        const payload = switch (tree.nodeTag(node)) {
            .enum_literal, .builtin_call_two, .builtin_call_two_comma => try t.expressionAs(node, child, mode),
            else => payload: {
                if (typedByPlace(tree, node)) break :payload try t.expressionAs(node, child, mode);
                const value = try t.expression(node);
                if (child == .slice) if (try t.arraySlice(node, value)) |slice| break :payload try t.coerced(node, slice, child, mode);
                if (value.ty == .optional or !value.coerces(child)) return t.coerced(node, value, ty, mode);
                break :payload Value{ .operand = value.operand, .ty = child };
            },
        };
        return t.someOf(node, payload, ty);
    }

    /// `payload`, the value of `node`, of the child type of the optional
    /// type `ty`, as a value of `ty`.
    fn someOf(t: *Translation, node: Node.Index, payload: Value, ty: Type) Error!Value {
        const child = ty.optional.child.*;
        const some = try t.c.ann(try t.c.inject("some", try t.refineValue(node, payload, child)), try t.coreType(ty));
        return .{ .operand = .{ .level = try t.bind(.let, .many, "_", some) }, .ty = ty, .payload = payload.operand };
    }

    /// What `x`, a value of the type `ty`, which zct cannot read, holds: any
    /// value of a type it cannot read either.
    fn partOf(t: *Translation, x: Node.Index, ty: Type) Error!Value {
        const source = try collapsed(t.file.arena, t.text(x));
        return t.anyValue(.{ .unknown = .{ .name = try std.fmt.allocPrint(t.file.arena, "a part of '{s}'", .{ty.name()}), .unit = t.source.unit } }, source);
    }

    /// `x orelse rhs` or `x catch rhs` (`node`), where `value`, the value of
    /// `x`, has a type zct cannot read, and `rhs` is a value.
    fn unreadDefault(t: *Translation, node: Node.Index, x: Node.Index, value: Value, rhs: Node.Index, capture: ?Capture) Error!Value {
        const part = try t.partOf(x, value.ty);
        const test_ = try t.anyValue(.bool, try collapsed(t.file.arena, t.text(node)));
        const default = try t.kPointer(.{ .value = .{ .node = rhs, .ty = part.ty, .mode = .plain } });
        const named = try t.kPointer(.{ .named = .{ .capture = capture, .value = part, .k = default } });
        const w = t.writes;
        t.joining += 1;
        const term = try t.branchBool(test_, try t.kPointer(.{ .given = part }), named, try t.coreType(part.ty));
        t.leaveJoin(w);
        const level = try t.bind(.let, .many, "_", term);
        try t.afterJoin(w);
        return .{ .operand = .{ .level = level }, .ty = part.ty };
    }

    /// `opt.?`: the payload of `opt`, which must not be null.
    fn unwrap(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        const lhs = tree.nodeData(node).node_and_token[0];
        const opt = try t.expression(lhs);
        const main = tree.nodeMainToken(node);
        if (opt.ty == .unknown) {
            try t.assumeSafe(main, opt.ty);
            return t.partOf(lhs, opt.ty);
        }
        if (opt.ty != .optional) return t.unsupportedAt(main, "'.?' on '{s}'", .{opt.ty.name()});
        const claim = try std.fmt.allocPrint(t.file.arena, "{s} != null", .{try operandText(t.file.arena, tree, lhs)});
        const none = try t.kPointer(.{ .absurd = .{ .token = main, .claim = claim, .kind = "null unwrap", .assumed = false } });
        return t.unwrapping(node, opt, none);
    }

    /// `opt orelse rhs`, where `rhs` is a value of the child type.
    fn orElse(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        const lhs, const rhs = tree.nodeData(node).node_and_node;
        const opt = try t.expression(lhs);
        if (opt.ty == .unknown) return t.unreadDefault(node, lhs, opt, rhs, null);
        if (opt.ty != .optional) return t.unsupportedAt(tree.nodeMainToken(node), "'orelse' on '{s}'", .{opt.ty.name()});
        if (try t.optionalDefault(rhs, opt.ty.optional.child.*)) |ty| return t.splitAt(node, ty, false, .plain);
        const none = try t.kPointer(.{ .value = .{ .node = rhs, .ty = opt.ty.optional.child.*, .mode = .plain } });
        return t.unwrapping(node, opt, none);
    }

    /// The type of `a orelse rhs`, where the payload of `a` is of type
    /// `child`, if `rhs` is an optional too: then the whole is one.
    fn optionalDefault(t: *Translation, rhs: Node.Index, child: Type) Error!?Type {
        switch (t.source.tree.nodeTag(rhs)) {
            .identifier, .field_access, .deref, .array_access, .call_one, .call_one_comma, .call, .call_comma, .@"try", .@"orelse" => {},
            else => return null,
        }
        const ty = try t.staticType(rhs) orelse try t.prongType(rhs) orelse return null;
        return if (ty == .optional and child.becomes(ty.optional.child.*)) ty else null;
    }

    /// The payload of `opt`, an optional, as the value of `node`: if `opt`
    /// is null, the path goes on with `none`, which yields a value of the
    /// child type or is impossible.
    fn unwrapping(t: *Translation, node: Node.Index, opt: Value, none: *const K) Error!Value {
        const child = opt.ty.optional.child.*;
        if (opt.payload) |p| return .{ .operand = p, .ty = child };
        const motive = try t.refined(child);
        const w = t.writes;
        t.joining += 1;
        const none_body = try t.arm(none, motive);
        t.leaveJoin(w);
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "none", .binder = "_", .body = none_body },
            .{ .name = "some", .binder = "_", .body = try t.c.variable(0) },
        });
        const term = try t.c.match(.many, try t.ref(opt.operand), "_", motive, branches);
        try t.nameJoin(term, try collapsed(t.file.arena, t.text(node)));
        const value = try t.unpack(term, child);
        // With `.?`, the value is the payload: a default may not meet what
        // the callee promises of it.
        if (none.* == .absurd) {
            if (opt.promised) |p| _ = try t.assumeEnsures(p.post, p.scope, value, p.at);
            _ = try t.notePart(opt.operand, .held, .{ .operand = opt.operand, .ty = opt.ty, .payload = value.operand });
        }
        try t.afterJoin(w);
        return value;
    }

    /// What `|*capture|` of `x` names: a pointer to the payload in `x`, of
    /// type `child`. zct forgets what it points at, and from now on code
    /// may write the local that `x` is or is a part of through it.
    fn pointerCapture(t: *Translation, x: Node.Index, child: Type) Error!Value {
        var address: ?Address = null;
        _ = try t.addressOf(x, x, null, &address);
        if (address) |a| try t.escaped(a);
        const ty = try t.pointerTo(child, try t.mutablePlace(x));
        return t.anyValue(ty, try std.fmt.allocPrint(t.file.arena, "&{s}.?", .{try collapsed(t.file.arena, t.text(x))}));
    }

    /// Tests whether the optional `x` is null, as `x == null` (`node`) or
    /// `if (x) |v|` does, and goes on with `none` or `some`. In `some`,
    /// the local that `x` names, if it does, is known to hold a payload,
    /// and `capture`, if given, names it.
    fn nullBranch(t: *Translation, node: Node.Index, x: Node.Index, capture: ?Ast.TokenIndex, none: *const K, some: *const K, motive: Term) Error!Term {
        const tree = t.source.tree;
        if (capture) |token| if (tree.tokenTag(token) == .asterisk) {
            const mark = t.binders.items.len;
            const ty = (try t.expression(x)).ty;
            const child: Type = if (ty == .optional) ty.optional.child.* else if (ty == .unknown) ty else return t.unsupportedAt(token, "capture of '{s}'", .{ty.name()});
            const held = try t.kPointer(.{ .named = .{ .capture = try t.captureOf(token + 1, x), .value = try t.pointerCapture(x, child), .k = some } });
            return t.close(mark, try t.nullBranch(node, x, null, none, held, motive));
        };
        const mark = t.binders.items.len;
        const opt = try t.expression(x);
        if (opt.ty == .unknown) {
            const test_ = try t.anyValue(.bool, try collapsed(t.file.arena, t.text(node)));
            const held = try t.kPointer(.{ .named = .{ .capture = try t.captureOf(capture, x), .value = try t.partOf(x, opt.ty), .k = some } });
            return t.close(mark, try t.branchBool(test_, held, none, motive));
        }
        if (opt.ty != .optional) {
            if (capture) |token| return t.unsupportedAt(token, "capture of '{s}'", .{opt.ty.name()});
            return t.mismatch(node, opt.ty, .{ .optional = .{ .name = "null", .child = &.void } });
        }
        const child = opt.ty.optional.child.*;
        const captured = try t.captureOf(capture, x);
        const narrow: Narrowing = .{ .place = try t.placeOf(x), .value = opt };
        if (opt.payload) |p| return t.close(mark, try t.withPayload(some, motive, .{ .operand = p, .ty = child }, null, captured));
        if (opt.variant != null) return t.close(mark, try t.runK(none, motive));
        const name = if (capture) |token| tree.tokenSlice(token) else try std.fmt.allocPrint(t.file.arena, "{s}.?", .{try operandText(t.file.arena, tree, x)});
        const some_body = try t.armWith(some, motive, child, name, narrow, captured, opt.promised);
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "none", .binder = "_", .body = try t.arm(none, motive) },
            .{ .name = "some", .binder = "_", .body = some_body },
        });
        return t.close(mark, try t.c.match(.many, try t.ref(opt.operand), "_", motive, branches));
    }

    /// `if (x) |capture| yes else no`, or `while`, where `no` captures the
    /// error at `err` if `x` is an error union.
    fn captureBranch(t: *Translation, x: Node.Index, capture: ?Ast.TokenIndex, err: ?Ast.TokenIndex, yes: *const K, no: *const K, motive: Term) Error!Term {
        const tree = t.source.tree;
        const error_token = err orelse return t.nullBranch(x, x, capture, no, yes, motive);
        if (capture) |token| if (tree.tokenTag(token) == .asterisk) return t.unsupportedAt(token, "capture by pointer", .{});
        const mark = t.binders.items.len;
        const value = try t.expression(x);
        if (value.ty == .unknown) {
            const test_ = try t.anyValue(.bool, try collapsed(t.file.arena, t.text(x)));
            const part = try t.partOf(x, value.ty);
            const ok = try t.kPointer(.{ .named = .{ .capture = try t.captureOf(capture, x), .value = part, .k = yes } });
            const failed = try t.kPointer(.{ .named = .{ .capture = try t.captureOf(error_token, x), .value = part, .k = no } });
            return t.close(mark, try t.branchBool(test_, ok, failed, motive));
        }
        if (value.ty != .error_union) return t.unsupportedAt(error_token, "capture of '{s}'", .{value.ty.name()});
        if (value.variant) |variant| {
            const ok = std.mem.eql(u8, variant, "ok");
            const payload: Value = .{ .operand = value.payload.?, .ty = if (ok) value.ty.error_union.payload.* else try t.errorSetOf(value.ty), .promised = if (ok) value.promised else null };
            return t.close(mark, try t.withPayload(if (ok) yes else no, motive, payload, null, try t.captureOf(if (ok) capture else error_token, x)));
        }
        const failed = try t.armWith(no, motive, try t.errorSetOf(value.ty), "_", null, try t.captureOf(error_token, x), null);
        const name = if (capture) |token| tree.tokenSlice(token) else "_";
        const succeeded = try t.armWith(yes, motive, value.ty.error_union.payload.*, name, null, try t.captureOf(capture, x), value.promised);
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "err", .binder = "_", .body = failed },
            .{ .name = "ok", .binder = "_", .body = succeeded },
        });
        return t.close(mark, try t.c.match(.many, try t.ref(value.operand), "_", motive, branches));
    }

    /// A prong that binds a payload of type `ty`, which the notes call
    /// `name`, and goes on with `k` as `withPayload` does. The payload
    /// meets what a callee `promised` of it, if given.
    fn armWith(t: *Translation, k: *const K, motive: Term, ty: Type, name: []const u8, narrow: ?Narrowing, capture: ?Capture, promised: ?*const Promised) Error!Term {
        const step = t.step;
        const level = try t.bind(.branch, .many, name, undefined);
        const inner = t.binders.items.len;
        var payload = try t.unpack(try t.ref(.{ .level = level }), ty);
        if (promised) |p| payload = try t.assumeEnsures(p.post, p.scope, payload, p.at);
        const body = try t.close(inner, try t.withPayload(k, motive, payload, narrow, capture));
        t.pop();
        t.step = step;
        return body;
    }

    /// The type of the error that `catch |e|` captures from a value of
    /// the error union `ty`.
    fn errorSetOf(t: *Translation, ty: Type) Allocator.Error!Type {
        const name = ty.name();
        const bang = std.mem.indexOfScalar(u8, name, '!') orelse 0;
        return .{ .error_set = .{ .name = if (bang > 0) name[0..bang] else try std.fmt.allocPrint(t.file.arena, "error set of {s}", .{name}) } };
    }

    /// `eu catch rhs`, where `rhs` is a value of the payload type or
    /// `unreachable`, which claims that `eu` is not an error.
    fn catchValue(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        const lhs, const rhs = tree.nodeData(node).node_and_node;
        const main = tree.nodeMainToken(node);
        const eu = try t.expression(lhs);
        const token: ?Ast.TokenIndex = if (tree.tokenTag(main + 1) == .pipe) main + 2 else null;
        if (eu.ty == .unknown) return t.unreadDefault(node, lhs, eu, rhs, try t.captureOf(token, lhs));
        if (eu.ty != .error_union) return t.unsupportedAt(main, "'catch' on '{s}'", .{eu.ty.name()});
        const payload = eu.ty.error_union.payload.*;
        if (eu.variant) |variant| if (std.mem.eql(u8, variant, "ok")) return .{ .operand = eu.payload.?, .ty = payload };
        const err = if (tree.nodeTag(rhs) == .unreachable_literal) err: {
            const claim = try std.fmt.allocPrint(t.file.arena, "{s} is not an error", .{try operandText(t.file.arena, tree, lhs)});
            break :err try t.kPointer(.{ .absurd = .{ .token = tree.nodeMainToken(rhs), .claim = claim, .kind = "unreachable", .assumed = false } });
        } else try t.kPointer(.{ .value = .{ .node = rhs, .ty = payload, .mode = .plain } });
        const motive = try t.refined(payload);
        const w = t.writes;
        t.joining += 1;
        const err_body = try t.armWith(err, motive, try t.errorSetOf(eu.ty), "_", null, try t.captureOf(token, lhs), null);
        t.leaveJoin(w);
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "err", .binder = "_", .body = err_body },
            .{ .name = "ok", .binder = "_", .body = try t.c.variable(0) },
        });
        const term = try t.c.match(.many, try t.ref(eu.operand), "_", motive, branches);
        try t.nameJoin(term, try collapsed(t.file.arena, t.text(node)));
        const value = try t.unpack(term, payload);
        try t.afterJoin(w);
        return value;
    }

    /// The paths of the `try`, `catch` or `orelse` `y`, whose right side may
    /// leave the statement: a prong for each variant of its operand, where
    /// the one with the payload yields it. Where `try` or `catch` unwraps a
    /// call of a function whose contract supports it, its postcondition
    /// holds of the payload.
    fn unwrapPaths(t: *Translation, split: *const Yield) Error!Term {
        var y = split;
        const tree = t.source.tree;
        const e = y.of.node;
        const tag = tree.nodeTag(e);
        const main = tree.nodeMainToken(e);
        const operand = if (tag == .@"try") tree.nodeData(e).node else tree.nodeData(e).node_and_node[0];
        const value = value: {
            if (declLiteral(tree, operand)) t.expected = y.of.ty;
            defer t.expected = null;
            break :value try t.expression(operand);
        };
        const word = tree.tokenSlice(main);
        if (tag == .@"try") {
            if (t.source.ghost) return t.failAt(main, "ghost code cannot return", .{});
            if (t.return_type != .error_union and t.return_type != .error_set) return t.unsupportedAt(main, "'try' in a function returning '{s}'", .{t.return_type.name()});
        }
        if (value.ty == .unknown) {
            const test_ = try t.anyValue(.bool, try collapsed(t.file.arena, t.text(e)));
            const part = try t.partOf(operand, value.ty);
            const ok = try t.kPointer(.{ .yield = .{ .value = try t.yieldedAs(part, y), .to = y } });
            if (tag == .@"try") return t.branchBool(test_, ok, try t.kPointer(.{ .failed = t.step.rest }), t.return_motive);
            const typed = try t.c.arena.create(Yield);
            typed.* = y.*;
            if (y.of.ty == null) typed.of.ty = part.ty;
            const default = try t.kPointer(.{ .arm = .{ .node = tree.nodeData(e).node_and_node[1], .to = typed } });
            const token: ?Ast.TokenIndex = if (tag == .@"catch" and tree.tokenTag(main + 1) == .pipe) main + 2 else null;
            return t.branchBool(test_, ok, try t.kPointer(.{ .named = .{ .capture = try t.captureOf(token, operand), .value = part, .k = default } }), t.return_motive);
        }
        const payload_ty: Type = switch (tag) {
            .@"orelse" => if (value.ty == .optional) value.ty.optional.child.* else return t.unsupportedAt(main, "'orelse' on '{s}'", .{value.ty.name()}),
            else => if (value.ty == .error_union) value.ty.error_union.payload.* else return t.unsupportedAt(main, "'{s}' on '{s}'", .{ word, value.ty.name() }),
        };
        if (tag == .@"orelse" and y.of.ty == null) if (try t.optionalDefault(tree.nodeData(e).node_and_node[1], payload_ty)) |ty| {
            const whole = try t.c.arena.create(Yield);
            whole.* = y.*;
            whole.of.ty = ty;
            y = whole;
        };
        const known: ?bool = if (tag == .@"orelse") (if (value.payload != null) true else null) else if (value.variant) |v| std.mem.eql(u8, v, "ok") else null;
        if (known == true) return t.yielded(try t.yieldedAs(.{ .operand = value.payload.?, .ty = payload_ty, .promised = if (tag == .@"orelse") null else value.promised }, y), y);
        if (known == false and tag == .@"try") return t.exitAfter(t.step.rest, true, .{ .err = value.payload.? });
        const failed = failed: switch (tag) {
            .@"try" => {
                const level = try t.bind(.branch, .many, "_", undefined);
                const body = try t.exitAfter(t.step.rest, true, .{ .err = .{ .level = level } });
                t.pop();
                break :failed body;
            },
            else => {
                // The right side gives a value of the payload's type.
                const typed = try t.c.arena.create(Yield);
                typed.* = y.*;
                if (y.of.ty == null) typed.of.ty = payload_ty;
                const k = try t.kPointer(.{ .arm = .{ .node = tree.nodeData(e).node_and_node[1], .to = typed } });
                if (tag == .@"orelse") break :failed try t.arm(k, t.return_motive);
                const capture: ?Ast.TokenIndex = if (tree.tokenTag(main + 1) == .pipe) main + 2 else null;
                if (known == false) return t.withPayload(k, t.return_motive, .{ .operand = value.payload.?, .ty = try t.errorSetOf(value.ty) }, null, try t.captureOf(capture, operand));
                break :failed try t.armWith(k, t.return_motive, try t.errorSetOf(value.ty), "_", null, try t.captureOf(capture, operand), null);
            },
        };
        const name = constNamed(tree, y.step.s.node, e) orelse try std.fmt.allocPrint(t.file.arena, "({s})", .{try collapsed(t.file.arena, t.text(e))});
        const level = try t.bind(.branch, .many, name, undefined);
        const inner = t.binders.items.len;
        var payload = try t.unpack(try t.ref(.{ .level = level }), payload_ty);
        if (value.promised) |p| payload = try t.assumeEnsures(p.post, p.scope, payload, p.at);
        const locals = try t.save();
        if (tag == .@"orelse") if (try t.placeOf(operand)) |place| {
            try t.narrowTo(place, .{ .operand = value.operand, .ty = value.ty, .payload = payload.operand });
        };
        const continued = try t.yielded(try t.yieldedAs(payload, y), y);
        try t.restore(locals);
        const succeeded = try t.close(inner, continued);
        t.pop();
        const names: [2][]const u8 = if (tag == .@"orelse") .{ "none", "some" } else .{ "err", "ok" };
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = names[0], .binder = "_", .body = failed },
            .{ .name = names[1], .binder = "_", .body = succeeded },
        });
        return t.c.match(.many, try t.ref(value.operand), "_", t.return_motive, branches);
    }

    /// Binds the postcondition `post` of a call, with the callee's names of
    /// `scope`, as a fact about `payload`: the success value of a function
    /// that returns an error union, or the payload of an optional
    /// (`Promised`). Returns `payload`, which keeps the postcondition for
    /// its own payload if it is an optional.
    fn assumeEnsures(t: *Translation, post: []const Ensures, scope: []const Local, payload: Value, at: usize) Error!Value {
        if (payload.ty == .optional) {
            if (post.len == 0) return payload;
            // Without a capture, a condition holds of a `null` too.
            for (post) |ensures| if (ensures.capture == null) try t.fact(at, try t.proposition(ensures.expr, scope, t.depth()));
            const promised = try t.c.arena.create(Promised);
            promised.* = .{ .post = post, .scope = scope, .at = at };
            var kept = payload;
            kept.promised = promised;
            return kept;
        }
        for (post) |ensures| {
            const goal = try t.proposition(ensures.expr, try t.withCapture(scope, ensures.capture, payload), t.depth());
            _ = try t.bind(.let, .zero, "_", try t.c.ann(try t.assumedHole(at), goal));
        }
        return payload;
    }

    /// The value of `node`, which the function returns as a `ty`. The paths
    /// of an `if` or `switch` that gives an optional return apart if there
    /// is a postcondition, which says nothing of a `null`.
    fn returnedValue(t: *Translation, node: Node.Index, ty: Type, mode: Mode) Error!Value {
        const optional = ty == .optional or (ty == .error_union and ty.error_union.payload.* == .optional);
        if (optional and t.contract.post.len > 0 and t.remembered(node, true) == null) switch (t.source.tree.nodeTag(node)) {
            .@"if", .if_simple, .@"switch", .switch_comma => {
                const split = t.splitAt(node, ty, true, mode);
                t.split.apart = true;
                return split;
            },
            else => {},
        };
        return t.expressionAs(node, ty, mode);
    }

    /// `return`, or `return operand`, the statement `node`, in a function
    /// that returns an error union: an error, the payload type, which Zig
    /// wraps, or an error union. The postcondition holds of the payload.
    fn errorReturn(t: *Translation, node: Node.Index, rest: *const Frame) Error!Term {
        const tree = t.source.tree;
        const token = tree.nodeMainToken(node);
        const ty = t.return_type;
        const payload_ty = ty.error_union.payload.*;
        const mode: Mode = .{ .@"return" = token };
        const operand = tree.nodeData(node).opt_node.unwrap() orelse {
            if (payload_ty != .void) return t.unsupported(node);
            return t.exitAfter(rest, false, .{ .ok = .{ .token = token } });
        };
        const source = try operandText(t.file.arena, tree, operand);
        if (declLiteral(tree, operand)) t.expected = payload_ty;
        const value = switch (tree.nodeTag(operand)) {
            .@"if", .if_simple, .@"switch", .switch_comma, .@"catch", .@"orelse" => try t.returnedValue(operand, ty, mode),
            .enum_literal, .builtin_call_two, .builtin_call_two_comma, .struct_init_dot, .struct_init_dot_comma, .struct_init_dot_two, .struct_init_dot_two_comma => try t.expressionAs(operand, payload_ty, mode),
            else => if (isNull(tree, operand)) try t.expressionAs(operand, payload_ty, mode) else try t.expression(operand),
        };
        switch (value.ty) {
            .error_set => return t.exitAfter(rest, true, .{ .err = value.operand }),
            .error_union => {
                // Its payload may coerce, as `[]u8` to `[]const u8` does.
                if (!value.ty.error_union.payload.coerces(payload_ty)) return t.mismatchAs(operand, value.ty, ty, mode);
                const err_level = try t.bind(.branch, .many, "_", undefined);
                const err = try t.exitAfter(rest, true, .{ .err = .{ .level = err_level } });
                t.pop();
                const level = try t.bind(.branch, .many, try std.fmt.allocPrint(t.file.arena, "(try {s})", .{source}), undefined);
                const inner = t.binders.items.len;
                var payload = try t.unpack(try t.ref(.{ .level = level }), payload_ty);
                if (value.promised) |p| payload = try t.assumeEnsures(p.post, p.scope, payload, p.at);
                const ok = try t.close(inner, try t.exitAfter(rest, false, .{ .ok = .{ .token = token, .result = .{ .node = operand, .value = payload } } }));
                t.pop();
                const branches = try t.c.arena.dupe(core.Branch, &.{
                    .{ .name = "err", .binder = "_", .body = err },
                    .{ .name = "ok", .binder = "_", .body = ok },
                });
                return t.c.match(.many, try t.ref(value.operand), "_", t.return_motive, branches);
            },
            else => {
                const payload = if (value.coerces(payload_ty))
                    Value{ .operand = value.operand, .ty = payload_ty, .payload = value.payload, .variant = value.variant, .promised = value.promised }
                else if (payload_ty == .optional or hasUnknown(value.ty) or hasUnknown(payload_ty))
                    try t.wrapped(operand, value, payload_ty, mode)
                else
                    return t.mismatchAs(operand, value.ty, ty, mode);
                return t.exitAfter(rest, false, .{ .ok = .{ .token = token, .result = .{ .node = operand, .value = payload } } });
            },
        }
    }

    /// The function's success value `term`, of the payload type.
    fn okReturn(t: *Translation, term: Term) Allocator.Error!Term {
        return t.okReturnOf("ok", term);
    }

    /// `term` as the `variant` of the function's error union.
    fn okReturnOf(t: *Translation, variant: []const u8, term: Term) Allocator.Error!Term {
        return t.c.ann(try t.c.inject(variant, term), t.return_motive);
    }

    /// `node` as a value of the error union type `ty`: an error, an error
    /// union with the same payload type, or a value of the payload type,
    /// which Zig wraps.
    fn errorUnionAs(t: *Translation, node: Node.Index, ty: Type, mode: Mode) Error!Value {
        const tree = t.source.tree;
        const payload_ty = ty.error_union.payload.*;
        const value = switch (tree.nodeTag(node)) {
            .enum_literal, .builtin_call_two, .builtin_call_two_comma => try t.expressionAs(node, payload_ty, mode),
            else => if (isNull(tree, node) or typedByPlace(tree, node)) try t.expressionAs(node, payload_ty, mode) else try t.expression(node),
        };
        return t.resultOf(node, value, ty, mode);
    }

    /// `value`, the value of `node`, as a value of the error union type
    /// `ty`, which Zig wraps it in if it is not one.
    fn resultOf(t: *Translation, node: Node.Index, value: Value, ty: Type, mode: Mode) Error!Value {
        const payload_ty = ty.error_union.payload.*;
        const variant: []const u8, const term = switch (value.ty) {
            .error_set => .{ "err", try t.ref(value.operand) },
            .error_union => return t.coerced(node, value, ty, mode),
            else => term: {
                const payload = if (value.coerces(payload_ty))
                    Value{ .operand = value.operand, .ty = payload_ty, .payload = value.payload, .variant = value.variant, .promised = value.promised }
                else if (payload_ty == .optional or hasUnknown(value.ty) or hasUnknown(payload_ty))
                    try t.wrapped(node, value, payload_ty, mode)
                else
                    return t.mismatchAs(node, value.ty, ty, mode);
                break :term .{ "ok", try t.refineValue(node, payload, payload_ty) };
            },
        };
        const level = try t.bind(.let, .many, "_", try t.c.ann(try t.c.inject(variant, term), try t.coreType(ty)));
        return .{ .operand = .{ .level = level }, .ty = ty };
    }

    /// The capture at `token`, if there is one, of what `x` holds.
    fn captureOf(t: *Translation, token: ?Ast.TokenIndex, x: Node.Index) Error!?Capture {
        // What a value known only at run time holds is too.
        return .{ .token = token orelse return null, .known = if (try t.comptimeKnown(x) == false) false else null };
    }

    /// Goes on with `k`, where `narrow`, if given, says what `payload`
    /// shows about a place, and `capture`, if given, names it. The locals
    /// are as before afterwards.
    fn withPayload(t: *Translation, k: *const K, motive: Term, payload: Value, narrow: ?Narrowing, capture: ?Capture) Error!Term {
        const locals = try t.save();
        if (narrow) |n| {
            const v: Value = .{ .operand = n.value.operand, .ty = n.value.ty, .payload = payload.operand, .variant = n.variant };
            if (n.place) |place| try t.narrowTo(place, v);
            _ = try t.notePart(v.operand, .held, v);
        }
        if (capture) |c| {
            const name = t.source.tree.tokenSlice(c.token);
            if (!std.mem.eql(u8, name, "_")) try t.locals.append(t.c.arena, .{ .name = name, .value = payload, .mutable = false, .ghost = t.source.ghost, .known = c.known });
        }
        const body = try t.runK(k, motive);
        try t.restore(locals);
        return body;
    }

    /// The payload of the variant of `u`, a value of the union `un`, that
    /// `node` reads: if another variant is active, the path is impossible.
    fn variantOf(t: *Translation, node: Node.Index, u: Value, un: Type.Container) Error!Value {
        const tree = t.source.tree;
        const lhs, const field = tree.nodeData(node).node_and_token;
        const name = tree.tokenSlice(field);
        const variants = try t.membersOf(u.ty);
        const m = memberNamed(variants, name) orelse return t.unsupportedAt(field, "field '{s}' of '{s}'", .{ name, un.name });
        if (u.variant) |active| if (std.mem.eql(u8, active, name)) return .{ .operand = u.payload.?, .ty = m.ty.* };
        const motive = try t.refined(m.ty.*);
        const claim = try std.fmt.allocPrint(t.file.arena, "{s} == .{s}", .{ try operandText(t.file.arena, tree, lhs), name });
        const inactive = try t.kPointer(.{ .absurd = .{ .token = field, .claim = claim, .kind = "inactive union field", .assumed = false } });
        const branches = try t.c.arena.alloc(core.Branch, variants.len);
        for (variants, branches) |v, *b| b.* = .{
            .name = v.name,
            .binder = "_",
            .body = if (std.mem.eql(u8, v.name, name)) try t.c.variable(0) else try t.arm(inactive, motive),
        };
        const term = try t.c.match(.many, try t.ref(u.operand), "_", motive, branches);
        try t.nameJoin(term, try collapsed(t.file.arena, t.text(node)));
        const payload = try t.unpack(term, m.ty.*);
        _ = try t.notePart(u.operand, .held, .{ .operand = u.operand, .ty = u.ty, .payload = payload.operand, .variant = name });
        return payload;
    }

    /// Records that `place` holds `value` until its local is assigned.
    fn narrowTo(t: *Translation, place: Place, value: Value) Allocator.Error!void {
        const local = &t.locals.items[place.local];
        if (place.path.len == 0) {
            local.value = value;
            return;
        }
        const narrowed = try t.c.arena.alloc(Narrowed, local.narrowed.len + 1);
        @memcpy(narrowed[0..local.narrowed.len], local.narrowed);
        narrowed[local.narrowed.len] = .{ .path = place.path, .value = value };
        local.narrowed = narrowed;
    }

    /// The local, and the path of fields in it, that `node` names, as `s`
    /// and `.a.b` for `s.a.b`, if it names one.
    fn placeOf(t: *Translation, node: Node.Index) Allocator.Error!?Place {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .identifier => {
                const index = t.localIndex(tree.tokenSlice(tree.nodeMainToken(node))) orelse return null;
                return .{ .local = index, .path = "" };
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                const inner = try t.placeOf(lhs) orelse return null;
                // A field through a pointer is memory, which writes change
                // without naming the local.
                if (try t.placeType(lhs)) |ty| if (ty == .pointer) return null;
                return .{ .local = inner.local, .path = try std.fmt.allocPrint(t.c.arena, "{s}.{s}", .{ inner.path, tree.tokenSlice(field) }) };
            },
            else => return null,
        }
    }

    /// The type of the local, or of the field of a struct or variant of a
    /// union that is part of one, that `node` names, if it names one.
    fn placeType(t: *Translation, node: Node.Index) Allocator.Error!?Type {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .identifier => {
                const index = t.localIndex(tree.tokenSlice(tree.nodeMainToken(node))) orelse return null;
                return t.locals.items[index].value.ty;
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                const outer = try t.placeType(lhs) orelse return null;
                if (outer != .structure and outer != .tagged_union) return null;
                const members = try t.membersOf(outer);
                return (memberNamed(members, tree.tokenSlice(field)) orelse return null).ty.*;
            },
            else => return null,
        }
    }

    /// The value that a test showed `place` holds, if one did. The latest
    /// test wins.
    fn narrowedAt(t: *Translation, place: Place) ?Value {
        const narrowed = t.locals.items[place.local].narrowed;
        var i = narrowed.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, narrowed[i].path, place.path)) return narrowed[i].value;
        }
        return null;
    }

    fn expression(t: *Translation, node: Node.Index) Error!Value {
        if (t.remembered(node, false)) |value| return value;
        const value = t.withHeld(try t.evaluate(node));
        try t.remember(node, value, false);
        return value;
    }

    fn evaluate(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        if (t.splitsHere(node)) {
            const ty = switch (tree.nodeTag(node)) {
                .@"if", .if_simple, .@"switch", .switch_comma => try t.joinOf(node),
                else => null,
            };
            return t.splitAt(node, ty, false, .plain);
        }
        switch (tree.nodeTag(node)) {
            .number_literal, .char_literal => return t.literal(node),
            .string_literal, .multiline_string_literal => return t.string(node),
            .array_init_one, .array_init_one_comma, .array_init, .array_init_comma => return t.typedArray(node),
            .struct_init_dot, .struct_init_dot_comma, .struct_init_dot_two, .struct_init_dot_two_comma, .array_init_dot, .array_init_dot_comma, .array_init_dot_two, .array_init_dot_two_comma => return t.dotLiteralAs(node, t.untyped()),
            .negation => switch (tree.nodeTag(tree.nodeData(node).node)) {
                .number_literal, .char_literal => return t.literal(node),
                else => return t.negate(node),
            },
            .negation_wrap => {
                const x = try t.expression(tree.nodeData(node).node);
                if (x.ty == .unknown) return t.unreadResult(node, x.ty);
                if (x.ty != .int) return t.unsupportedAt(tree.nodeMainToken(node), "'-%' on '{s}'", .{x.ty.name()});
                const r: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.sub, &.{ try t.c.int(0), try t.ref(x.operand) })) };
                return t.wrap(node, r, x.ty.int);
            },
            // `~x` of an unsigned `x` is the maximum less `x`.
            .bit_not => {
                const x = try t.expression(tree.nodeData(node).node);
                if (x.ty == .unknown) return t.unreadResult(node, x.ty);
                if (x.ty != .int) return t.unsupportedAt(tree.nodeMainToken(node), "'~' on '{s}'", .{x.ty.name()});
                if (x.ty.int.min < 0) return t.anyValue(x.ty, try collapsed(t.file.arena, t.text(node)));
                return .{ .operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.sub, &.{ try t.c.int(x.ty.int.max), try t.ref(x.operand) })) }, .ty = x.ty };
            },
            .identifier => {
                const name = totality.plainName(tree.tokenSlice(tree.nodeMainToken(node)));
                if (t.localIndex(name)) |index| return t.locals.items[index].value;
                if (t.findConstant(name)) |value| return value;
                if (std.mem.eql(u8, name, "true")) return .{ .operand = .{ .boolean = true }, .ty = .bool };
                if (std.mem.eql(u8, name, "false")) return .{ .operand = .{ .boolean = false }, .ty = .bool };
                if (std.mem.eql(u8, name, "null")) return t.unsupportedAt(tree.nodeMainToken(node), "'null' without an optional type", .{});
                if (try t.declaredAt(tree.nodeMainToken(node))) |d| if (try t.globalValue(d, name)) |value| return value;
                if (try t.functionNamed(node) != null) return t.anyValue(t.untyped(), name);
                return t.undeclared(node);
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                const name = tree.tokenSlice(field);
                if (try t.placeOf(node)) |place| if (t.narrowedAt(place)) |v| return v;
                if (try t.namedContainer(lhs)) |ty| return t.declaredValue(node, ty, name);
                var target = try t.expression(lhs);
                // Zig reads a field through a pointer as through `p.*`.
                if (target.ty == .pointer and target.ty.pointer.child.* != .array) target = t.withHeld(try t.pointee(target));
                switch (target.ty) {
                    .structure => |st| {
                        const m = memberNamed(try t.membersOf(target.ty), name) orelse {
                            // Zig checks that the library's type has it.
                            if (st.table()) return t.anyValue(t.untyped(), try collapsed(t.file.arena, t.text(node)));
                            return t.unsupportedAt(field, "field '{s}' of '{s}'", .{ name, st.name });
                        };
                        return t.fieldOf(target, name, m.ty.*);
                    },
                    .tagged_union => |u| return t.variantOf(node, target, u),
                    .unknown => |u| return t.unreadField(node, target, u),
                    else => {},
                }
                if (!std.mem.eql(u8, name, "len")) return t.unsupported(node);
                return try t.length(target) orelse t.unsupported(node);
            },
            .grouped_expression => return t.expression(tree.nodeData(node).node_and_token[0]),
            .add, .sub, .mul, .add_wrap, .sub_wrap, .mul_wrap, .add_sat, .sub_sat, .mul_sat, .bit_and, .bit_or, .bit_xor, .div, .mod, .shl, .shr => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                return t.operation(node, opOf(tree.nodeTag(node)).?, lhs, rhs, t.text(node));
            },
            .array_access => return t.element(node),
            .array_cat => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                const a = try t.asSlice(lhs);
                const b = try t.asSlice(rhs);
                if (a.ty != .slice or b.ty != .slice) return t.mismatch(node, a.ty, b.ty);
                var ty = a.ty;
                ty.slice.mutable = false;
                const both = try t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
                const len = (try t.length(both)).?.operand;
                const first = (try t.length(a)).?.operand;
                const second = (try t.length(b)).?.operand;
                try t.fact(t.offset(tree.nodeMainToken(node)), try t.intEq(try t.ref(len), try t.call(.add, &.{ try t.ref(first), try t.ref(second) })));
                return both;
            },
            .deref => {
                const p = try t.expression(tree.nodeData(node).node);
                if (p.ty == .unknown) return t.partOf(node, p.ty);
                if (p.ty != .pointer) return t.unsupported(node);
                return t.pointee(p);
            },
            .slice_open, .slice, .slice_sentinel => return t.sliceOf(node),
            .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                var buffer: [2]Node.Index = undefined;
                const params = tree.builtinCallParams(&buffer, node).?;
                for ([_][]const u8{ "@divTrunc", "@divFloor", "@divExact", "@rem", "@mod" }) |builtin| {
                    if (std.mem.eql(u8, name, builtin) and params.len == 2) return t.divisionBuiltin(node, name, params[0], params[1]);
                }
                if ((std.mem.eql(u8, name, "@min") or std.mem.eql(u8, name, "@max")) and params.len >= 2) return t.extremum(node, params);
                if (std.mem.eql(u8, name, "@as") and params.len == 2) return t.expressionAs(params[1], try t.typeOf(params[0]), .plain);
                return try t.anyBuiltin(node, name, params) orelse t.unsupported(node);
            },
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or, .bool_not => {
                const w = t.writes;
                t.joining += 1;
                const term = try t.branch(.{ .expr = node }, &k_true, &k_false, try t.c.builtin(.Bool));
                t.leaveJoin(w);
                const value: Value = .{ .operand = .{ .level = try t.bind(.let, .many, "_", term) }, .ty = .bool };
                try t.afterJoin(w);
                return value;
            },
            .@"if", .if_simple, .@"switch", .switch_comma => return t.expressionAs(node, try t.joinTypeOf(node), .plain),
            .call_one, .call_one_comma, .call, .call_comma => return t.callExpression(node),
            .unwrap_optional => return t.unwrap(node),
            .@"orelse" => return t.orElse(node),
            .struct_init_one, .struct_init_one_comma, .struct_init, .struct_init_comma => {
                var buffer: [2]Node.Index = undefined;
                const type_expr = tree.fullStructInit(&buffer, node).?.ast.type_expr.unwrap().?;
                const ty = try t.typeOf(type_expr);
                if (ty != .structure and ty != .tagged_union) return t.unsupported(node);
                return t.initValue(node, ty);
            },
            .@"catch" => return t.catchValue(node),
            .address_of => {
                const operand = tree.nodeData(node).node;
                return if (dotLiteral(tree, operand)) t.literalAddress(node, operand, t.untyped()) else t.addressValue(node);
            },
            .error_value => return t.errorValue(tree.tokenSlice(tree.nodeMainToken(node) + 2)),
            else => return t.unsupported(node),
        }
    }

    /// The value of the call `node` of the builtin `name`, for one that
    /// cannot trap and of whose result zct knows only the type. Null for any
    /// other.
    fn anyBuiltin(t: *Translation, node: Node.Index, name: []const u8, params: []const Node.Index) Error!?Value {
        const source = try collapsed(t.file.arena, t.text(node));
        const text_ty: Type = .{ .slice = .{ .name = "[]const u8", .elem = &byte, .mutable = false } };
        for ([_][]const u8{ "@typeName", "@embedFile" }) |builtin| {
            if (std.mem.eql(u8, name, builtin)) return try t.anyValue(text_ty, source);
        }
        const in_bits = std.mem.eql(u8, name, "@bitSizeOf");
        if (in_bits or std.mem.eql(u8, name, "@sizeOf")) {
            const ty = try t.typeOf(params[0]);
            if (ty == .int) switch (ty.int.width()) {
                8, 16, 32, 64, 128 => |width| return .{ .operand = .{ .int = if (in_bits) width else width / 8 }, .ty = .comptime_int },
                else => {},
            };
            return try t.anyValue(t.untyped(), source);
        }
        for ([_][]const u8{ "@hasDecl", "@hasField", "@inComptime" }) |builtin| {
            if (std.mem.eql(u8, name, builtin)) return try t.anyValue(.bool, source);
        }
        const field = std.mem.eql(u8, name, "@field");
        // Code may write the field through what this gives.
        if (field and try t.localHolding(params[0]) != null) {
            var address: ?Address = null;
            _ = try t.addressOf(params[0], params[0], null, &address);
            if (address) |a| try t.escaped(a);
        }
        if (field) return try t.anyValue(t.untyped(), source);
        for ([_][]const u8{ "@src", "@typeInfo", "@offsetOf" }) |builtin| {
            if (std.mem.eql(u8, name, builtin)) return try t.anyValue(t.untyped(), source);
        }
        if (params.len != 1) return null;
        for ([_][]const u8{ "@clz", "@ctz", "@popCount" }) |builtin| if (std.mem.eql(u8, name, builtin)) {
            const x = try t.expression(params[0]);
            if (x.ty == .unknown) return try t.anyValue(x.ty, source);
            if (x.ty != .int) return null;
            const bits = x.ty.int.width();
            const n = try t.anyValue(.{ .int = (try fittingRange(t.file.arena, 0, bits)).? }, source);
            try t.fact(t.offset(t.source.tree.nodeMainToken(node)), try t.call(.le, &.{ try t.ref(n.operand), try t.c.int(bits) }));
            return n;
        };
        if (std.mem.eql(u8, name, "@abs")) {
            const x = try t.expression(params[0]);
            if (x.ty == .unknown) return try t.anyValue(x.ty, source);
            if (x.ty != .int) return null;
            if (x.ty.int.min >= 0) return x;
            const n = try t.anyValue(.{ .int = (try fittingRange(t.file.arena, 0, -x.ty.int.min)) orelse return null }, source);
            const at = t.offset(t.source.tree.nodeMainToken(node));
            try t.fact(at, try t.call(.le, &.{ try t.ref(x.operand), try t.ref(n.operand) }));
            try t.fact(at, try t.call(.le, &.{ try t.call(.sub, &.{ try t.c.int(0), try t.ref(x.operand) }), try t.ref(n.operand) }));
            return n;
        }
        for ([_][]const u8{ "@tagName", "@errorName" }) |builtin| if (std.mem.eql(u8, name, builtin)) {
            const x = try t.expression(params[0]);
            if (x.ty == .unknown) try t.assumeSafe(t.source.tree.nodeMainToken(node), x.ty);
            return try t.anyValue(text_ty, source);
        };
        if (std.mem.eql(u8, name, "@intFromBool")) {
            _ = try t.expressionAs(params[0], .bool, .plain);
            return try t.anyValue(.{ .int = Int.named("u1").? }, source);
        }
        if (std.mem.eql(u8, name, "@backingInt")) {
            const x = try t.expression(params[0]);
            const c = switch (x.ty) {
                .enumeration => |c| c,
                .unknown => |u| try t.unreadContainer(u),
                else => null,
            };
            const ty: Type = ty: {
                const saved = t.source;
                defer t.source = saved;
                const declared = c orelse break :ty t.untyped();
                t.source = try t.sourceOf(declared.unit);
                var buffer: [2]Node.Index = undefined;
                const arg = t.source.tree.fullContainerDecl(&buffer, declared.node).?.ast.arg.unwrap() orelse break :ty t.untyped();
                break :ty try t.typeOf(arg);
            };
            return try t.anyValue(ty, source);
        }
        return null;
    }

    /// The type that `node` names where code reads a member of it, as
    /// `Kind` of `Kind.a` or `core.Kind` of `core.Kind.a`: not a value, whose
    /// name starts with a local or a constant.
    fn namedContainer(t: *Translation, node: Node.Index) Allocator.Error!?Type {
        const tree = t.source.tree;
        var root = node;
        while (tree.nodeTag(root) == .field_access) root = tree.nodeData(root).node_and_token[0];
        switch (tree.nodeTag(root)) {
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(root));
                if (t.localIndex(name) != null or t.findConstant(name) != null) return null;
            },
            // `List(u8)`: a function that returns a type has a name that
            // starts with a capital letter.
            .call_one, .call_one_comma, .call, .call_comma => {
                var buffer: [1]Node.Index = undefined;
                const fn_expr = tree.fullCall(&buffer, root).?.ast.fn_expr;
                if (!std.ascii.isUpper(tree.tokenSlice(tree.lastToken(fn_expr))[0])) return null;
            },
            else => return null,
        }
        const ty = try t.readType(node) orelse return null;
        return switch (ty) {
            .structure, .enumeration, .tagged_union, .error_set, .unknown => ty,
            else => null,
        };
    }

    /// `error.name`.
    fn errorValue(t: *Translation, name: []const u8) Error!Value {
        return .{
            .operand = .{ .level = try t.bind(.let, .many, "_", try t.unit()) },
            .ty = .{ .error_set = .{ .name = try std.fmt.allocPrint(t.file.arena, "error{{{s}}}", .{name}) } },
        };
    }

    /// The value of `T.name` (`node`), where `T` names the type `ty`: a
    /// variant of an enum, a variant of a union with no payload, an error of
    /// an error set, or a `const` of the type, whose value zct knows only if
    /// `constant` gives it one.
    fn declaredValue(t: *Translation, node: Node.Index, ty: Type, name: []const u8) Error!Value {
        const field = t.source.tree.nodeData(node).node_and_token[1];
        const c = switch (ty) {
            .enumeration, .structure, .tagged_union => |c| c,
            // Zig checks that the set has it.
            .error_set => return t.errorValue(name),
            // Zig checks that an opaque namespace declares it.
            .unknown => return t.anyValue(.{ .unknown = .{ .name = t.text(node), .unit = t.source.unit } }, t.text(node)),
            else => return t.unsupported(node),
        };
        if (ty != .structure and memberNamed(try t.membersOf(ty), name) != null)
            return if (ty == .enumeration) t.enumValue(node, c, name) else t.unionValue(c, field, null);
        const d = try t.memberOf(c, name) orelse return t.unsupported(node);
        return try t.globalValue(d, t.text(node)) orelse t.unsupported(node);
    }

    /// The value of the constant or variable `d` of a container, printed as
    /// `source`: the integer or literal it is declared with, or else any
    /// value of its type, the same at each read of a constant. Null if `d`
    /// is no value.
    fn globalValue(t: *Translation, d: Declared, source: []const u8) Error!?Value {
        const declaring = try t.sourceOf(d.unit);
        const decl = declaring.tree.fullVarDecl(d.decl) orelse return null;
        const is_constant = declaring.tree.tokenTag(decl.ast.mut_token) == .keyword_const;
        const init = decl.ast.init_node.unwrap();
        if (try t.constantAt(d)) |x| return x.typed();
        if (try t.libraryLength(d)) |of| return try t.unpack(try t.libraryNumber(of), .{ .int = usize_type });
        var own: std.ArrayList(TypeBinding) = .empty;
        try own.appendSlice(t.c.arena, d.args);
        const ty: Type = if (decl.ast.type_node.unwrap()) |type_node|
            try t.declType(declaring, &own, type_node)
        else ty: {
            const saved = t.source;
            t.source = declaring;
            defer t.source = saved;
            break :ty try t.literalType(init orelse return null) orelse .{ .unknown = .{ .name = source, .unit = d.unit, .node = d.decl } };
        };
        const id: Operand = .{ .int = @as(Number, d.unit) << 32 | @backingInt(d.decl) };
        if (is_constant) if (t.partRead(id, .global)) |value| return value;
        const value = if (init != null and is_constant and declaring.tree.nodeTag(init.?) == .string_literal and ty == .slice) string: {
            const saved = t.source;
            t.source = declaring;
            defer t.source = saved;
            break :string try t.string(init.?);
        } else try t.anyValue(ty, source);
        if (is_constant) try t.parts.append(t.c.arena, .{ .of = id, .how = .global, .value = value, .depth = t.binders.items.len });
        return value;
    }

    /// The type that the literal `node` says it has, if it says so.
    pub fn literalType(t: *Translation, node: Node.Index) Allocator.Error!?Type {
        const tree = t.source.tree;
        var buffer: [2]Node.Index = undefined;
        if (tree.fullStructInit(&buffer, node)) |full| return try t.typeOf(full.ast.type_expr.unwrap() orelse return null);
        if (tree.fullArrayInit(&buffer, node)) |full| {
            const type_expr = full.ast.type_expr.unwrap() orelse return null;
            const array = tree.fullArrayType(type_expr) orelse return try t.typeOf(type_expr);
            return .{ .array = .{
                .name = try std.fmt.allocPrint(t.file.arena, "[{d}]{s}", .{ full.ast.elements.len, t.text(array.ast.elem_type) }),
                .len = full.ast.elements.len,
                .elem = try t.typePointer(try t.typeOf(array.ast.elem_type)),
            } };
        }
        return switch (tree.nodeTag(node)) {
            .string_literal => .{ .slice = .{ .name = "[]const u8", .elem = &byte, .mutable = false } },
            .identifier => for ([_][]const u8{ "true", "false" }) |name| {
                if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), name)) break .bool;
            } else null,
            .address_of => try t.pointerTo(try t.literalType(tree.nodeData(node).node) orelse return null, false),
            else => null,
        };
    }

    /// The integer literal `node`: a number, a char, or a negated one.
    fn literalInt(t: *Translation, node: Node.Index) Error!Number {
        const tree = t.source.tree;
        const slice = tree.tokenSlice(tree.nodeMainToken(node));
        switch (tree.nodeTag(node)) {
            .number_literal => switch (std.zig.parseNumberLiteral(slice)) {
                .int => |n| return n,
                .big_int => if (std.fmt.parseInt(Number, slice, 0)) |n| return n else |_| {},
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

    /// `.name`, the constant `pub const name: S = ...` of `st`, a struct of
    /// the std table, such as `ArrayList(T).empty`: a value of `st` that
    /// zct knows nothing about but its type, as if loaded from memory.
    fn tableConstant(t: *Translation, node: Node.Index, st: Type.Container) Error!Value {
        const name = t.source.tree.tokenSlice(t.source.tree.nodeMainToken(node));
        const table = t.file.table;
        var buffer: [2]Node.Index = undefined;
        const decl = table.member(table.tree.fullContainerDecl(&buffer, st.node).?.ast.members, name) orelse return t.unsupported(node);
        const var_decl = table.tree.fullVarDecl(decl) orelse return t.unsupported(node);
        const type_node = var_decl.ast.type_node.unwrap() orelse return t.unsupported(node);
        var own: std.ArrayList(TypeBinding) = .empty;
        try own.appendSlice(t.c.arena, st.args);
        const decl_ty = try t.declType(t.table_source, &own, type_node);
        if (decl_ty != .structure or !decl_ty.structure.same(st)) return t.unsupported(node);
        const ty: Type = .{ .structure = st };
        return t.anyValue(ty, try std.fmt.allocPrint(t.c.arena, "{s}.{s}", .{ st.name, name }));
    }

    /// The struct or union literal `node`, such as `.{ .a = 1 }` or
    /// `S{ .a = 1 }`, as a value of `ty`. A struct field it leaves out
    /// takes its default. A struct of the std table has no literal: its
    /// fields are not all in the table.
    fn initValue(t: *Translation, node: Node.Index, ty: Type) Error!Value {
        const tree = t.source.tree;
        var buffer: [2]Node.Index = undefined;
        const full = tree.fullStructInit(&buffer, node).?;
        const st = switch (ty) {
            .structure => |st| st,
            .tagged_union => |u| {
                if (full.ast.fields.len != 1) return t.unsupportedAt(tree.firstToken(node), "'{s}' literal without exactly one field", .{u.name});
                const init = full.ast.fields[0];
                return t.unionValue(u, tree.firstToken(init) - 2, init);
            },
            else => unreachable,
        };
        if (st.table()) return t.unsupportedAt(tree.firstToken(node), "'{s}' literal", .{st.name});
        const members = try t.membersOf(ty);
        const n = members.len;
        const values = try t.c.arena.alloc(?Value, n);
        @memset(values, null);
        const nodes = try t.c.arena.alloc(Node.Index, n);
        const sources = try t.c.arena.alloc(*const Source, n);
        for (full.ast.fields) |init| {
            const token = tree.firstToken(init) - 2;
            const name = tree.tokenSlice(token);
            const i = for (members, 0..) |f, i| {
                if (std.mem.eql(u8, f.name, name)) break i;
            } else return t.unsupportedAt(token, "field '{s}' of '{s}'", .{ name, st.name });
            if (values[i] != null) return t.unsupportedAt(token, "second value of field '{s}'", .{name});
            values[i] = try t.expressionAs(init, members[i].ty.*, .plain);
            nodes[i] = init;
            sources[i] = t.source;
        }
        const source = t.source;
        defer t.source = source;
        for (members, values, nodes, sources) |f, *v, *init, *from| {
            if (v.* != null) continue;
            const default = f.default orelse return t.unsupportedAt(tree.firstToken(node), "'{s}' literal without field '{s}'", .{ st.name, f.name });
            // A default is an expression of the struct's file, even in
            // ghost code. Of the names of another file, zct reads only
            // those of integers.
            t.source = try t.sourceOf(st.unit);
            const known = if (st.unit != t.file.index) try t.constant(default) else null;
            v.* = if (known) |x|
                try t.coerced(default, x.typed(), f.ty.*, .plain)
            else if (st.unit == t.file.index or simpleDefault(t.source.tree, default))
                try t.expressionAs(default, f.ty.*, .plain)
            else
                try t.anyValue(f.ty.*, t.text(default));
            t.source = source;
            init.* = default;
            from.* = try t.sourceOf(st.unit);
        }
        const fields = try t.c.arena.alloc(core.Field, n);
        for (members, values, nodes, sources, fields) |f, v, init, from, *field| {
            t.source = from;
            field.* = .{ .name = f.name, .term = try t.refineValue(init, v.?, f.ty.*) };
        }
        t.source = source;
        const term = try t.c.ann(try t.c.record(fields), try t.coreType(ty));
        const value: Value = .{ .operand = .{ .level = try t.bind(.let, .many, "_", term) }, .ty = ty };
        if (t.rulesOf(ty).len > 0) {
            for (members, values) |f, v| _ = try t.notePart(value.operand, .{ .field = f.name }, v.?);
            try t.claimRules(tree.firstToken(node), value, null, false);
        }
        return value;
    }

    /// The union literal that makes the variant at `token` of `u` active,
    /// with the payload `init`, or with none if `init` is null, as `.a`
    /// does.
    fn unionValue(t: *Translation, u: Type.Container, token: Ast.TokenIndex, init: ?Node.Index) Error!Value {
        const tree = t.source.tree;
        const name = tree.tokenSlice(token);
        const ty: Type = .{ .tagged_union = u };
        const m = memberNamed(try t.membersOf(ty), name) orelse return t.unsupportedAt(token, "field '{s}' of '{s}'", .{ name, u.name });
        const payload, const term = if (init) |n| payload: {
            const v = try t.expressionAs(n, m.ty.*, .plain);
            break :payload .{ v, try t.refineValue(n, v, m.ty.*) };
        } else payload: {
            if (m.ty.* != .void) return t.unsupportedAt(token, "'.{s}' without a payload", .{name});
            const v: Value = .{ .operand = .{ .level = try t.bind(.let, .many, "_", try t.unit()) }, .ty = .void };
            break :payload .{ v, try t.ref(v.operand) };
        };
        const level = try t.bind(.let, .many, "_", try t.c.ann(try t.c.inject(name, term), try t.coreType(ty)));
        return .{ .operand = .{ .level = level }, .ty = ty, .payload = payload.operand, .variant = name };
    }

    fn enumValue(t: *Translation, node: Node.Index, e: Type.Container, variant: []const u8) Error!Value {
        const ty: Type = .{ .enumeration = e };
        _ = memberNamed(try t.membersOf(ty), variant) orelse return t.unsupported(node);
        const injected = try t.c.ann(try t.c.inject(variant, try t.c.record(&.{})), try t.coreType(ty));
        const value: Value = .{ .operand = .{ .level = try t.bind(.let, .many, "_", injected) }, .ty = ty };
        try t.noteVariant(value.operand, variant, true);
        return value;
    }

    /// The type of the `if` or `switch` `node` by Zig's peer type
    /// resolution of its prongs.
    fn joinTypeOf(t: *Translation, node: Node.Index) Error!Type {
        const ty = try t.joinOf(node) orelse return t.unsupported(node);
        if (ty == .comptime_int) {
            const main = t.source.tree.nodeMainToken(node);
            return t.unsupportedAt(main, "'{s}' of type 'comptime_int'", .{t.source.tree.tokenSlice(main)});
        }
        return ty;
    }

    fn joinOf(t: *Translation, node: Node.Index) Error!?Type {
        const tree = t.source.tree;
        const Typed = struct { node: Node.Index, capture: ?Ast.TokenIndex = null, ty: ?Type = null };
        var prongs: std.ArrayList(Typed) = .empty;
        switch (tree.nodeTag(node)) {
            .@"if", .if_simple => {
                const full = tree.fullIf(node).?;
                const tested = if (full.payload_token != null) try t.prongType(full.ast.cond_expr) else null;
                try prongs.append(t.c.arena, .{ .node = full.ast.then_expr, .capture = full.payload_token, .ty = if (tested) |ty| switch (ty) {
                    .optional => |o| o.child.*,
                    .error_union => |e| e.payload.*,
                    else => null,
                } else null });
                if (full.ast.else_expr.unwrap()) |e| try prongs.append(t.c.arena, .{ .node = e, .capture = full.error_token, .ty = if (tested) |ty| if (ty == .error_union) try t.errorSetOf(ty) else null else null });
            },
            .@"switch", .switch_comma => {
                const full = tree.fullSwitch(node).?;
                var scrutinee: ?Type = null;
                const cases = try t.c.arena.alloc(Ast.full.SwitchCase, full.ast.cases.len);
                for (full.ast.cases, cases) |case_node, *case| case.* = tree.fullSwitchCase(case_node).?;
                for (cases) |case| {
                    var prong: Typed = .{ .node = case.ast.target_expr, .capture = case.payload_token };
                    if (case.payload_token != null) {
                        if (scrutinee == null) scrutinee = try t.prongType(full.ast.condition);
                        // An `inline` prong is one for each of its variants.
                        if (scrutinee) |u| if (u == .tagged_union and case.inline_token != null) {
                            for (try t.membersOf(u)) |m| {
                                if (try t.prongFor(cases, m.name)) |named| {
                                    if (named.ast.target_expr != prong.node) continue;
                                } else if (case.ast.values.len > 0) continue;
                                prong.ty = m.ty.*;
                                try prongs.append(t.c.arena, prong);
                            }
                            continue;
                        };
                        prong.ty = scrutinee;
                        if (scrutinee) |u| if (u == .tagged_union and case.ast.values.len > 0) {
                            prong.ty = if (memberNamed(try t.membersOf(u), tree.tokenSlice(tree.lastToken(case.ast.values[0])))) |m| m.ty.* else null;
                        };
                    }
                    try prongs.append(t.c.arena, prong);
                }
            },
            else => return t.unsupported(node),
        }
        var joined: ?Type = null;
        var nullable = false;
        for (prongs.items) |prong| {
            const locals = t.locals.items.len;
            const binders = t.binders.items.len;
            // Any value of the capture's type will do.
            if (prong.ty) |ty| if (tree.tokenTag(prong.capture.?) == .identifier) {
                try t.locals.append(t.c.arena, .{ .name = tree.tokenSlice(prong.capture.?), .value = try t.anyValue(ty, "_"), .mutable = false });
            };
            const found = try t.prongType(prong.node);
            t.locals.shrinkRetainingCapacity(locals);
            t.unbind(binders);
            var bare = prong.node;
            while (tree.nodeTag(bare) == .grouped_expression) bare = tree.nodeData(bare).node_and_token[0];
            if (isNull(tree, bare)) nullable = true;
            const ty = found orelse continue;
            joined = if (joined) |j| joinedType(j, ty) orelse return t.mismatch(prong.node, j, ty) else ty;
        }
        if (nullable) if (joined) |j| if (j != .optional and j != .unknown and j != .comptime_int) {
            joined = .{ .optional = .{ .name = try std.fmt.allocPrint(t.file.arena, "?{s}", .{j.name()}), .child = try t.typePointer(j) } };
        };
        return joined;
    }

    /// The type that holds the values of both prongs' types `a` and `b`:
    /// one of them, or null if zct does not see that it does.
    fn joinedType(a: Type, b: Type) ?Type {
        if (b.coerces(a)) return a;
        if (a.coerces(b)) return b;
        if (a == .unknown) return a;
        if (b == .unknown) return b;
        for ([_][2]Type{ .{ a, b }, .{ b, a } }) |pair| switch (pair[0]) {
            .optional => |o| if (pair[1].coerces(o.child.*)) return pair[0],
            .error_union => |e| if (pair[1] == .error_set or pair[1].coerces(e.payload.*)) return pair[0],
            else => {},
        };
        return null;
    }

    /// The type of the prong `node` on its own, or null if it takes the
    /// type of the others, as an enum literal does. Translates it and then
    /// drops what that bound.
    fn prongType(t: *Translation, node: Node.Index) Error!?Type {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .grouped_expression => return t.prongType(tree.nodeData(node).node_and_token[0]),
            .enum_literal, .unreachable_literal => return null,
            .@"return", .@"break", .@"continue" => return null,
            .block_two, .block_two_semicolon, .block, .block_semicolon => if (blockLabel(tree, node) == null) return null,
            .identifier => if (isNull(tree, node)) return null,
            .@"if", .if_simple, .@"switch", .switch_comma => return t.joinOf(node),
            .call_one, .call_one_comma, .call, .call_comma => if (try t.calledType(node)) |ty| if (never(ty)) return null,
            .builtin_call_two, .builtin_call_two_comma => if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@panic")) return null,
            else => {},
        }
        const step = t.step;
        defer t.step = step;
        // Nothing of this stays but the type: what it wrote is forgotten too.
        const locals = try t.save();
        const binders = t.binders.items.len;
        const obligations = t.obligations.items.len;
        const escapes = t.escapes.items.len;
        const holes = t.c.holes;
        const writes = t.writes;
        defer {
            t.locals.items.len = locals.len;
            @memcpy(t.locals.items, t.saved.items[locals.at..][0..locals.len]);
            t.saved.shrinkRetainingCapacity(locals.at);
            t.unbind(binders);
            t.obligations.shrinkRetainingCapacity(obligations);
            t.escapes.shrinkRetainingCapacity(@min(escapes, t.escapes.items.len));
            t.c.holes = holes;
            t.writes = writes;
        }
        while (true) {
            const value = t.expression(node) catch |err| switch (err) {
                error.Split => {
                    // Any value of its type will do.
                    const at = t.split;
                    // The value of a block takes the type of the others.
                    const ty = at.ty orelse if (at.call) |args| args.callee.ret else try t.splitType(at.node) orelse return null;
                    try t.remember(at.node, try t.anyValue(ty, "_"), at.typed);
                    t.step.again = true;
                    continue;
                },
                else => |e| return e,
            };
            return value.ty;
        }
    }

    /// The type of the split `node`, as `prongType` gives it.
    fn splitType(t: *Translation, node: Node.Index) Error!?Type {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .@"return", .@"break", .@"continue" => return null,
            .@"try", .@"catch", .@"orelse" => |tag| {
                const operand = if (tag == .@"try") tree.nodeData(node).node else tree.nodeData(node).node_and_node[0];
                const ty = try t.prongType(operand) orelse return null;
                return switch (ty) {
                    .optional => |o| o.child.*,
                    .error_union => |e| e.payload.*,
                    else => t.unsupported(node),
                };
            },
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or, .bool_not => return .bool,
            else => return null,
        }
    }

    /// The `switch` `node`, whose prongs are statements or values as
    /// `arm_mode` says.
    fn switchNode(t: *Translation, node: Node.Index, arm_mode: ArmMode) Error!Term {
        const tree = t.source.tree;
        const full = tree.fullSwitch(node).?;
        const rest = t.step.rest;
        defer t.step.rest = rest;
        if (full.label_token) |token| {
            // `break :label v` leaves it as it leaves a labeled block.
            const label = tree.tokenSlice(token);
            if (totality.goesRound(tree, node)) switch (arm_mode) {
                .split => |y| return t.loop(node, rest, y),
                .statement => |after| return t.loop(node, after, null),
                .value => {},
            };
            switch (arm_mode) {
                .split => |y| t.step.rest = try t.framePointer(.{ .statements = &.{}, .next = rest, .then = try t.kPointer(.{ .ended = y }), .block = .{ .label = label, .yields = y } }),
                .statement => |after| {
                    const end = try t.framePointer(.{ .statements = &.{}, .next = after, .block = .{ .label = label } });
                    return t.prongsOf(node, .{ .statement = end }, null);
                },
                .value => return t.unsupportedAt(token, "labeled switch inside an expression", .{}),
            }
        }
        return t.prongsOf(node, arm_mode, null);
    }

    /// The prongs of the `switch` `node`, as `switchNode` gives them. It
    /// tests `tested` if that is given, and else its operand.
    fn prongsOf(t: *Translation, node: Node.Index, arm_mode: ArmMode, tested: ?Value) Error!Term {
        const tree = t.source.tree;
        const full = tree.fullSwitch(node).?;
        const cases = try t.c.arena.alloc(Ast.full.SwitchCase, full.ast.cases.len);
        var default: ?Ast.full.SwitchCase = null;
        for (full.ast.cases, cases) |case_node, *case| {
            case.* = tree.fullSwitchCase(case_node).?;
            if (case.ast.values.len == 0) default = case.*;
        }
        const motive = switch (arm_mode) {
            .statement, .split => t.return_motive,
            .value => |v| try t.refined(v.ty),
        };
        const mark = t.binders.items.len;
        const scrutinee = tested orelse try t.expression(full.ast.condition);
        for (cases) |case| if (case.payload_token) |token| {
            if (tree.tokenTag(token) == .asterisk) return t.unsupportedAt(token, "capture by pointer", .{});
            if (tree.tokenTag(token + 1) == .comma) return t.unsupportedAt(token + 2, "tag capture", .{});
        };
        const term = switch (scrutinee.ty) {
            .tagged_union => try t.switchUnion(full, scrutinee, if (tested == null) try t.placeOf(full.ast.condition) else null, cases, default, arm_mode, motive),
            .enumeration => term: {
                const variants = try t.membersOf(scrutinee.ty);
                const taken = try t.prongsTaken(full, scrutinee, cases, default, variants);
                const ks = try t.c.arena.alloc(*const K, taken.len);
                for (taken, ks) |p, *k| k.* = try t.shared(try t.notingProng(try t.prongNaming(p.case, scrutinee, full, arm_mode), scrutinee.operand, p, variants), p.count, motive);
                const branches = try t.c.arena.alloc(core.Branch, variants.len);
                for (variants, branches, 0..) |v, *b, i| {
                    const k = for (taken, ks) |p, k| {
                        if (p.takes(i)) break k;
                    } else {
                        b.* = .{ .name = v.name, .binder = "_", .body = try t.excludedArm(motive) };
                        continue;
                    };
                    b.* = .{ .name = v.name, .binder = "_", .body = try t.arm(k, motive) };
                }
                break :term try t.c.match(.many, try t.ref(scrutinee.operand), "_", motive, branches);
            },
            .bool => term: {
                const yes = try t.boolProng(cases, true) orelse default orelse return t.unsupported(node);
                const no = try t.boolProng(cases, false) orelse default orelse return t.unsupported(node);
                break :term try t.branchBool(scrutinee, try t.prongNaming(yes, scrutinee, full, arm_mode), try t.prongNaming(no, scrutinee, full, arm_mode), motive);
            },
            .int, .comptime_int => try t.switchInt(node, scrutinee, cases, default, arm_mode, motive),
            .unknown, .error_set => term: {
                // Any prong may be the one that runs.
                var k: ?*const K = null;
                for (cases) |case| {
                    const value = if (scrutinee.ty == .unknown and case.payload_token != null) try t.partOf(full.ast.condition, scrutinee.ty) else scrutinee;
                    const target = try t.prongNaming(case, value, full, arm_mode);
                    k = if (k) |others| try t.kPointer(.{ .cond = .{ .cond = .any_bool, .then = target, .@"else" = others } }) else target;
                }
                break :term try t.runK(k orelse return t.unsupported(node), motive);
            },
            else => return t.unsupportedAt(full.ast.switch_token, "'switch' on '{s}'", .{scrutinee.ty.name()}),
        };
        return t.close(mark, term);
    }

    /// The prongs of `full`, a `switch` on an enum or union with `variants`,
    /// and the variants each takes, but for those that `scrutinee` is known
    /// not to have.
    fn prongsTaken(t: *Translation, full: Ast.full.Switch, scrutinee: Value, cases: []const Ast.full.SwitchCase, default: ?Ast.full.SwitchCase, variants: []const Type.Member) Error![]const Prong {
        var list: std.ArrayList(Prong) = .empty;
        for (variants, 0..) |v, i| {
            const case = try t.prongFor(cases, v.name) orelse default orelse
                return t.unsupportedAt(full.ast.switch_token, "'switch' without a prong for '.{s}'", .{v.name});
            if (t.variantKnown(scrutinee.operand, variants, v.name) == false) continue;
            const p = for (list.items) |*p| {
                if (p.case.ast.target_expr == case.ast.target_expr) break p;
            } else p: {
                const taken = try t.c.arena.alloc(bool, variants.len);
                @memset(taken, false);
                try list.append(t.c.arena, .{ .case = case, .variants = taken, .count = 0 });
                break :p &list.items[list.items.len - 1];
            };
            p.variants[i] = true;
            p.count += 1;
        }
        return list.items;
    }

    /// Whether the capture of `case`, a prong of a `switch` on a union, is
    /// the active payload: a prong for named variants captures it, and so
    /// does `inline else`, but `else` captures the union itself.
    fn capturesPayload(case: Ast.full.SwitchCase) bool {
        return case.ast.values.len > 0 or case.inline_token != null;
    }

    /// A `switch` on a value of the union `u`: each variant goes on with
    /// the prong that names it, or with `else`, where the scrutinee's `place`,
    /// if it has one, is known to hold that variant, and the capture, if
    /// any, names its payload. A known variant goes on with its prong only.
    fn switchUnion(t: *Translation, full: Ast.full.Switch, scrutinee: Value, place: ?Place, cases: []const Ast.full.SwitchCase, default: ?Ast.full.SwitchCase, arm_mode: ArmMode, motive: Term) Error!Term {
        const tree = t.source.tree;
        const source = try operandText(t.file.arena, tree, full.ast.condition);
        const variants = try t.membersOf(scrutinee.ty);
        const taken = try t.prongsTaken(full, scrutinee, cases, default, variants);
        const ks = try t.c.arena.alloc(*const K, taken.len);
        for (taken, ks) |p, *k| {
            const own = p.case.payload_token != null and capturesPayload(p.case);
            k.* = if (own) try t.prongK(p.case.ast.target_expr, arm_mode) else try t.prongNaming(p.case, scrutinee, full, arm_mode);
            if (!own and scrutinee.variant == null) k.* = try t.shared(if (p.count == 1) k.* else try t.notingProng(k.*, scrutinee.operand, p, variants), p.count, motive);
        }
        const branches = try t.c.arena.alloc(core.Branch, variants.len);
        for (variants, branches, 0..) |variant, *b, i| {
            if (scrutinee.variant) |active| if (!std.mem.eql(u8, active, variant.name)) continue;
            const case, const k = for (taken, ks) |p, k| {
                if (p.takes(i)) break .{ p.case, k };
            } else {
                b.* = .{ .name = variant.name, .binder = "_", .body = try t.excludedArm(motive) };
                continue;
            };
            const capture = try t.captureOf(if (capturesPayload(case)) case.payload_token else null, full.ast.condition);
            const narrow: Narrowing = .{ .place = place, .value = scrutinee, .variant = variant.name };
            if (scrutinee.variant != null) return t.withPayload(k, motive, .{ .operand = scrutinee.payload.?, .ty = variant.ty.* }, narrow, capture);
            const name = if (capture) |c| tree.tokenSlice(c.token) else try std.fmt.allocPrint(t.file.arena, "{s}.{s}", .{ source, variant.name });
            b.* = .{ .name = variant.name, .binder = "_", .body = try t.armWith(k, motive, variant.ty.*, name, narrow, capture, null) };
        }
        return t.c.match(.many, try t.ref(scrutinee.operand), "_", motive, branches);
    }

    /// Tests the prongs of a `switch` on an integer in order. Without an
    /// `else` prong, the last prong is what is left, as Zig checks that the
    /// prongs cover every value. Zig does not check ghost code, so there
    /// the last prong is tested too, and what is left must be impossible.
    fn switchInt(t: *Translation, node: Node.Index, scrutinee: Value, cases: []const Ast.full.SwitchCase, default: ?Ast.full.SwitchCase, arm_mode: ArmMode, motive: Term) Error!Term {
        var tested: std.ArrayList(Ast.full.SwitchCase) = .empty;
        for (cases) |case| {
            if (case.ast.values.len > 0) try tested.append(t.c.arena, case);
        }
        const tree = t.source.tree;
        const full = tree.fullSwitch(node).?;
        var ranges: usize = 0;
        for (tested.items) |case| for (case.ast.values) |item| {
            if (tree.nodeTag(item) == .switch_range) ranges += 1;
        };
        const whole = ranges >= max_repeats and scrutinee.operand != .int;
        var k = if (default) |case| try t.prongNaming(case, scrutinee, full, arm_mode) else if (t.source.ghost) try t.kPointer(.{ .absurd = .{
            .token = tree.nodeMainToken(node),
            .claim = try std.fmt.allocPrint(t.file.arena, "a prong matches {s}", .{t.text(full.ast.condition)}),
            .kind = "switch",
            .assumed = false,
            .floor = t.depth(),
        } }) else try t.prongNaming(tested.pop() orelse return t.unsupported(node), scrutinee, full, arm_mode);
        var i = tested.items.len;
        while (i > 0) {
            i -= 1;
            const case = tested.items[i];
            const conds = try t.c.arena.alloc(Cond, case.ast.values.len);
            for (case.ast.values, conds) |item, *cond| cond.* = try t.itemCond(scrutinee, item, whole);
            k = try t.kPointer(.{ .cond = .{ .cond = .{ .any = conds }, .then = try t.prongNaming(case, scrutinee, full, arm_mode), .@"else" = k } });
        }
        return t.runK(k, motive);
    }

    /// Whether `scrutinee` matches the item `item` of a prong, where a range
    /// is one test if `whole`.
    fn itemCond(t: *Translation, scrutinee: Value, item: Node.Index, whole: bool) Error!Cond {
        const tree = t.source.tree;
        if (tree.nodeTag(item) == .switch_range) {
            const low, const high = tree.nodeData(item).node_and_node;
            if (whole) return .{ .within = .{ .value = scrutinee, .low = try t.literalInt(low), .high = try t.literalInt(high) } };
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

    /// The prong that names `variant` of the enum or union switched on.
    fn prongFor(t: *Translation, cases: []const Ast.full.SwitchCase, variant: []const u8) Error!?Ast.full.SwitchCase {
        const tree = t.source.tree;
        for (cases) |case| {
            for (case.ast.values) |item| {
                const name = switch (tree.nodeTag(item)) {
                    .enum_literal => tree.tokenSlice(tree.nodeMainToken(item)),
                    .field_access => name: {
                        // Zig checks that what comes before names the type.
                        break :name tree.tokenSlice(tree.nodeData(item).node_and_token[1]);
                    },
                    else => return t.unsupported(item),
                };
                if (std.mem.eql(u8, name, variant)) return case;
            }
        }
        return null;
    }

    /// The prong for `value` of a `switch` on a bool.
    fn boolProng(t: *Translation, cases: []const Ast.full.SwitchCase, value: bool) Error!?Ast.full.SwitchCase {
        const tree = t.source.tree;
        for (cases) |case| {
            for (case.ast.values) |item| {
                if (tree.nodeTag(item) != .identifier) return t.unsupported(item);
                const name = tree.tokenSlice(tree.nodeMainToken(item));
                const named = if (std.mem.eql(u8, name, "true")) true else if (std.mem.eql(u8, name, "false")) false else return t.unsupported(item);
                if (named == value) return case;
            }
        }
        return null;
    }

    /// The prong `case` of `full`, whose capture, if it has one, names
    /// `value`.
    fn prongNaming(t: *Translation, case: Ast.full.SwitchCase, value: Value, full: Ast.full.Switch, arm_mode: ArmMode) Error!*const K {
        const k = try t.prongK(case.ast.target_expr, arm_mode);
        const capture = try t.captureOf(case.payload_token, full.ast.condition) orelse return k;
        return t.kPointer(.{ .named = .{ .capture = capture, .value = value, .k = k } });
    }

    fn prongK(t: *Translation, target: Node.Index, arm_mode: ArmMode) Allocator.Error!*const K {
        return t.kPointer(switch (arm_mode) {
            .statement => |rest| .{ .frame = .{ .statements = try t.one(target), .next = rest } },
            .value => |v| .{ .value = .{ .node = target, .ty = v.ty, .mode = v.mode } },
            .split => |y| .{ .arm = .{ .node = target, .to = y } },
        });
    }

    /// The call `node` of a function of the file: a hole for each condition
    /// of the callee's precondition, with the arguments' source in place of
    /// the parameters' names, and a new value of its return type that meets
    /// its postcondition (contracts spec).
    fn callExpression(t: *Translation, node: Node.Index) Error!Value {
        if (try t.evaluated(node)) |n| return .{ .operand = .{ .int = n }, .ty = .comptime_int };
        if (t.remembered(node, false)) |value| return value;
        const args = switch (try t.callOf(node)) {
            .value => |value| return value,
            .known => |args| args,
        };
        const f = args.callee;
        try t.mayCall(node, f);
        try t.claims(node, args);
        const visits = t.visit == null and f.unstated_pre.len + f.unstated_post.len > 0;
        if (t.joining == 0 and (visits or t.unfolds(args))) {
            const call_ = try t.c.arena.create(Arguments);
            call_.* = args;
            t.split = .{ .node = node, .ty = null, .typed = false, .mode = .plain, .call = call_ };
            return error.Split;
        }
        if (t.visit == null and f.unstated_pre.len > 0) try t.unclaimed(node, f);
        const value = try t.callResult(node, args, null);
        const lent = try t.lentBy(node, args);
        if (!t.freesOwn(args)) try t.called(f.params, args.addressed);
        if (lent.len > 0) {
            try t.keepRest(args, lent);
            try t.claimLent(node, lent);
        }
        return value;
    }

    /// The value of the call `node`, of type `comptime_int`, if it calls a
    /// function of the std table that zct evaluates, as Zig does at compile
    /// time, such as `std.math.maxInt(u8)`, in code of the tree of
    /// `source`.
    fn evaluated(t: *Translation, node: Node.Index) Error!?Number {
        const tree = t.source.tree;
        var buffer: [1]Node.Index = undefined;
        const full = tree.fullCall(&buffer, node).?;
        const fn_expr = full.ast.fn_expr;
        const token = switch (tree.nodeTag(fn_expr)) {
            .identifier => tree.nodeMainToken(fn_expr),
            .field_access => tree.nodeData(fn_expr).node_and_token[1],
            else => return null,
        };
        if (tree.nodeTag(fn_expr) == .identifier and t.findFunction(tree.tokenSlice(token)) != null) return null;
        const decl = try t.file.stdFunction(t.c.arena, tree, token, t.container) orelse return null;
        if (!t.file.table.evaluated(decl)) return null;
        if (full.ast.params.len != 1) return t.unsupported(node);
        const arg = full.ast.params[0];
        const ty = try t.typeOf(arg);
        if (ty != .int) return t.unsupportedType(arg);
        return t.file.table.bound(decl, ty.int);
    }

    /// The callee of the call `node` and its evaluated arguments, or its
    /// value where zct has no contract for the callee (`uncheckedCall`).
    /// Provisional name.
    fn callOf(t: *Translation, node: Node.Index) Error!Call {
        const tree = t.source.tree;
        const expected = t.expected;
        t.expected = null;
        var buffer: [1]Node.Index = undefined;
        const full = tree.fullCall(&buffer, node).?;
        const fn_expr = full.ast.fn_expr;
        // The callee's last name: a function of another container goes by
        // its path, such as `std.mem.eql`.
        const token = switch (tree.nodeTag(fn_expr)) {
            .identifier => tree.nodeMainToken(fn_expr),
            .field_access => tree.nodeData(fn_expr).node_and_token[1],
            .enum_literal => tree.nodeMainToken(fn_expr),
            else => return t.unsupported(node),
        };
        // `.init(...)`, a function of the type the code expects.
        if (tree.nodeTag(fn_expr) == .enum_literal) {
            const c = switch (expected orelse return .{ .value = try t.uncheckedCall(node, .unread, null, null) }) {
                .structure, .enumeration, .tagged_union => |c| c,
                else => return .{ .value = try t.uncheckedCall(node, .unread, null, null) },
            };
            const named = try t.followed(try t.memberOf(c, tree.tokenSlice(token)) orelse return t.unsupported(node)) orelse return t.unsupported(node);
            if (named == .std) return .{ .value = try t.uncheckedCall(node, .std, null, null) };
            const f: Target.Function = .{ .unit = named.declared.unit, .decl = named.declared.decl, .args = named.declared.args };
            if (t.inLibrary(f)) return .{ .value = try t.libraryCall(node, f, null) };
            return .{ .known = try t.instantiate(node, full.ast.params, f, null) };
        }
        const receiver: ?Receiver = if (tree.nodeTag(fn_expr) != .field_access) null else receiver: {
            const lhs = tree.nodeData(fn_expr).node_and_token[0];
            if (t.unresolvedImportAt(tree, token) != null or try t.namedContainer(lhs) != null) break :receiver null;
            if (try t.receiverOf(fn_expr)) |r| break :receiver r;
            const value = try t.expression(lhs);
            break :receiver .{ .node = lhs, .ty = value.ty, .value = value };
        };
        switch ((try t.targetOf(fn_expr, receiver)).?) {
            .function => |f| {
                if (t.inLibrary(f)) return .{ .value = try t.libraryCall(node, f, receiver) };
                return .{ .known = try t.instantiate(node, full.ast.params, f, receiver) };
            },
            .gap => |gap| return .{ .value = try t.uncheckedCall(node, gap, receiver, null) },
        }
    }

    /// Notes what zct does not check about the call `node` with the arguments
    /// `args`, and claims that a recursive call's measure gets smaller and
    /// that the callee's precondition holds. Provisional name.
    fn claims(t: *Translation, node: Node.Index, args: Arguments) Error!void {
        const tree = t.source.tree;
        const f = args.callee;
        // The callee's own check does this for the calls it makes.
        if (t.visit != null) return;
        if (t.indexOf(f)) |index| switch (t.file.functions[index].status) {
            .unchecked, .malformed => try t.file.output.unchecked.put(t.file.arena, node, .{ .unit = t.file.index, .decl = t.file.functions[index].node }),
            .checked, .trusted => {},
        } else if (!f.held or f.status == .unchecked or f.status == .malformed) try t.file.output.unchecked.put(t.file.arena, node, .{ .unit = f.decl.unit, .decl = f.decl.decl });
        const scope = args.scope;
        const texts = args.texts;
        try t.recursionMeasure(node, f, scope, texts);
        for (f.contract.pre) |e| {
            try t.fieldFacts(e, scope, .let);
            const goal = try t.proposition(e, scope, t.depth());
            const claim = try substitute(t.file.arena, e, f.names, texts);
            const h = try t.holeAt(tree.firstToken(node), "{s}", .{claim}, preconditionKind(f));
            t.originAt(e, preconditionKind(f), f.name);
            _ = try t.bind(.let, .zero, "_", try t.c.ann(h, goal));
        }
    }

    /// What the condition of the contract of `f` that a caller proves is.
    fn preconditionKind(f: *const Callee) []const u8 {
        return if (f.kind.proof()) "hypothesis" else "precondition";
    }

    /// Points the last obligation's note at the condition `e` of the
    /// contract of the function called `name`.
    fn originAt(t: *Translation, e: Expr, kind: []const u8, name: []const u8) void {
        const o = &t.obligations.items[t.obligations.items.len - 1];
        // Each condition is the argument of `assert(`, two tokens before it.
        o.origin = e.offset(e.tree.firstToken(e.node) - 2);
        o.origin_unit = t.file.unitOf(e.unit);
        o.origin_kind = kind;
        o.callee = name;
    }

    /// The index of `f` in the functions of the file being translated, if it
    /// is one of them.
    fn indexOf(t: *Translation, f: *const Callee) ?u32 {
        return if (f.decl.unit == t.file.index) t.file.by_node.get(f.decl.decl) else null;
    }

    /// Reports the call `node` of `f` if it is in a specification, which
    /// may call only what changes nothing, ends, and has a contract that
    /// holds: its result is a value whether or not any code runs it.
    /// Provisional name.
    fn mayCall(t: *Translation, node: Node.Index, f: *const Callee) Error!void {
        if (t.visit != null and t.step.s.role == .own) return;
        if (!t.source.ghost and t.step.s.role == .own) return;
        const first = t.source.tree.firstToken(node);
        const std_ = f.decl.unit == Table.std_unit;
        if (!std_ and (!f.held or f.status == .unchecked or f.status == .malformed)) return t.failAt(first, "ghost code cannot call '{s}': zct does not check it", .{f.name});
        if (f.reads == null) return t.failAt(first, "ghost code cannot call '{s}': it may have side effects, or give two calls two results", .{f.name});
        if (!std_ and !f.ends) if (t.indexOf(f)) |index| {
            // `File.recursion` reports a recursive call with no measure.
            const g = t.file.functions[index];
            if (g.group == t.file.functions[t.index].group and g.measure == null) return error.Unsupported;
        };
        if (!std_ and !f.ends) return t.failAt(first, "ghost code cannot call '{s}': zct cannot prove that it ends", .{f.name});
        if (never(f.ret)) return t.failAt(first, "ghost code cannot call '{s}': it does not return", .{f.name});
    }

    /// Whether the call with the arguments `args` unfolds here: a law or
    /// lemma in ghost code, for its claims, and any total function in a law,
    /// a lemma or a spec function, and in a condition or ghost code anywhere
    /// (proofs spec, "Unfolding total callees in claims"). The calls in an
    /// unfolded body stay as they are, so that unfolding ends.
    fn unfolds(t: *Translation, args: Arguments) bool {
        const f = args.callee;
        const s = t.step.s;
        if (f.kind.proof()) return t.visit == null and s.source.ghost;
        if (!f.unfoldable or t.translated > max_unfolded) return false;
        // The body would write a local of the caller.
        for (args.addressed) |a| if (a) |address| if (address.local) |l| if (t.locals.items[l.index].mutable) return false;
        if (s.role != .own) return true;
        if (t.visit != null) return false;
        if (t.kind != .code) return true;
        // An impure call gives another value than the code's own.
        if (f.reads == null) return false;
        return s.source.ghost or (t.file.assertCondition(s.source.tree, s.node) catch null) != null;
    }

    /// The precondition of `f` that the call `node` cannot claim: an
    /// unchecked call, or an error in ghost code. Provisional name.
    fn unclaimed(t: *Translation, node: Node.Index, f: *const Callee) Error!void {
        for (f.unstated_pre) |e| if (t.source.ghost or (e.base != 0 and !e.guess)) {
            return t.unsupportedAt(t.source.tree.firstToken(node), "call of '{s}', whose contract zct cannot translate", .{f.name});
        };
        try t.file.output.unresolved.put(t.file.arena, node, .precondition);
    }

    /// The source of the condition `e` of a contract: its unit's, or the
    /// ghost block it is in.
    fn conditionSource(t: *Translation, e: Expr) Allocator.Error!*const Source {
        const source = try t.sourceOf(e.unit);
        if (e.tree.source.ptr == source.tree.source.ptr) return source;
        const ghost = try t.c.arena.create(Source);
        ghost.* = .{ .tree = e.tree, .base = e.base, .ghost = true, .unit = e.unit };
        return ghost;
    }

    /// The paths of the split `y` at a call, whose arguments are known:
    /// each condition of the callee's precondition that is no proposition
    /// is claimed, and the call made. Provisional name.
    fn callPaths(t: *Translation, y: *const Yield) Error!Term {
        const args = y.of.call.?.*;
        const f = args.callee;
        try t.pointAt(args);
        if (t.visit == null and f.unstated_pre.len > 0) {
            if (try t.visited(args, .{ .k = try t.kPointer(.{ .calling = y }) }, .{ .pre = y.of.node })) |term| return term;
            try t.unclaimed(y.of.node, f);
        }
        return t.callMade(y);
    }

    /// The call that the split `y` is at, whose precondition holds: its
    /// value is what the callee's body returns, if the call unfolds, or else
    /// the callee on its arguments. Provisional name.
    fn callMade(t: *Translation, y: *const Yield) Error!Term {
        const node = y.of.node;
        const args = y.of.call.?.*;
        const f = args.callee;
        const versions = try t.versionsOf(f);
        if (f.reads != null) for (t.unfoldings.items) |u| {
            if (sameCall(u.call, args, versions)) return t.yielded(u.value, y);
        };
        const whole = try t.callResult(node, args, versions);
        const call_ = try t.c.arena.create(Unfolding);
        call_.* = .{ .y = y, .args = args, .versions = versions, .whole = whole };
        if (t.unfolds(args)) {
            if (try t.visited(args, .{ .call = call_ }, .body)) |term| return term;
            if (f.kind.proof()) return t.unsupportedAt(t.source.tree.firstToken(node), "call of '{s}', whose claims zct cannot translate", .{f.name});
            f.unfoldable = false;
        }
        call_.lent = try t.lentBy(node, args);
        if (!t.freesOwn(args)) try t.called(f.params, args.addressed);
        if (call_.lent.len > 0) try t.keepRest(args, call_.lent);
        try t.pointAt(args);
        return t.resumed(call_, whole);
    }

    /// The addresses among the arguments `args` of the call `node` that the
    /// callee may change a rule's field through. zct relies on no rule from
    /// here until the caller proved theirs (`claimLent`). Unchecked and
    /// trusted code keeps the rule, but what a trusted function ensures may
    /// contradict it. Provisional name.
    fn lentBy(t: *Translation, node: Node.Index, args: Arguments) Error![]const Lent {
        if (!t.ruled or t.visit != null) return &.{};
        const stated = args.callee.status == .checked or args.callee.contract.post.len + args.callee.unstated_post.len > 0;
        if (!stated) return &.{};
        if (args.lost) |field| return t.lostField(field);
        var lent: std.ArrayList(Lent) = .empty;
        for (args.addressed, 0..) |a, i| {
            const address = a orelse continue;
            if (!address.mutable or address.child == .array) continue;
            const field = try t.ruledField(address.operand) orelse continue;
            const path = address.path orelse return t.lostField(field);
            const n = path.names.len;
            const structs = try t.c.arena.alloc(Type.Container, n);
            const olds = try t.c.arena.alloc(Value, n);
            var value = if (address.local) |l| t.locals.items[l.index].value else try t.pointee(path.root.?);
            for (path.names, structs, olds) |name, *st, *old| {
                if (value.ty != .structure) return t.lostField(field);
                st.* = value.ty.structure;
                old.* = value;
                for (t.rulesOf(value.ty)) |rule| for (rule.parts) |part| try t.readPart(value, part);
                value = try t.fieldOf(value, name, memberNamed(try t.membersOf(value.ty), name).?.ty.*);
            }
            // The callee may rely on the rule of a value that it gets too.
            for (args.callee.params, 0..) |ty, j| if (i != j) for (structs) |st| {
                if (t.rulesOf(.{ .structure = st }).len > 0 and try t.reaches(ty, .{ .structure = st }))
                    return t.unsupportedAt(t.source.tree.firstToken(node), "call that gets both a '{s}' and a pointer to '{s}', which its rule names", .{ st.name, t.text(address.operand) });
            };
            try lent.append(t.c.arena, .{ .address = address, .structs = structs, .names = path.names, .olds = olds });
        }
        if (lent.items.len > 0) t.open = &.{"(call)"};
        return lent.items;
    }

    /// Whether code given a value of type `ty` may read a value of type `of`
    /// from it, or from what it leads to.
    fn reaches(t: *Translation, ty: Type, of: Type) Allocator.Error!bool {
        if (alike(ty, of) or try t.contains(ty, of, 0)) return true;
        var seen: std.ArrayList(Type) = .empty;
        var out: std.ArrayList(Type) = .empty;
        _ = try t.readable(ty, &seen, &out);
        for (out.items) |x| if (x != .unknown and (alike(x, of) or try t.contains(x, of, 0))) return true;
        return false;
    }

    /// After the call that `lent` is about: the fields beside those that the
    /// callee got the address of are what they were, if the callee cannot
    /// write to one as another part of its arguments. Provisional name.
    fn keepRest(t: *Translation, args: Arguments, lent: []const Lent) Allocator.Error!void {
        const at = t.offset(t.source.tree.firstToken(t.step.s.node));
        for (lent) |x| {
            // What `x` points at is no part of the fields beside it.
            var seen: std.ArrayList(Type) = .empty;
            var types: std.ArrayList(Type) = .empty;
            for (args.callee.params, args.addressed) |ty, a| {
                const own = if (a) |address| address.operand == x.address.operand else false;
                try t.writable(if (own) x.address.child else ty, &seen, &types);
            }
            var value = if (x.address.local) |l| t.locals.items[l.index].value else try t.pointee(x.address.path.?.root.?);
            for (x.structs, x.names, x.olds) |st, name, old| {
                const members = try t.membersOf(.{ .structure = st });
                for (members) |m| {
                    if (std.mem.eql(u8, m.name, name)) continue;
                    const same = t.partRead(old.operand, .{ .field = m.name }) orelse continue;
                    const written_ = for (types.items) |ty| {
                        // A value of `ty` holds the field, or is part of it.
                        if (ty == .unknown or alike(ty, m.ty.*) or alike(ty, .{ .structure = st })) break true;
                        if (try t.contains(m.ty.*, ty, 0) or try t.contains(ty, .{ .structure = st }, 0)) break true;
                    } else false;
                    if (written_) continue;
                    _ = try t.notePart(value.operand, .{ .field = m.name }, same);
                    if (try t.fieldSize(value.operand, m)) |a| try t.fact(at, try t.intEq(a, (try t.fieldSize(old.operand, m)).?));
                }
                value = try t.fieldOf(value, name, memberNamed(members, name).?.ty.*);
            }
        }
    }

    /// Claims at the call `node` the rules of the structs of `lent`, the
    /// innermost first. Provisional name.
    fn claimLent(t: *Translation, node: Node.Index, lent: []const Lent) Error!void {
        const tree = t.source.tree;
        for (lent) |x| {
            const values = try t.c.arena.alloc(Value, x.names.len);
            var value = if (x.address.local) |l| t.locals.items[l.index].value else try t.pointee(x.address.path.?.root.?);
            for (values, x.structs, x.names) |*v, st, name| {
                v.* = value;
                value = try t.fieldOf(value, name, memberNamed(try t.membersOf(.{ .structure = st }), name).?.ty.*);
            }
            var inner = x.address.operand;
            var k = values.len;
            while (k > 0) {
                k -= 1;
                while (tree.nodeTag(inner) == .grouped_expression) inner = tree.nodeData(inner).node_and_token[0];
                inner = tree.nodeData(inner).node_and_token[0];
                try t.claimRules(tree.firstToken(node), values[k], t.text(inner), false);
            }
        }
        t.open = &.{};
    }

    /// Goes on after the call `call_` with its value, once what the callee
    /// ensures is known. Provisional name.
    fn handed(t: *Translation, call_: *const Unfolding, value: Value) Error!Term {
        if (call_.lent.len == 0) return t.yielded(value, call_.y);
        const mark = t.binders.items.len;
        const source = t.source;
        t.source = call_.y.step.s.source;
        const claimed_ = t.claimLent(call_.y.of.node, call_.lent);
        t.source = source;
        try claimed_;
        return t.close(mark, try t.yielded(value, call_.y));
    }

    /// The field that `node` names, if a struct on the way to it from the
    /// last pointer or element has a rule that names it. Provisional name.
    fn ruledField(t: *Translation, node: Node.Index) Error!?RuledField {
        const tree = t.source.tree;
        if (!t.ruled) return null;
        var names: std.ArrayList([]const u8) = .empty;
        var inner = node;
        while (true) switch (tree.nodeTag(inner)) {
            .grouped_expression => inner = tree.nodeData(inner).node_and_token[0],
            .field_access => {
                inner, const field = tree.nodeData(inner).node_and_token;
                try names.insert(t.c.arena, 0, tree.tokenSlice(field));
                const ty = try t.typeAt(inner) orelse return null;
                for (t.rulesOf(if (ty == .pointer) ty.pointer.child.* else ty)) |rule| {
                    if (rule.names(names.items)) return .{ .node = node, .of = rule.name };
                }
                if (ty == .pointer) return null;
            },
            else => return null,
        };
    }

    fn lostField(t: *Translation, field: RuledField) Error {
        return t.unsupportedAt(t.source.tree.firstToken(field.node), "pointer to '{s}', which the rule of '{s}' names", .{ t.text(field.node), field.of });
    }

    /// Notes what the addresses among the arguments `args` point at now: the
    /// value of the local, or of the part of it or of memory, that each is
    /// the address of. The callee's contract speaks of what its parameters
    /// point at, so this is what a claim of its precondition can use, and
    /// what its postcondition is about once the call is made. Provisional
    /// name.
    fn pointAt(t: *Translation, args: Arguments) Allocator.Error!void {
        for (args.addressed, args.scope) |a, param| {
            const address = a orelse continue;
            if (param.value.ty != .pointer) continue;
            const child = param.value.ty.pointer.child.*;
            const version = try t.versionOf(child, param.value.operand);
            const value = try t.pathValue(address) orelse unknown: {
                // Memory has a new version after a write, but a local has
                // none: what the call left there is not what was there.
                if (address.local == null) continue;
                break :unknown try t.unpack(try t.call(.load, &.{ try t.refined(child), try t.ref(param.value.operand), try t.c.int(t.newVersion()) }), child);
            };
            _ = try t.notePart(param.value.operand, .{ .load = version }, value);
        }
    }

    /// The value now of what `address` points at, if zct follows it there.
    /// Provisional name.
    fn pathValue(t: *Translation, address: Address) Allocator.Error!?Value {
        const path = address.path orelse return null;
        var value = if (address.local) |l| t.locals.items[l.index].value else try t.pointee(path.root.?);
        for (path.names) |name| {
            if (value.ty != .structure) return null;
            const m = memberNamed(try t.membersOf(value.ty), name) orelse return null;
            value = try t.fieldOf(value, name, m.ty.*);
        }
        return if (value.ty.same(address.child)) value else null;
    }

    /// The path to `operand`, an operand of `&`, from a local or from the
    /// last pointer it goes through. Provisional name.
    fn pathTo(t: *Translation, operand: Node.Index) Error!?Address.Path {
        const tree = t.source.tree;
        var names: std.ArrayList([]const u8) = .empty;
        var node = operand;
        const root: ?Node.Index = while (true) switch (tree.nodeTag(node)) {
            .identifier => break null,
            .grouped_expression => node = tree.nodeData(node).node_and_token[0],
            .deref => break tree.nodeData(node).node,
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                try names.append(t.c.arena, tree.tokenSlice(field));
                if (try t.staticType(lhs)) |ty| if (ty == .pointer) break lhs;
                node = lhs;
            },
            else => return null,
        };
        std.mem.reverse([]const u8, names.items);
        // The code read this pointer just now, on the way to `operand`.
        const pointer: ?Value = if (root) |r| if (onlyNames(tree, r)) try t.expression(r) else return null else null;
        if (pointer) |p| if (p.ty != .pointer) return null;
        return .{ .root = pointer, .names = names.items };
    }

    /// Whether the call `call_` is of the callee of `args`, on the same
    /// arguments, in the same memory.
    fn sameCall(call_: *const Unfolding, args: Arguments, versions: []const Operand) bool {
        if (call_.args.callee != args.callee) return false;
        for (call_.versions, versions) |a, b| if (!std.meta.eql(a, b)) return false;
        for (call_.args.scope, args.scope) |a, b| if (!std.meta.eql(a.value.operand, b.value.operand)) return false;
        return true;
    }

    /// Goes on with the call `call_`, whose body returned `returned`: what
    /// other calls on the same arguments give is the same value. Provisional
    /// name.
    fn unfolded(t: *Translation, call_: *const Unfolding, returned: Value) Error!Term {
        const f = call_.args.callee;
        const whole = call_.whole;
        const at = t.offset(t.source.tree.firstToken(call_.y.of.node));
        var value: Value = .{ .operand = returned.operand, .ty = f.ret, .payload = returned.payload, .variant = returned.variant, .promised = returned.promised };
        switch (f.ret) {
            .void => return t.resumed(call_, whole),
            .int => {
                try t.fact(at, try t.intEq(try t.ref(whole.operand), try t.ref(value.operand)));
                return t.resumed(call_, value);
            },
            .slice => {
                const a = (try t.length(whole)).?.operand;
                const b = (try t.length(value)).?.operand;
                try t.fact(at, try t.intEq(try t.ref(a), try t.ref(b)));
            },
            .bool, .enumeration => {
                const active: ?[]const u8 = if (value.operand == .boolean) (if (value.operand.boolean) "true" else "false") else t.activeVariant(value.operand);
                if (active) |name| {
                    const k = try t.noting(try t.kPointer(.{ .returned = .{ .call = call_, .value = value } }), whole.operand, try t.c.arena.dupe([]const u8, &.{name}), true);
                    const names: []const []const u8 = if (f.ret == .bool) &.{ "false", "true" } else names: {
                        const members = try t.membersOf(f.ret);
                        const names = try t.c.arena.alloc([]const u8, members.len);
                        for (members, names) |m, *slot| slot.* = m.name;
                        break :names names;
                    };
                    const branches = try t.c.arena.alloc(core.Branch, names.len);
                    for (names, branches) |other, *b| b.* = .{
                        .name = other,
                        .binder = "_",
                        .body = if (std.mem.eql(u8, other, name)) try t.arm(k, t.return_motive) else try t.excludedArm(t.return_motive),
                    };
                    return t.c.match(.many, try t.ref(whole.operand), "_", t.return_motive, branches);
                }
                if (f.ret == .bool) {
                    const yes = try t.kPointer(.{ .linked = .{ .call = call_, .value = .{ .operand = .{ .boolean = true }, .ty = .bool } } });
                    const no = try t.kPointer(.{ .linked = .{ .call = call_, .value = .{ .operand = .{ .boolean = false }, .ty = .bool } } });
                    return t.branchBool(value, yes, no, t.return_motive);
                }
            },
            else => {},
        }
        if (f.ret == .error_union) {
            if (f.contract.post.len > 0) {
                const promised = try t.c.arena.create(Promised);
                promised.* = .{ .post = f.contract.post, .scope = call_.args.scope, .at = at };
                value.promised = promised;
            }
        } else value = try t.assumeEnsures(f.contract.post, call_.args.scope, value, at);
        return t.resumed(call_, value);
    }

    /// Goes on with the call `call_`, whose value is `value`: the lines of
    /// the callee's postcondition that are no propositions hold of it.
    /// Provisional name.
    fn resumed(t: *Translation, call_: *const Unfolding, value: Value) Error!Term {
        const f = call_.args.callee;
        try t.unfoldings.append(t.c.arena, .{ .call = call_, .value = value, .depth = t.binders.items.len });
        if (t.visit != null or f.unstated_post.len == 0 or !f.held) return t.handed(call_, value);
        if (f.ret != .error_union) return t.ensured(call_, value, value);
        const payload_ty = f.ret.error_union.payload.*;
        if (value.variant) |variant| {
            if (std.mem.eql(u8, variant, "err")) return t.handed(call_, value);
            return t.ensured(call_, value, .{ .operand = value.payload.?, .ty = payload_ty, .promised = value.promised });
        }
        // The postcondition says nothing of an error, so the paths part here
        // rather than where the code tests the result.
        const failed = failed: {
            const locals = try t.save();
            const level = try t.bind(.branch, .many, "_", undefined);
            var err = value;
            err.variant = "err";
            err.payload = .{ .level = level };
            const body = try t.handed(call_, err);
            t.pop();
            try t.restore(locals);
            break :failed body;
        };
        const level = try t.bind(.branch, .many, "_", undefined);
        const inner = t.binders.items.len;
        var payload = try t.unpack(try t.ref(.{ .level = level }), payload_ty);
        if (value.promised) |p| payload = try t.assumeEnsures(p.post, p.scope, payload, p.at);
        var ok = value;
        ok.variant = "ok";
        ok.payload = payload.operand;
        const succeeded = try t.close(inner, try t.ensured(call_, ok, payload));
        t.pop();
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "err", .binder = "_", .body = failed },
            .{ .name = "ok", .binder = "_", .body = succeeded },
        });
        return t.c.match(.many, try t.ref(value.operand), "_", t.return_motive, branches);
    }

    /// Goes on with the call `call_`, whose value `value` is no error and
    /// holds `result`, a value of the callee's return type without its
    /// errors: the conditions of its postcondition that are no propositions
    /// hold. Those with a capture speak of what an optional holds, so where
    /// `result` is the value itself, the paths part. Provisional name.
    fn ensured(t: *Translation, call_: *const Unfolding, value: Value, result: Value) Error!Term {
        const captures = for (call_.args.callee.unstated_post) |e| {
            if (e.capture != null) break true;
        } else false;
        if (result.ty != .optional) return t.ensuredOf(call_, value, result);
        const child = result.ty.optional.child.*;
        if (result.payload) |payload| return t.ensuredOf(call_, value, .{ .operand = payload, .ty = child });
        if (!captures or result.variant != null or value.ty != .optional) return t.ensuredOf(call_, value, null);
        const none = none: {
            const locals = try t.save();
            _ = try t.bind(.branch, .many, "_", undefined);
            var empty = value;
            empty.variant = "none";
            const body = try t.ensuredOf(call_, empty, null);
            t.pop();
            try t.restore(locals);
            break :none body;
        };
        const level = try t.bind(.branch, .many, "_", undefined);
        const inner = t.binders.items.len;
        var payload = try t.unpack(try t.ref(.{ .level = level }), child);
        if (value.promised) |p| payload = try t.assumeEnsures(p.post, p.scope, payload, p.at);
        var some = value;
        some.payload = payload.operand;
        const held = try t.close(inner, try t.ensuredOf(call_, some, payload));
        t.pop();
        const branches = try t.c.arena.dupe(core.Branch, &.{
            .{ .name = "none", .binder = "_", .body = none },
            .{ .name = "some", .binder = "_", .body = held },
        });
        return t.c.match(.many, try t.ref(value.operand), "_", t.return_motive, branches);
    }

    /// `ensured`, where the captures name `named`, or those with one say
    /// nothing. Provisional name.
    fn ensuredOf(t: *Translation, call_: *const Unfolding, value: Value, named: ?Value) Error!Term {
        const k = try t.kPointer(.{ .handed = .{ .call = call_, .value = value } });
        return try t.visited(call_.args, .{ .k = k }, .{ .post = named }) orelse t.handed(call_, value);
    }

    /// The hole of the path that denies the claim `claimed_`, whose
    /// condition a callee's contract holds or the code being translated.
    fn refuted(t: *Translation, claimed_: *const Claimed, floor: u32, motive: Term) Error!Term {
        const inside = Context.of(t);
        defer inside.enter(t);
        if (t.visit) |visit| visit.from.enter(t) else t.source = t.real;
        const term = try t.absurdAt(claimed_.token, motive, claimed_.claim, claimed_.kind, false, floor);
        if (claimed_.origin) |e| t.originAt(e, claimed_.kind, claimed_.callee);
        return term;
    }

    /// Translates code of the callee of `args` as part of the caller's: its
    /// body, or the conditions of its contract that are no propositions,
    /// which the call `pre` claims or which hold of the result `post`. The
    /// caller then goes on as `to` says. Null, with nothing changed, if zct
    /// cannot translate the callee's code. Provisional name.
    fn visited(t: *Translation, args: Arguments, to: @FieldType(Visit, "to"), what: union(enum) { body, pre: Node.Index, post: ?Value }) Error!?Term {
        const f = args.callee;
        const from = try t.c.arena.create(Context);
        from.* = .of(t);
        const visit = try t.c.arena.create(Visit);
        visit.* = .{ .from = from, .depth = if (t.visit) |v| v.depth + 1 else 1, .to = to };
        const mark = t.binders.items.len;
        const locals = try t.save();
        const holes = t.obligations.items.len;
        const joining = t.joining;
        const writes = t.writes;
        const called_at = t.called_at;
        const escapes = t.escapes.items.len;
        const term = t.visiting(f, visit, args, what);
        from.enter(t);
        try t.restore(locals);
        return term catch |err| {
            if (err != error.Unsupported or t.failed < visit.depth) return err;
            t.failed = std.math.maxInt(u32);
            t.unbind(mark);
            t.obligations.shrinkRetainingCapacity(holes);
            t.c.holes = @intCast(holes);
            t.joining = joining;
            t.writes = writes;
            t.called_at = called_at;
            t.escapes.shrinkRetainingCapacity(escapes);
            t.expected = null;
            return null;
        };
    }

    /// `visited`, which puts back what this changes.
    fn visiting(t: *Translation, f: *const Callee, visit: *const Visit, args: Arguments, what: anytype) Error!Term {
        const unit_ = f.decl.unit;
        const file = try t.file.visiting(unit_);
        const source = try t.sourceOf(unit_);
        const tree = source.tree;
        const decl = f.decl.decl;
        var buffer: [1]Node.Index = undefined;
        const first = tree.firstToken(decl);
        const last = tree.lastToken(decl);
        t.file = file;
        t.kind = f.kind;
        t.index = file.by_node.get(decl) orelse 0;
        t.node = decl;
        t.container = try t.membersAround(.{ .tree = tree, .base = 0, .node = decl, .unit = unit_ });
        t.start = tree.tokenStart(first);
        t.end = tree.tokenStart(last) + tree.tokenSlice(last).len;
        t.fn_token = tree.fullFnProto(&buffer, decl).?.ast.fn_token;
        t.return_type = f.ret;
        t.contract = try file.contract(t.c.arena, decl);
        t.unstated_post = &.{};
        t.params = args.scope;
        t.measure = null;
        t.bindings = .empty;
        try t.bindings.appendSlice(t.c.arena, f.bindings);
        t.quiet = true;
        t.real = source;
        t.source = source;
        t.loops = 0;
        t.base = t.locals.items.len;
        t.visit = visit;
        t.expected = null;
        try t.locals.appendSlice(t.c.arena, args.scope);
        var code: std.ArrayList(Statement) = .empty;
        switch (what) {
            .body => {
                for (try t.statements(tree.nodeData(decl).node_and_node[1])) |s| {
                    if (!s.source.ghost and std.mem.indexOfScalar(Node.Index, t.contract.asserts, s.node) != null) continue;
                    // The proof of a law is its own.
                    if (s.source.ghost and f.kind.proof()) continue;
                    try code.append(t.c.arena, s);
                }
            },
            .pre => |node| for (f.unstated_pre) |e| {
                const claimed_ = try t.c.arena.create(Claimed);
                claimed_.* = .{
                    .token = visit.from.source.tree.firstToken(node),
                    .claim = try substitute(file.arena, e, f.names, args.texts),
                    .kind = preconditionKind(f),
                    .origin = e,
                    .callee = f.name,
                };
                try code.append(t.c.arena, .{ .node = e.node, .source = try t.conditionSource(e), .role = .{ .claims = claimed_ } });
            },
            .post => |value| for (f.unstated_post) |e| {
                if (e.capture) |capture| try t.locals.append(t.c.arena, .{ .name = capture, .value = value orelse continue, .mutable = false, .ghost = true });
                try code.append(t.c.arena, .{ .node = e.expr.node, .source = try t.conditionSource(e.expr), .role = .holds });
            },
        }
        return t.sequence(.{ .statements = code.items, .next = null, .then = if (visit.to == .k) try t.kPointer(.back) else null });
    }

    /// Goes on with the caller after a visit, whose body returned `value`:
    /// the caller sees its own locals, and the memory as the callee leaves
    /// it.
    fn handBack(t: *Translation, value: ?Value) Error!Term {
        const visit = t.visit.?;
        const inside = Context.of(t);
        const locals = try t.save();
        t.locals.shrinkRetainingCapacity(t.base);
        for (t.saved.items[locals.at..][t.base..locals.len]) |local| if (local.memory != null) try t.locals.append(t.c.arena, local);
        visit.from.enter(t);
        const mark = t.binders.items.len;
        const point = t.pointHere();
        const term = switch (visit.to) {
            .k => |k| t.guard(k),
            .call => |c| t.unfolded(c, value.?),
        } catch |e| point.end(t, e) catch |err| {
            if (err == error.Unsupported) t.failed = @min(t.failed, visit.depth - 1);
            return err;
        };
        const closed = try t.close(mark, term);
        inside.enter(t);
        try t.restore(locals);
        return closed;
    }

    /// The value of the call `node` with the arguments `args`, which meets
    /// the callee's postcondition: the callee, a variable of the core, on
    /// its arguments. `versions` are those of the memory it reads, if not
    /// the current ones. Provisional name.
    fn callResult(t: *Translation, node: Node.Index, args: Arguments, versions_: ?[]const Operand) Error!Value {
        const f = args.callee;
        const scope = args.scope;
        const level = t.functionLevel(f) catch |err| switch (err) {
            error.Split => unreachable,
            else => |e| return e,
        };
        const versions = versions_ orelse try t.versionsOf(f);
        var term = try t.ref(.{ .level = level });
        for (versions) |version| term = try t.c.app(term, try t.ref(version));
        if (f.reads == null) {
            term = try t.c.app(term, try t.c.int(t.calls));
            t.calls += 1;
        }
        for (scope) |local| term = try t.c.app(term, try t.ref(local.value.operand));
        // The postcondition of a function that returns an optional or an
        // error union holds of the payload, where the result is unwrapped.
        t.called_at = t.depth();
        if (f.ret != .optional and f.ret != .error_union) return t.unpackBy(term, f.ret, f.contract.post, scope);
        var value = try t.unpack(term, f.ret);
        const at = t.offset(t.source.tree.firstToken(node));
        if (f.ret == .optional) return t.assumeEnsures(f.contract.post, scope, value, at);
        if (f.contract.post.len > 0) {
            const promised = try t.c.arena.create(Promised);
            promised.* = .{ .post = f.contract.post, .scope = scope, .at = at };
            value.promised = promised;
        }
        return value;
    }

    /// The versions of the memory that the result of a call of `f` depends
    /// on, now. Provisional name.
    fn versionsOf(t: *Translation, f: *const Callee) Error![]const Operand {
        const reads = f.reads orelse return &.{};
        const versions = try t.c.arena.alloc(Operand, reads.len);
        for (reads, versions) |ty, *version| version.* = try t.versionOf(ty, null);
        return versions;
    }

    /// The argument `arg` of a call, for a parameter of type `ty`: `&x`
    /// for a pointer is the address of the local `x`, which `address`
    /// gets.
    fn argument(t: *Translation, arg: Node.Index, ty: Type, address: *?Address) Error!Value {
        address.* = null;
        const tree = t.source.tree;
        if (ty == .pointer and tree.nodeTag(arg) == .address_of and !dotLiteral(tree, tree.nodeData(arg).node)) return t.addressOf(tree.nodeData(arg).node, arg, ty, address);
        return t.expressionAs(arg, ty, .plain);
    }

    /// The arguments `params_` of the call `node` of `f`, in order: the types
    /// that its `comptime T: type` parameters stand for, and the values of
    /// the others, each of the type that its `anytype` argument has or that
    /// its parameter's type names in the instance. The instance is queued
    /// for checking if the callee is a checked function of the file
    /// (`File.instance`). A method's first argument is its `receiver`, and
    /// its container's type arguments bind its types.
    fn instantiate(t: *Translation, node: Node.Index, params_: []const Node.Index, f: Target.Function, receiver: ?Receiver) Error!Arguments {
        const tree = t.source.tree;
        const decl_source = try t.sourceOf(f.unit);
        const decl_tree = decl_source.tree;
        const table = f.unit == Table.std_unit;
        var buffer: [1]Node.Index = undefined;
        const proto = decl_tree.fullFnProto(&buffer, f.decl).?;
        const first = tree.firstToken(node);
        const name = if (proto.name_token) |token| decl_tree.tokenSlice(token) else "?";
        const args = if (receiver) |r| try std.mem.concat(t.c.arena, Node.Index, &.{ &.{r.node}, params_ }) else params_;
        // The callee's bindings, and those of its generic parameters.
        var own: std.ArrayList(TypeBinding) = .empty;
        try own.appendSlice(t.c.arena, f.args);
        // A method of a generic container is one of its instance's.
        var key: std.ArrayList(TypeBinding) = .empty;
        try key.appendSlice(t.c.arena, f.args);
        var names: std.ArrayList([]const u8) = .empty;
        var params: std.ArrayList(Type) = .empty;
        var scope: std.ArrayList(Local) = .empty;
        var texts: std.ArrayList([]const u8) = .empty;
        var addressed: std.ArrayList(?Address) = .empty;
        var it = proto.iterate(&decl_tree);
        var i: usize = 0;
        var lost: ?RuledField = null;
        while (it.next()) |param| : (i += 1) {
            if (i == args.len) return t.unsupported(node);
            if (param.comptime_noalias != null and !table and !typeParameter(decl_tree, param)) {
                // Such as `fn pick(comptime big: bool) if (big) u64 else u8`.
                const ret_node = proto.ast.return_type.unwrap() orelse return t.unsupported(node);
                if (comptimeType(decl_tree, ret_node)) return t.returnTypeError(first, name, decl_tree, ret_node);
            }
            const arg = args[i];
            const param_name = if (param.name_token) |token| decl_tree.tokenSlice(token) else "_";
            if (typeParameter(decl_tree, param)) {
                const ty = try t.typeOf(arg);
                const b: TypeBinding = .{ .name = param_name, .ty = ty, .kind = .type };
                try own.append(t.c.arena, b);
                try key.append(t.c.arena, b);
                continue;
            }
            var ty: Type = undefined;
            var value: Value = undefined;
            var address: ?Address = null;
            if (param.anytype_ellipsis3) |token| {
                if (decl_tree.tokenTag(token) != .keyword_anytype) return t.unsupported(node);
                value = if (receiver != null and i == 0 and receiver.?.value != null) receiver.?.value.? else try t.expression(arg);
                ty = value.ty;
                try key.append(t.c.arena, .{ .name = param_name, .ty = ty, .kind = .value });
            } else {
                if (param.comptime_noalias) |token| if (decl_tree.tokenTag(token) != .keyword_comptime) return t.unsupportedAt(first, "call of '{s}', which has a '{s}' parameter", .{ name, decl_tree.tokenSlice(token) });
                const type_expr = param.type_expr.?;
                ty = try t.declType(decl_source, &own, type_expr);
                value = if (receiver != null and i == 0) try t.receiverArgument(receiver.?, ty, &address) else try t.argument(arg, ty, &address);
            }
            try own.append(t.c.arena, .{ .name = param_name, .ty = ty, .kind = .value });
            try names.append(t.c.arena, param_name);
            try params.append(t.c.arena, ty);
            try scope.append(t.c.arena, .{ .name = param_name, .value = .{ .operand = value.operand, .ty = ty }, .mutable = false });
            try texts.append(t.c.arena, try operandText(t.file.arena, tree, arg));
            try addressed.append(t.c.arena, address);
            if (t.ruled and lost == null and address == null and ty == .pointer and ty.pointer.mutable and ty.pointer.child.* != .array) {
                if (receiver != null and i == 0) {
                    if (receiver.?.ty != .pointer) lost = try t.ruledField(arg);
                } else if (tree.nodeTag(arg) == .address_of) lost = try t.ruledField(tree.nodeData(arg).node);
            }
        }
        if (i != args.len) return t.unsupported(node);
        const result: Arguments = .{ .callee = undefined, .scope = scope.items, .texts = texts.items, .addressed = addressed.items, .lost = lost };
        for (t.callees.items) |known| {
            if (known.decl.unit != f.unit or known.decl.decl != f.decl or known.key.len != key.items.len or !sameBindings(known.key, key.items)) continue;
            var same = result;
            same.callee = known;
            try t.makesKnown(node, known, receiver);
            return same;
        }
        // The return type and the contract are the callee's.
        const ret_node = proto.ast.return_type.unwrap() orelse return t.unsupported(node);
        const ret_ty = try t.declType(decl_source, &own, ret_node);
        const saved = t.bindings;
        t.bindings = own;
        defer t.bindings = saved;
        const ret = if (table) ret_ty else try t.inferredErrors(decl_tree, ret_node, ret_ty);
        // A function of another unit has its status and contract there.
        const decl_file = if (table or f.unit == t.file.index) t.file else try t.file.visiting(f.unit);
        const index = if (f.unit == t.file.index) t.file.by_node.get(f.decl) else null;
        const status: Status = if (table) .trusted else decl_file.status(f.decl);
        // zct checks no instance of a generic function for a call in
        // another file, nor a function that another one declares in its
        // body, so their postconditions are not known to hold.
        const held = status == .trusted or index != null or (f.unit != t.file.index and key.items.len == 0 and !try t.inFunction(f));
        var contract: Contract = if (table)
            try t.file.table.contract(t.c.arena, f.decl)
        else switch (status) {
            .checked, .trusted => try (try decl_file.contract(t.c.arena, f.decl)).with(t.c.arena, own.items),
            .unchecked, .malformed => .{},
        };
        if (!held) contract.post = &.{};
        contract.pre, const unstated_pre = try t.statedPre(contract.pre, scope.items);
        contract.post, const unstated_post = try t.statedPost(contract.post, ret, scope.items);
        const known_function: ?totality.Function = if (table or t.inLibrary(f)) null else if ((try t.file.units.classify())[f.unit].by_node.get(f.decl)) |i_| (try t.file.units.classify())[f.unit].functions[i_] else null;
        // Facts print a call as the source spells it.
        const spelled = if (receiver == null)
            t.text(tree.fullCall(&buffer, node).?.ast.fn_expr)
        else
            try std.fmt.allocPrint(t.c.arena, ".{s}", .{name});
        if (status == .checked) if (index) |i_| {
            if (t.file.generic(f.decl) and !try t.file.instantiated(i_, key.items, t.offset(first))) {
                return t.unsupportedAt(first, "call of '{s}', which would make more than {d} instances of it", .{ name, max_instances });
            }
        };
        const callee_ = try t.c.arena.create(Callee);
        callee_.* = .{
            .decl = f,
            .key = key.items,
            .bindings = own.items,
            .name = name,
            .k = t.newVersion(),
            .names = names.items,
            .params = params.items,
            .ret = ret,
            .contract = contract,
            .reads = try t.readsOf(f, params.items),
            .kind = if (known_function) |k| k.kind else .code,
            .status = status,
            .held = held,
            .ends = if (known_function) |k| k.ends else false,
            .unfoldable = if (known_function) |k| status == .checked and held and k.total and !k.returns_container else false,
            .unstated_pre = unstated_pre,
            .unstated_post = unstated_post,
        };
        const quiet = t.quiet;
        t.quiet = true;
        const supported = t.calleeType(callee_);
        t.quiet = quiet;
        _ = supported catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Split => unreachable,
            error.Unsupported => return t.unsupportedAt(first, "call of '{s}', whose contract zct cannot translate", .{name}),
        };
        try t.functions.put(t.c.arena, callee_.k, .{ .name = spelled, .leading = callee_.leading(), .params = @intCast(params.items.len) });
        try t.callees.append(t.c.arena, callee_);
        if (t.file.output.found) |found| if (index) |i_| {
            try found.calls.append(t.file.arena, .{ .unit = f.unit, .function = i_ });
        } else if (known_function != null) {
            try found.calls.append(t.file.arena, .{ .unit = f.unit, .function = (try t.file.units.classify())[f.unit].by_node.get(f.decl).? });
        };
        var fresh = result;
        fresh.callee = callee_;
        try t.makesKnown(node, callee_, receiver);
        return fresh;
    }

    fn makesKnown(t: *Translation, node: Node.Index, f: *const Callee, receiver: ?Receiver) Allocator.Error!void {
        const params = try t.c.arena.alloc(?Type, f.params.len);
        for (f.params, params) |ty, *to| to.* = ty;
        // A function that another file declares generic has no flow.
        try t.makes(node, f.decl, f.status == .checked and f.held, receiver, params, f.ret);
        if (f.contract.borrows.len == 0 or !t.ours()) return;
        const tree = (try t.sourceOf(f.decl.unit)).tree;
        var buffer: [1]Node.Index = undefined;
        var it = tree.fullFnProto(&buffer, f.decl.decl).?.iterate(&tree);
        var names: std.ArrayList([]const u8) = .empty;
        while (it.next()) |param| {
            if (!typeParameter(tree, param)) try names.append(t.c.arena, if (param.name_token) |token| tree.tokenSlice(token) else "");
        }
        var out: std.ArrayList(u32) = .empty;
        for (f.contract.borrows) |line| if (borrowed(line, names.items)) |i| try out.append(t.c.arena, i);
        t.made.getPtr(node).?.borrows = out.items;
    }

    /// The conditions `pre` that are propositions on the arguments `scope`,
    /// and those that are none, which a call evaluates. Provisional name.
    fn statedPre(t: *Translation, pre: []const Expr, scope: []const Local) Allocator.Error!struct { []const Expr, []const Expr } {
        var stated: std.ArrayList(Expr) = .empty;
        var others: std.ArrayList(Expr) = .empty;
        const quiet = t.quiet;
        t.quiet = true;
        defer t.quiet = quiet;
        for (pre) |e| {
            const list = if (t.proposition(e, scope, t.depth())) |_| &stated else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Split => unreachable,
                error.Unsupported => &others,
            };
            try list.append(t.c.arena, e);
        }
        return .{ stated.items, others.items };
    }

    /// `statedPre` for the postcondition `post` of a function that returns a
    /// `ret`.
    fn statedPost(t: *Translation, post: []const Ensures, ret: Type, scope: []const Local) Allocator.Error!struct { []const Ensures, []const Ensures } {
        var stated: std.ArrayList(Ensures) = .empty;
        var others: std.ArrayList(Ensures) = .empty;
        const quiet = t.quiet;
        t.quiet = true;
        defer t.quiet = quiet;
        for (post) |e| {
            const list = if (t.resultPredicate(ensuredType(ret), &.{e}, scope, t.depth())) |_| &stated else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Split => unreachable,
                error.Unsupported => &others,
            };
            try list.append(t.c.arena, e);
        }
        return .{ stated.items, others.items };
    }

    /// The types of the memory that the result of a call of `f`, with
    /// parameters of the types `params`, depends on, if it depends on that
    /// and on the arguments only.
    fn readsOf(t: *Translation, f: Target.Function, params: []const Type) Allocator.Error!?[]const Type {
        const pure = if (f.unit == Table.std_unit)
            t.file.table.pure(f.decl)
        else pure: {
            const known = &(try t.file.units.classify())[f.unit];
            break :pure known.functions[known.by_node.get(f.decl) orelse return null].pure;
        };
        if (!pure) return null;
        var seen: std.ArrayList(Type) = .empty;
        var reads: std.ArrayList(Type) = .empty;
        for (params) |ty| {
            if (try t.mayWrite(ty) or !try t.readable(ty, &seen, &reads)) return null;
        }
        return reads.items;
    }

    /// Whether the function `f` is declared in the body of another.
    fn inFunction(t: *Translation, f: Target.Function) Allocator.Error!bool {
        const tree = (try t.sourceOf(f.unit)).tree;
        const at = tree.tokenStart(tree.firstToken(f.decl));
        for (t.file.unitAt(f.unit).containers) |container| {
            if (container.outer != null and encloses(tree, container.node, at)) return true;
        }
        return false;
    }

    /// The type that `node`, a type in the tree of `source`, names, with
    /// the bindings `own` of a callee's generic parameters, which may grow.
    fn declType(t: *Translation, source: *const Source, own: *std.ArrayList(TypeBinding), node: Node.Index) Allocator.Error!Type {
        const saved_bindings = t.bindings;
        const saved_source = t.source;
        t.bindings = own.*;
        t.source = source;
        defer {
            own.* = t.bindings;
            t.bindings = saved_bindings;
            t.source = saved_source;
        }
        return t.typeOf(node);
    }

    /// The receiver `x` of a method call `x.f(...)`, the argument for
    /// `f`'s first parameter, of type `ty`, as Zig passes it: `&x` if `f`
    /// takes a pointer and `x` is not one, and `x.*` if `x` is one and `f`
    /// takes a value.
    fn receiverArgument(t: *Translation, receiver: Receiver, ty: Type, address: *?Address) Error!Value {
        address.* = null;
        const node = receiver.node;
        const pointer = receiver.ty == .pointer;
        // A parameter whose type zct cannot read may be a pointer.
        if ((ty == .pointer or ty == .unknown) and !pointer) {
            if (receiver.value == null) return t.addressOf(node, node, ty, address);
            return t.anyValue(ty, try std.fmt.allocPrint(t.file.arena, "&{s}", .{try operandText(t.file.arena, t.source.tree, node)}));
        }
        const value = receiver.value orelse try t.expression(node);
        return t.coerced(node, if (pointer and ty != .pointer) try t.pointee(value) else value, ty, .plain);
    }

    /// The address of what `operand` names, for the expression `node`: a
    /// value of type `ty`, or of its own type if `ty` is null. The address
    /// of a local or of a part of one is `addr(T, k)` with a new number
    /// `k`, which `address` gets. Any other is one zct knows nothing about,
    /// as is what it points at.
    fn addressOf(t: *Translation, operand: Node.Index, node: Node.Index, ty: ?Type, address: *?Address) Error!Value {
        const tree = t.source.tree;
        address.* = null;
        const root = try t.localHolding(operand);
        // Its own claims, such as that an index is in bounds.
        const child = if (root != null and tree.nodeTag(operand) == .identifier) t.locals.items[root.?].value.ty else (try t.expression(operand)).ty;
        const mutable = try t.mutablePlace(operand);
        const pointer = try t.pointerTo(child, mutable);
        const source = try collapsed(t.file.arena, t.text(operand));
        const writes = if (ty) |to| to != .pointer or to.pointer.mutable else true;
        const value: Value = if (root) |index| value: {
            const whole = t.newVersion();
            try t.addresses.put(t.c.arena, whole, t.locals.items[index].name);
            const k = if (tree.nodeTag(operand) == .identifier) whole else t.newVersion();
            try t.addresses.put(t.c.arena, k, source);
            address.* = .{ .local = .{ .index = index, .k = whole }, .child = child, .mutable = writes, .path = try t.pathTo(operand), .operand = operand };
            const p = try t.call(.addr, &.{ try t.refined(child), try t.c.int(k) });
            break :value .{ .operand = .{ .level = try t.bind(.let, .many, "_", p) }, .ty = pointer };
        } else value: {
            const path = try t.pathTo(operand);
            if (path) |p| if (p.root != null) {
                address.* = .{ .local = null, .child = child, .mutable = writes, .path = path, .operand = operand };
            };
            break :value try t.anyValue(pointer, try std.fmt.allocPrint(t.file.arena, "&{s}", .{source}));
        };
        return t.coerced(node, value, ty orelse return value, .plain);
    }

    /// `&x`, the expression `node`, where it is no argument for a pointer
    /// parameter: from now on, code may write a mutable `x` through the
    /// pointer.
    fn addressValue(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        const operand = tree.nodeData(node).node;
        var address: ?Address = null;
        const value = try t.addressOf(operand, node, null, &address);
        if (address) |a| try t.escaped(a);
        // zct would not see what is written through it.
        if (value.ty != .pointer or value.ty.pointer.mutable and value.ty.pointer.child.* != .array) {
            if (try t.ruledField(operand)) |field| return t.lostField(field);
        }
        return value;
    }

    /// The local that holds what the expression `node` names, as itself or
    /// as a part of it: not behind a pointer or a slice.
    fn localHolding(t: *Translation, node: Node.Index) Allocator.Error!?usize {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .identifier => return t.localIndex(tree.tokenSlice(tree.nodeMainToken(node))),
            .grouped_expression, .unwrap_optional => return t.localHolding(tree.nodeData(node).node_and_token[0]),
            .field_access => {
                const lhs = tree.nodeData(node).node_and_token[0];
                if (try t.staticType(lhs)) |ty| if (ty == .pointer) return null;
                return t.localHolding(lhs);
            },
            .array_access => {
                const lhs = tree.nodeData(node).node_and_node[0];
                if (try t.staticType(lhs)) |ty| if (ty != .array) return null;
                return t.localHolding(lhs);
            },
            else => return null,
        }
    }

    /// Whether Zig gives `&x` the type `*T` and not `*const T`, for the
    /// expression `node`, `x`, erring towards yes.
    fn mutablePlace(t: *Translation, node: Node.Index) Allocator.Error!bool {
        const tree = t.source.tree;
        const lhs = switch (tree.nodeTag(node)) {
            .identifier => return if (t.localIndex(tree.tokenSlice(tree.nodeMainToken(node)))) |index| t.locals.items[index].mutable else true,
            .field_access, .grouped_expression, .unwrap_optional => tree.nodeData(node).node_and_token[0],
            .array_access => tree.nodeData(node).node_and_node[0],
            .deref => tree.nodeData(node).node,
            else => return false,
        };
        return switch (try t.staticType(lhs) orelse return true) {
            .pointer => |p| p.mutable,
            .slice => |s| s.mutable,
            else => t.mutablePlace(lhs),
        };
    }

    /// The type `*T`, or `*const T` unless `mutable`, for the type `child`.
    pub fn pointerTo(t: *Translation, child: Type, mutable: bool) Allocator.Error!Type {
        const name = try std.fmt.allocPrint(t.file.arena, "*{s}{s}", .{ if (mutable) "" else "const ", child.name() });
        return .{ .pointer = .{ .name = name, .child = try t.typePointer(child), .mutable = mutable } };
    }

    /// Notes that code may keep the address `a` of a local: a write to
    /// memory may now change it.
    fn escaped(t: *Translation, a: Address) Allocator.Error!void {
        const l = a.local orelse return;
        const local = &t.locals.items[l.index];
        if (!local.mutable) return;
        if (local.address == null) local.address = l.k;
        if (t.joining > 0) try t.escapes.append(t.c.arena, .{ .local = l.index, .name = local.name, .k = l.k });
    }

    /// The argument of the `@import` that zct cannot resolve, if `token`
    /// of `tree` is `f` in a call through it, as in `alias.f(` or
    /// `alias.sub.f(`.
    fn unresolvedImportAt(t: *Translation, tree: Ast, token: Ast.TokenIndex) ?[]const u8 {
        var alias = token;
        while (alias >= 2 and tree.tokenTag(alias - 1) == .period and tree.tokenTag(alias - 2) == .identifier) alias -= 2;
        // The alias starts the name: `make().alias.f(` is no call through
        // it. Every caller has a `.` before `token`, so this also rejects
        // a `token` with no name before it.
        if (alias >= 1 and tree.tokenTag(alias - 1) == .period) return null;
        const import = t.file.importOf(tree.tokenSlice(alias)) orelse return null;
        return if (import.unit == null) import.name else null;
    }

    /// Whether `f` is a function of the standard library that the std table
    /// does not have.
    fn inLibrary(t: *Translation, f: Target.Function) bool {
        return t.file.libraryFile(f.unit) != null;
    }

    /// The call `node` of `f`, a function of the standard library, whose
    /// declaration tells its types and nothing more. Provisional name.
    fn libraryCall(t: *Translation, node: Node.Index, f: Target.Function, receiver: ?Receiver) Error!Value {
        return t.uncheckedCall(node, .std, receiver, f);
    }

    /// The call `node`, with the receiver `receiver` if it has one, of a
    /// function that zct has no contract for, `f` if it has its declaration:
    /// its arguments are evaluated, it may write through any of them that
    /// its declaration does not make `const` and take the receiver's
    /// address, and its result is any value of its type, which is opaque
    /// where zct cannot tell it (zig-subset spec, "Calls to unchecked
    /// functions"). The summary counts it. Provisional name.
    fn uncheckedCall(t: *Translation, node: Node.Index, gap: Gap, receiver: ?Receiver, f: ?Target.Function) Error!Value {
        var buffer: [1]Node.Index = undefined;
        if (t.source.ghost or t.step.s.role != .own) return t.failAt(t.source.tree.firstToken(node), "ghost code cannot call '{s}': zct has no contract for it", .{t.text(t.source.tree.fullCall(&buffer, node).?.ast.fn_expr)});
        const args = t.source.tree.fullCall(&buffer, node).?.ast.params;
        const signature = if (f) |function| try t.signatureOf(function, receiver, args) else null;
        try t.makes(node, f, false, receiver, if (signature) |s| s.params else &.{}, if (signature) |s| s.ret else null);
        var params: std.ArrayList(Type) = .empty;
        var addressed: std.ArrayList(?Address) = .empty;
        if (receiver) |r| {
            var address: ?Address = null;
            if (r.ty != .pointer and r.value == null) {
                const value = try t.addressOf(r.node, r.node, null, &address);
                try params.append(t.c.arena, value.ty);
            } else try params.append(t.c.arena, r.ty);
            try addressed.append(t.c.arena, address);
        }
        if (signature) |s| if (receiver != null) constParameter(s.params[0], params.items, addressed.items);
        for (args, @intFromBool(receiver != null)..) |arg, i| {
            const first = params.items.len;
            try t.untypedArgument(arg, &params, &addressed);
            if (signature) |s| constParameter(s.params[i], params.items[first..], addressed.items[first..]);
        }
        try t.called(params.items, addressed.items);
        try t.file.output.unresolved.put(t.file.arena, node, gap);
        const source = try collapsed(t.file.arena, t.text(node));
        if (signature) |s| if (s.ret != .unknown or s.ret.unknown.node != null) return t.anyValue(s.ret, source);
        return t.anyValue(.{ .unknown = .{ .name = try std.fmt.allocPrint(t.file.arena, "@TypeOf({s})", .{source}), .unit = t.source.unit } }, source);
    }

    /// Gives the argument whose type is in `params`, and its address in
    /// `addressed`, the type `declared` of its parameter, if it is one
    /// argument and zct can read that type: Zig may have made a pointer or a
    /// slice `const` there.
    fn constParameter(declared: ?Type, params: []Type, addressed: []?Address) void {
        const ty = declared orelse return;
        if (params.len != 1 or hasUnknown(ty)) return;
        params[0] = ty;
        if (addressed[0]) |*address| address.mutable = ty != .pointer or ty.pointer.mutable;
    }

    /// Evaluates the argument `arg` of a call whose parameter's type zct
    /// does not know, and appends the types of the values in it to
    /// `params`, and the locals whose addresses they are to `addressed`.
    fn untypedArgument(t: *Translation, arg: Node.Index, params: *std.ArrayList(Type), addressed: *std.ArrayList(?Address)) Error!void {
        const tree = t.source.tree;
        var address: ?Address = null;
        const ty: Type = switch (tree.nodeTag(arg)) {
            .grouped_expression => return t.untypedArgument(tree.nodeData(arg).node_and_token[0], params, addressed),
            // Values with no type of their own, which hold no pointer that
            // code may write through, and `{}`.
            .enum_literal, .string_literal, .multiline_string_literal => return,
            .block_two => {
                if (!t.isEmptyBlock(arg)) return t.unsupported(arg);
                return;
            },
            .struct_init_dot, .struct_init_dot_comma, .struct_init_dot_two, .struct_init_dot_two_comma => {
                var buffer: [2]Node.Index = undefined;
                for (tree.fullStructInit(&buffer, arg).?.ast.fields) |field| try t.untypedArgument(field, params, addressed);
                return;
            },
            .array_init_dot, .array_init_dot_comma, .array_init_dot_two, .array_init_dot_two_comma => {
                var buffer: [2]Node.Index = undefined;
                for (tree.fullArrayInit(&buffer, arg).?.ast.elements) |element_| try t.untypedArgument(element_, params, addressed);
                return;
            },
            .address_of => ty: {
                const operand = tree.nodeData(arg).node;
                switch (tree.nodeTag(operand)) {
                    .struct_init_dot, .struct_init_dot_comma, .struct_init_dot_two, .struct_init_dot_two_comma => return t.untypedArgument(operand, params, addressed),
                    .array_init_dot, .array_init_dot_comma, .array_init_dot_two, .array_init_dot_two_comma => return t.untypedArgument(operand, params, addressed),
                    else => break :ty (try t.addressOf(operand, arg, null, &address)).ty,
                }
            },
            else => ty: {
                if (isNull(tree, arg) or try t.namesNoValue(arg)) return;
                // A cast takes its type from the parameter.
                if (tree.nodeTag(arg) == .builtin_call_two) for ([_][]const u8{ "@intCast", "@truncate" }) |builtin| {
                    if (std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(arg)), builtin)) break :ty (try t.expressionAs(arg, t.untyped(), .plain)).ty;
                };
                break :ty (try t.expression(arg)).ty;
            },
        };
        try params.append(t.c.arena, ty);
        try addressed.append(t.c.arena, address);
    }

    /// Whether `node` is `{}`, the value of type `void`.
    fn isEmptyBlock(t: *Translation, node: Node.Index) bool {
        const tree = t.source.tree;
        const lbrace = tree.nodeMainToken(node);
        return tree.tokenTag(lbrace) == .l_brace and tree.tokenTag(lbrace + 1) == .r_brace and (lbrace == 0 or tree.tokenTag(lbrace - 1) != .colon);
    }

    /// Whether the expression `node` names a type or a function rather than
    /// a value, such as `u8` or `std.mem.lessThan`.
    fn namesNoValue(t: *Translation, node: Node.Index) Allocator.Error!bool {
        const tree = t.source.tree;
        var root = node;
        while (tree.nodeTag(root) == .field_access) root = tree.nodeData(root).node_and_token[0];
        switch (tree.nodeTag(root)) {
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(root));
                if (t.localIndex(name) != null or t.findConstant(name) != null) return false;
            },
            .call_one, .call_one_comma, .call, .call_comma => return false,
            else => {},
        }
        return try t.readType(node) != null or try t.functionNamed(node) != null;
    }

    /// Some value of type `ty`, which zct knows nothing else about and the
    /// notes print as `source`: a read through a new address.
    fn anyValue(t: *Translation, ty: Type, source: []const u8) Allocator.Error!Value {
        const k = t.newVersion();
        try t.addresses.put(t.c.arena, k, source);
        const p = try t.call(.addr, &.{ try t.refined(ty), try t.c.int(k) });
        return t.unpack(try t.call(.load, &.{ try t.refined(ty), p, try t.c.int(t.newVersion()) }), ty);
    }

    /// After a call whose parameters have types `params`, and whose
    /// arguments are the addresses `addressed` of locals where given: each
    /// memory that the callee may write through its arguments takes a new
    /// version, each mutable local whose address is an argument escapes,
    /// and one whose address is an argument for a mutable pointer holds a
    /// value that is unknown but for its type.
    fn called(t: *Translation, params: []const Type, addressed: []const ?Address) Allocator.Error!void {
        var seen: std.ArrayList(Type) = .empty;
        var types: std.ArrayList(Type) = .empty;
        // What a pointer to a local points at is that local, not memory.
        for (params, addressed) |ty, a| {
            const local = if (a) |address| address.local != null else false;
            try t.writable(if (local) a.?.child else ty, &seen, &types);
        }
        for (types.items) |ty| try t.written(ty);
        for (addressed) |a| {
            const address = a orelse continue;
            const l = address.local orelse continue;
            const local = &t.locals.items[l.index];
            if (!local.mutable) continue;
            // A pointer that an earlier call kept may read what this one
            // writes.
            if (address.mutable and local.address != null) try t.localWritten(l.index);
            try t.escaped(address);
            if (!address.mutable) continue;
            try t.forget(l.index, l.k);
            if (t.joining > 0) t.writes += 1;
        }
    }

    /// Forgets what the local `index` holds but for its type: it is
    /// `load(T, addr(T, k), v)` with a new version `v`, which no fact
    /// mentions. Provisional name.
    fn forget(t: *Translation, index: usize, k: Number) Allocator.Error!void {
        const child = t.locals.items[index].value.ty;
        const p = try t.call(.addr, &.{ try t.refined(child), try t.c.int(k) });
        const v = try t.unpack(try t.call(.load, &.{ try t.refined(child), p, try t.c.int(t.newVersion()) }), child);
        const local = &t.locals.items[index];
        local.value = .{ .operand = v.operand, .ty = child };
        local.narrowed = &.{};
    }

    /// At the call `node` of `f`, a function of this one's group, on the
    /// arguments `scope`, which `texts` spell: when both have a `decreases`,
    /// the claims that this function's is at least 0 and that `f`'s, on the
    /// arguments, is less (contracts spec, "Termination measures"). The
    /// values of this function's measure are its parameters', which Zig
    /// never changes. A callee called by its name alone that has no measure
    /// is reported by `File.recursion`, and one whose measure the translation cannot state
    /// by its own check.
    fn recursionMeasure(t: *Translation, node: Node.Index, f: *const Callee, scope: []const Local, texts: []const []const u8) Error!void {
        const m = t.measure orelse return;
        const functions = t.file.functions;
        const g = functions[t.indexOf(f) orelse return];
        if (g.group != functions[t.index].group) return;
        const block = (if (g.status == .checked) g.measure else null) orelse {
            var buffer: [1]Node.Index = undefined;
            if (t.source.tree.nodeTag(t.source.tree.fullCall(&buffer, node).?.ast.fn_expr) == .identifier) return;
            return t.file.unmeasured(t.offset(t.source.tree.firstToken(node)), g);
        };
        const gm: Expr = .{ .tree = block.tree, .base = block.base, .node = block.node, .unit = t.file.index, .bindings = f.bindings };
        const quiet = t.quiet;
        t.quiet = true;
        const probe = t.atom(gm, scope, t.depth());
        t.quiet = quiet;
        const a = probe catch |err| switch (err) {
            error.Split => unreachable,
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported => return,
        };
        if (a.float != null) return;
        // Each term is built at the depth of the binder that holds it.
        const at = t.source.tree.firstToken(node);
        const nonnegative = try t.holeAt(at, "{s} >= 0", .{m.text()}, "recursion measure");
        t.measureOrigin(m, functions[t.index].name);
        const old = (try t.atom(m, t.params, t.depth())).term;
        _ = try t.bind(.let, .zero, "_", try t.c.ann(nonnegative, try t.call(.le, &.{ try t.c.int(0), old })));
        const claim = try substitute(t.file.arena, gm, f.names, texts);
        const smaller = try t.holeAt(at, "{s} < {s}", .{ claim, m.text() }, "recursion measure");
        t.measureOrigin(gm, g.name);
        const new = (try t.atom(gm, scope, t.depth())).term;
        const head = (try t.atom(m, t.params, t.depth())).term;
        _ = try t.bind(.let, .zero, "_", try t.c.ann(smaller, try t.call(.lt, &.{ new, head })));
    }

    /// Points the last obligation's note at the measure `m` of the function
    /// called `name`.
    fn measureOrigin(t: *Translation, m: Expr, name: []const u8) void {
        const o = &t.obligations.items[t.obligations.items.len - 1];
        o.origin = m.offset(m.tree.firstToken(m.node));
        o.origin_kind = "measure";
        o.callee = name;
    }

    /// The binary operation `node`, `lhs op rhs`, or the compound
    /// assignment `lhs op= rhs`, which the claim `claim` spells.
    fn operation(t: *Translation, node: Node.Index, op: Op, lhs: Node.Index, rhs: Node.Index, claim: []const u8) Error!Value {
        return t.operationOn(node, op, try t.expression(lhs), lhs, rhs, claim);
    }

    /// `operation`, given the value of `lhs`, `a`.
    fn operationOn(t: *Translation, node: Node.Index, op: Op, a: Value, lhs: Node.Index, rhs: Node.Index, claim: []const u8) Error!Value {
        const cast_ = switch (t.source.tree.nodeTag(rhs)) {
            .builtin_call_two, .builtin_call_two_comma => std.mem.eql(u8, t.source.tree.tokenSlice(t.source.tree.nodeMainToken(rhs)), "@intCast"),
            else => false,
        };
        const b = if (cast_ and op != .shl and op != .shr) try t.expressionAs(rhs, a.ty, .plain) else try t.expression(rhs);
        if (a.ty == .unknown or b.ty == .unknown) return t.unreadResult(node, if (a.ty == .unknown) a.ty else b.ty);
        if (t.isExact(op, a, b)) return t.exactly(switch (op) {
            .add => .add,
            .sub => .sub,
            .mul => .mul,
            else => unreachable,
        }, a, b);
        if (op == .shl or op == .shr) return t.shift(node, op, a, b, rhs);
        return switch (op) {
            .add, .sub, .mul, .add_wrap, .sub_wrap, .mul_wrap => t.arithmetic(node, op, a, b, claim),
            .add_sat, .sub_sat, .mul_sat, .bit_and, .bit_or, .bit_xor => t.bitwise(node, op, a, b),
            .div, .mod => t.division(node, op, lhs, rhs, a, b),
            .shl, .shr => unreachable,
        };
    }

    /// Whether `op` on `a` and `b` is arithmetic on integers in ghost code
    /// or a law, which is exact: no one runs it, or, as for a law that a test
    /// runs, a value out of its type's range panics (design D2). Provisional
    /// name.
    fn isExact(t: *Translation, op: Op, a: Value, b: Value) bool {
        if (op != .add and op != .sub and op != .mul) return false;
        if (!t.source.ghost and !t.kind.proof()) return false;
        return (a.ty == .int or a.ty == .comptime_int) and (b.ty == .int or b.ty == .comptime_int);
    }

    fn exactly(t: *Translation, op: core.Builtin, a: Value, b: Value) Allocator.Error!Value {
        const level = try t.bind(.let, .many, "_", try t.call(op, &.{ try t.ref(a.operand), try t.ref(b.operand) }));
        return .{ .operand = .{ .level = level }, .ty = .comptime_int, .exact = true };
    }

    /// The result of the operator of `node` on a value of the opaque type
    /// `ty`: any value of a type zct cannot read either.
    fn unreadResult(t: *Translation, node: Node.Index, ty: Type) Error!Value {
        try t.assumeSafe(t.source.tree.nodeMainToken(node), ty);
        const source = try collapsed(t.file.arena, t.text(node));
        return t.anyValue(.{ .unknown = .{ .name = ty.name(), .unit = t.source.unit } }, source);
    }

    /// `a op b` for a saturating or bitwise operator: any value of its
    /// type, which is exact or a bound of the type if saturating, and within
    /// the bounds that the operands of an unsigned bitwise one give.
    fn bitwise(t: *Translation, node: Node.Index, op: Op, a: Value, b: Value) Error!Value {
        const ty = try t.peer(node, a, b);
        if (ty != .int) return t.mismatch(node, a.ty, b.ty);
        const r = try t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
        const at = t.offset(t.source.tree.nodeMainToken(node));
        const saturating: ?core.Builtin = switch (op) {
            .add_sat => .add,
            .sub_sat => .sub,
            .mul_sat => .mul,
            else => null,
        };
        if (saturating) |builtin| {
            const exact = try t.bind(.let, .many, "_", try t.call(builtin, &.{ try t.ref(a.operand), try t.ref(b.operand) }));
            const e: Operand = .{ .level = exact };
            // The result is exact, or a bound of the type that it passed.
            const min: Operand = .{ .int = ty.int.min };
            const max: Operand = .{ .int = ty.int.max };
            const cases = [_]struct { []const u8, []const [2]Operand }{
                .{ "exact", &.{ .{ r.operand, e }, .{ e, r.operand } } },
                .{ "min", &.{ .{ r.operand, min }, .{ e, min } } },
                .{ "max", &.{ .{ max, r.operand }, .{ max, e } } },
            };
            const fields = try t.c.arena.alloc(core.Field, cases.len);
            for (cases, fields) |case, *field| {
                const both = try t.c.arena.alloc(core.Field, 2);
                for (case[1], both, [_][]const u8{ "left", "right" }) |sides, *side, name| side.* = .{ .name = name, .term = try t.call(.le, &.{ try t.ref(sides[0]), try t.ref(sides[1]) }) };
                field.* = .{ .name = case[0], .term = try t.c.recordType(both) };
            }
            try t.fact(at, try t.c.sumType(fields));
            return r;
        }
        if (ty.int.min < 0) return r;
        const Side = enum { a, b, sum, result };
        const facts: []const [2]Side = switch (op) {
            .bit_and => &.{ .{ .result, .a }, .{ .result, .b } },
            .bit_or => &.{ .{ .a, .result }, .{ .b, .result }, .{ .result, .sum } },
            .bit_xor => &.{.{ .result, .sum }},
            else => unreachable,
        };
        for (facts) |f| {
            var sides: [2]Term = undefined;
            for (f, &sides) |side, *term| term.* = switch (side) {
                .a => try t.ref(a.operand),
                .b => try t.ref(b.operand),
                .sum => try t.call(.add, &.{ try t.ref(a.operand), try t.ref(b.operand) }),
                .result => try t.ref(r.operand),
            };
            try t.fact(at, try t.call(.le, &sides));
        }
        return r;
    }

    /// `a op b` for `+`, `-`, `*` and their wrapping forms: the result
    /// must fit its type, a wrapping one wraps, and a float's is opaque.
    fn arithmetic(t: *Translation, node: Node.Index, op: Op, a: Value, b: Value, claim: []const u8) Error!Value {
        const ty = try t.peer(node, a, b);
        const wrapping = op == .add_wrap or op == .sub_wrap or op == .mul_wrap;
        if (wrapping and ty != .int) {
            const main = t.source.tree.nodeMainToken(node);
            return t.unsupportedAt(main, "'{s}' on '{s}'", .{ t.source.tree.tokenSlice(main), ty.name() });
        }
        if (ty == .float) return t.floatOp(switch (op) {
            .add => .fadd,
            .sub => .fsub,
            .mul => .fmul,
            else => unreachable,
        }, ty, a, b);
        const builtin: core.Builtin = switch (op) {
            .add, .add_wrap => .add,
            .sub, .sub_wrap => .sub,
            .mul, .mul_wrap => .mul,
            else => unreachable,
        };
        const r: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(builtin, &.{ try t.ref(a.operand), try t.ref(b.operand) })) };
        switch (ty) {
            .comptime_int => {},
            .bool, .float, .slice, .array, .void, .enumeration, .optional, .error_union, .error_set, .structure, .tagged_union, .pointer, .unknown => unreachable,
            .int => |int| {
                if (wrapping) return t.wrap(node, r, int);
                // An unsigned sum or product cannot go below 0, nor an
                // unsigned difference above the maximum.
                const signed = int.min < 0;
                try t.fits(node, r, int, claim, signed or op != .sub, signed or op == .sub);
            },
        }
        return .{ .operand = r, .ty = ty };
    }

    /// Obligations that `x`, which the claim `claim` spells, is at most the
    /// maximum of `int` and at least its minimum, as `max` and `min` ask.
    fn fits(t: *Translation, node: Node.Index, x: Operand, int: Int, claim: []const u8, max: bool, min: bool) Allocator.Error!void {
        const kind = try std.fmt.allocPrint(t.file.arena, "{s} overflow", .{int.name});
        if (max) try t.obligation(node, try t.call(.le, &.{ try t.ref(x), try t.c.int(int.max) }), "{s} <= {d}", .{ claim, int.max }, kind);
        if (min) try t.obligation(node, try t.call(.le, &.{ try t.c.int(int.min), try t.ref(x) }), "{s} >= {d}", .{ claim, int.min }, kind);
    }

    /// `-x` on a value that is not a literal: only a signed integer's
    /// minimum has no negation.
    fn negate(t: *Translation, node: Node.Index) Error!Value {
        const x = try t.expression(t.source.tree.nodeData(node).node);
        if (x.ty == .unknown) return t.unreadResult(node, x.ty);
        const signed = x.ty == .comptime_int or (x.ty == .int and (x.ty.int.min < 0 or t.source.ghost));
        if (!signed) return t.unsupportedAt(t.source.tree.nodeMainToken(node), "'-' on '{s}'", .{x.ty.name()});
        const zero: Value = .{ .operand = .{ .int = 0 }, .ty = .comptime_int };
        if (t.isExact(.sub, zero, x)) return t.exactly(.sub, zero, x);
        const r: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.sub, &.{ try t.c.int(0), try t.ref(x.operand) })) };
        if (x.ty == .int) try t.fits(node, r, x.ty.int, t.text(node), true, false);
        return .{ .operand = r, .ty = x.ty };
    }

    /// `x` wrapped into the range of `int`: `x - k * m`, where `m` is the
    /// number of values of `int` and `k` the floor of `(x - min) / m`.
    fn wrap(t: *Translation, node: Node.Index, x: Operand, int: Int) Allocator.Error!Value {
        const m = int.max - int.min + 1;
        const shifted: Operand = if (int.min == 0) x else .{ .level = try t.bind(.let, .many, "_", try t.call(.sub, &.{ try t.ref(x), try t.c.int(int.min) })) };
        const q = try t.hole(node, "{d} > 0", .{m}, "internal");
        const k = try t.quotient(.floorDiv, shifted, .{ .int = m }, &.{q});
        return .{ .operand = try t.remaining(x, k, .{ .int = m }), .ty = .{ .int = int } };
    }

    /// `b(x, d, proofs...)`, a `div` or `floorDiv`, unpacked into its value
    /// and the proof of its bounds.
    fn quotient(t: *Translation, b: core.Builtin, x: Operand, d: Operand, proofs: []const Term) Allocator.Error!Operand {
        var args: std.ArrayList(Term) = .empty;
        try args.appendSlice(t.c.arena, &.{ try t.ref(x), try t.ref(d) });
        try args.appendSlice(t.c.arena, proofs);
        const r: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(b, args.items)) };
        const range = b == .div;
        _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ try t.c.builtin(.Int), try t.quotientBounds(x, d, range), try t.ref(r) }));
        return .{ .level = try t.bind(.let, .many, "_", try t.call(.value, &.{ try t.c.builtin(.Int), try t.quotientBounds(x, d, range), try t.ref(r) })) };
    }

    /// The property in the type of `div(x, d, ...)`, or without `low` and
    /// `high` of `floorDiv(x, d, ...)`, at the current depth.
    fn quotientBounds(t: *Translation, x: Operand, d: Operand, range: bool) Allocator.Error!Term {
        const inner = t.depth() + 1;
        const r = try t.c.variable(0);
        const x_term = try t.refAt(x, inner);
        const d_term = try t.refAt(d, inner);
        const product = try t.call(.mul, &.{ r, d_term });
        var fields: std.ArrayList(core.Field) = .empty;
        if (range) try fields.appendSlice(t.c.arena, &.{
            .{ .name = "low", .term = try t.call(.le, &.{ try t.c.int(0), r }) },
            .{ .name = "high", .term = try t.call(.le, &.{ r, x_term }) },
        });
        try fields.appendSlice(t.c.arena, &.{
            .{ .name = "floor", .term = try t.call(.le, &.{ product, x_term }) },
            .{ .name = "ceil", .term = try t.call(.lt, &.{ x_term, try t.call(.add, &.{ product, d_term }) }) },
        });
        return t.c.lambda("r", try t.c.recordType(fields.items));
    }

    /// Some value of `int`, which no fact relates to `v` beyond its range,
    /// as `fit(min, max, v)` unpacked.
    fn fitted(t: *Translation, int: Int, v: Term) Allocator.Error!Value {
        const s: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.fit, &.{ try t.c.int(int.min), try t.c.int(int.max), v })) };
        const r = try t.c.variable(0);
        const within = try t.c.arena.dupe(core.Field, &.{
            .{ .name = "low", .term = try t.call(.le, &.{ try t.c.int(int.min), r }) },
            .{ .name = "high", .term = try t.call(.le, &.{ r, try t.c.int(int.max) }) },
        });
        const variants = try t.c.arena.dupe(core.Field, &.{
            .{ .name = "within", .term = try t.c.recordType(within) },
            .{ .name = "empty", .term = try t.call(.lt, &.{ try t.c.int(int.max), try t.c.int(int.min) }) },
        });
        const p = try t.c.lambda("r", try t.c.sumType(variants));
        _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ try t.c.builtin(.Int), p, try t.ref(s) }));
        const level = try t.bind(.let, .many, "_", try t.call(.value, &.{ try t.c.builtin(.Int), p, try t.ref(s) }));
        return .{ .operand = .{ .level = level }, .ty = .{ .int = int } };
    }

    /// `lhs / rhs` or `lhs % rhs`, whose operands are `x` and `d`: on
    /// unsigned integers, or a float's opaque `/`.
    fn division(t: *Translation, node: Node.Index, op: Op, lhs: Node.Index, rhs: Node.Index, x: Value, d: Value) Error!Value {
        const tree = t.source.tree;
        const ty = try t.peer(node, x, d);
        const main = tree.nodeMainToken(node);
        const operator = tree.tokenSlice(main);
        switch (ty) {
            // Zig's default float mode defines division by zero.
            .float => if (op == .div) return t.floatOp(.fdiv, ty, x, d) else return t.unsupportedAt(main, "'{s}' on '{s}'", .{ operator, ty.name() }),
            .int => |int| if (int.min < 0) return t.unsupportedAt(main, "'{s}' on signed integers", .{operator}),
            else => {},
        }
        return t.unsignedDivision(node, op == .mod, lhs, rhs, x, d, ty);
    }

    /// `x / d`, or its remainder if `remainder`, on values that must not be
    /// negative, as `div(x, d, p, q)`: `d` must not be 0. The quotient's
    /// bounds come from the type of `div`.
    fn unsignedDivision(t: *Translation, node: Node.Index, remainder: bool, lhs: Node.Index, rhs: Node.Index, x: Value, d: Value, ty: Type) Error!Value {
        const p = try t.hole(node, "{s} >= 0", .{t.text(lhs)}, "negative dividend");
        const q = try t.hole(node, "{s} != 0", .{t.text(rhs)}, "division by zero");
        const k = try t.quotient(.div, x.operand, d.operand, &.{ p, q });
        return .{ .operand = if (remainder) try t.remaining(x.operand, k, d.operand) else k, .ty = ty, .exact = x.exact or d.exact };
    }

    /// `x - k * d`, with the product as the type of the quotient `k` spells
    /// it, so that its bounds apply to the remainder.
    fn remaining(t: *Translation, x: Operand, k: Operand, d: Operand) Allocator.Error!Operand {
        const product = try t.call(.mul, &.{ try t.ref(k), try t.ref(d) });
        return .{ .level = try t.bind(.let, .many, "_", try t.call(.sub, &.{ try t.ref(x), product })) };
    }

    /// `@divTrunc`, `@divFloor`, `@divExact`, `@rem` or `@mod`, as `name`
    /// says, of `lhs` and `rhs`. On signed integers its result is only known
    /// to fit its type, but for `@divFloor` and `@mod` by a positive literal,
    /// which are the same `floorDiv` as `>>`.
    fn divisionBuiltin(t: *Translation, node: Node.Index, name: []const u8, lhs: Node.Index, rhs: Node.Index) Error!Value {
        const x = try t.expression(lhs);
        const d = try t.expression(rhs);
        if (x.ty == .unknown or d.ty == .unknown) return t.unreadResult(node, if (x.ty == .unknown) x.ty else d.ty);
        const value = try t.divided(node, name, lhs, rhs, x, d);
        if (std.mem.eql(u8, name, "@divExact")) {
            // Zig checks that nothing remains.
            const product = try t.call(.mul, &.{ try t.ref(value.operand), try t.ref(d.operand) });
            try t.obligation(node, try t.intEq(product, try t.ref(x.operand)), "{s} % {s} == 0", .{ t.text(lhs), t.text(rhs) }, "inexact division");
        }
        return value;
    }

    fn divided(t: *Translation, node: Node.Index, name: []const u8, lhs: Node.Index, rhs: Node.Index, x: Value, d: Value) Error!Value {
        const ty = try t.peer(node, x, d);
        const remainder = std.mem.eql(u8, name, "@rem") or std.mem.eql(u8, name, "@mod");
        const int = switch (ty) {
            .float => return t.unsupportedAt(t.source.tree.nodeMainToken(node), "'{s}' on '{s}'", .{ name, ty.name() }),
            .int => |int| int,
            else => return t.unsignedDivision(node, remainder, lhs, rhs, x, d, ty),
        };
        if (int.min >= 0) return t.unsignedDivision(node, remainder, lhs, rhs, x, d, ty);
        const empty = try t.c.sumType(&.{});
        const zero = try t.call(.Eq, &.{ try t.c.builtin(.Int), try t.ref(d.operand), try t.c.int(0) });
        try t.obligation(node, try t.c.pi(.many, "_", zero, empty), "{s} != 0", .{t.text(rhs)}, "division by zero");
        // The remainder would be 0, but x86-64 computes it with the quotient,
        // which does not fit, and a debug build stops there.
        const kind = try std.fmt.allocPrint(t.file.arena, "{s} overflow", .{int.name});
        const both = try t.c.arena.dupe(core.Field, &.{
            .{ .name = "x", .term = try t.call(.Eq, &.{ try t.c.builtin(.Int), try t.ref(x.operand), try t.c.int(int.min) }) },
            .{ .name = "d", .term = try t.call(.Eq, &.{ try t.c.builtin(.Int), try t.ref(d.operand), try t.c.int(-1) }) },
        });
        try t.obligation(node, try t.c.pi(.many, "_", try t.c.recordType(both), empty), "{s} != {d} or {s} != -1", .{ t.text(lhs), int.min, t.text(rhs) }, kind);
        const floor = std.mem.eql(u8, name, "@divFloor") or std.mem.eql(u8, name, "@mod");
        if (floor and d.operand == .int and d.operand.int > 0) {
            const k = try t.quotient(.floorDiv, x.operand, d.operand, &.{try t.hole(node, "{s} > 0", .{t.text(rhs)}, "internal")});
            return .{ .operand = if (remainder) try t.remaining(x.operand, k, d.operand) else k, .ty = ty, .exact = x.exact or d.exact };
        }
        const a = try t.ref(x.operand);
        const b = try t.ref(d.operand);
        const q = try t.call(if (floor) .divFloor else .divTrunc, &.{ a, b });
        // The remainder as a term of its own, so that it is not equal to the
        // quotient.
        return t.fitted(int, if (remainder) try t.call(.sub, &.{ a, try t.call(.mul, &.{ b, q }) }) else q);
    }

    /// `@min` or `@max` of `params`, the builtin call `node`. Zig types the
    /// result by the operands' ranges: an operand it knows at compile time
    /// counts as its value alone, and any other as its type's range. The
    /// result's type is the smallest that holds the least, or greatest, of
    /// the lower bounds up to that of the upper bounds, or `comptime_int`
    /// if every operand is one (design D5).
    fn extremum(t: *Translation, node: Node.Index, params: []const Node.Index) Error!Value {
        const tree = t.source.tree;
        const main = tree.nodeMainToken(node);
        const name = tree.tokenSlice(main);
        const max = std.mem.eql(u8, name, "@max");
        var low: Number = 0;
        var high: Number = 0;
        var all_comptime = true;
        var result: Operand = undefined;
        for (params, 0..) |param, i| {
            const v = try t.expression(param);
            if (v.ty == .unknown) {
                for (params[i + 1 ..]) |later| _ = try t.expression(later);
                return t.anyValue(v.ty, try collapsed(t.file.arena, t.text(node)));
            }
            const range: [2]Number = switch (v.ty) {
                .comptime_int => if (v.operand == .int) .{ v.operand.int, v.operand.int } else return t.unsupported(param),
                .int => |int| range: {
                    const known = try t.comptimeKnown(param) orelse
                        return t.unsupportedAt(tree.firstToken(param), "operand of '{s}' that zct cannot tell is known at compile time or not", .{name});
                    if (!known) break :range .{ int.min, int.max };
                    if (v.operand != .int) return t.unsupportedAt(tree.firstToken(param), "operand of '{s}' that zct cannot tell is known at compile time or not", .{name});
                    break :range .{ v.operand.int, v.operand.int };
                },
                else => return t.unsupportedAt(main, "'{s}' on '{s}'", .{ name, v.ty.name() }),
            };
            if (v.ty != .comptime_int) all_comptime = false;
            if (i == 0) {
                low, high = range;
                result = v.operand;
                continue;
            }
            low = if (max) @max(low, range[0]) else @min(low, range[0]);
            high = if (max) @max(high, range[1]) else @min(high, range[1]);
            result = if (result == .int and v.operand == .int)
                .{ .int = if (max) @max(result.int, v.operand.int) else @min(result.int, v.operand.int) }
            else
                try t.extremumOf(result, v.operand, max);
        }
        if (all_comptime) return .{ .operand = result, .ty = .comptime_int };
        const int = try fittingRange(t.file.arena, low, high) orelse
            return t.unsupportedAt(main, "'{s}' whose result type is wider than 64 bits or 'u0'", .{name});
        return .{ .operand = result, .ty = .{ .int = int } };
    }

    /// `min(a, b)` or `max(a, b)`, as `max` says, unpacked into its value
    /// and the proof of its bounds.
    fn extremumOf(t: *Translation, a: Operand, b: Operand, max: bool) Allocator.Error!Operand {
        const int = try t.c.builtin(.Int);
        const s: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(if (max) .max else .min, &.{ try t.ref(a), try t.ref(b) })) };
        _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ int, try t.extremumBounds(a, b, max), try t.ref(s) }));
        return .{ .level = try t.bind(.let, .many, "_", try t.call(.value, &.{ int, try t.extremumBounds(a, b, max), try t.ref(s) })) };
    }

    /// The property in the type of `min(a, b)`, or of `max(a, b)` if
    /// `max`, at the current depth.
    fn extremumBounds(t: *Translation, a: Operand, b: Operand, max: bool) Allocator.Error!Term {
        const inner = t.depth() + 1;
        const r = try t.c.variable(0);
        const x = try t.refAt(a, inner);
        const y = try t.refAt(b, inner);
        const int = try t.c.builtin(.Int);
        const left: [2]Term = if (max) .{ x, r } else .{ r, x };
        const right: [2]Term = if (max) .{ y, r } else .{ r, y };
        const either = try t.c.arena.dupe(core.Field, &.{
            .{ .name = "left", .term = try t.call(.Eq, &.{ int, r, x }) },
            .{ .name = "right", .term = try t.call(.Eq, &.{ int, r, y }) },
        });
        const fields = try t.c.arena.dupe(core.Field, &.{
            .{ .name = "left", .term = try t.call(.le, &left) },
            .{ .name = "right", .term = try t.call(.le, &right) },
            .{ .name = "either", .term = try t.c.sumType(either) },
        });
        return t.c.lambda("r", try t.c.recordType(fields));
    }

    /// Whether Zig knows the value of the integer expression `node` at
    /// compile time: a literal, a `const` whose value it knows, a file
    /// constant, an array's length, and arithmetic on such values are known;
    /// a parameter, a `var`, a loop's capture and a call to a function that
    /// is not `inline` are not, and nor is arithmetic on them. Null when
    /// zct cannot tell, such as for a field or a payload's capture.
    fn comptimeKnown(t: *Translation, node: Node.Index) Error!?bool {
        const tree = t.source.tree;
        switch (tree.nodeTag(node)) {
            .number_literal, .char_literal => return true,
            .identifier => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                if (t.localIndex(name)) |index| return t.locals.items[index].known;
                if (t.findConstant(name) != null) return true;
                return null;
            },
            .grouped_expression => return t.comptimeKnown(tree.nodeData(node).node_and_token[0]),
            // An item found at run time is known only then.
            .array_access => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                return if (try t.comptimeKnown(lhs) == false or try t.comptimeKnown(rhs) == false) false else null;
            },
            .deref => return if (try t.comptimeKnown(tree.nodeData(node).node) == false) false else null,
            .negation, .negation_wrap, .@"try" => return t.comptimeKnown(tree.nodeData(node).node),
            .unwrap_optional => return t.comptimeKnown(tree.nodeData(node).node_and_token[0]),
            .@"catch", .@"orelse" => return t.comptimeKnown(tree.nodeData(node).node_and_node[0]),
            .add, .sub, .mul, .add_wrap, .sub_wrap, .mul_wrap, .div, .mod, .shl, .shr => {
                const lhs, const rhs = tree.nodeData(node).node_and_node;
                return knownBoth(try t.comptimeKnown(lhs), try t.comptimeKnown(rhs));
            },
            .field_access => {
                const lhs, const field = tree.nodeData(node).node_and_token;
                // A field of a value known only at run time is too, unless
                // it is `comptime`.
                const owner = try t.staticType(lhs) orelse return null;
                const st = if (owner == .pointer) owner.pointer.child.* else owner;
                if (st == .structure) {
                    const m = memberNamed(try t.membersOf(st), tree.tokenSlice(field)) orelse return null;
                    return if (!m.fixed and try t.comptimeKnown(lhs) == false) false else null;
                }
                if (st == .array) return true;
                if (st == .slice) return if (try t.comptimeKnown(lhs) == false) false else null;
                if (tree.nodeTag(lhs) != .identifier) return null;
                const index = t.localIndex(tree.tokenSlice(tree.nodeMainToken(lhs))) orelse return null;
                const local = t.locals.items[index];
                return switch (local.value.ty) {
                    .array => true,
                    .slice => if (local.known == false) false else null,
                    else => null,
                };
            },
            .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => {
                const name = tree.tokenSlice(tree.nodeMainToken(node));
                var buffer: [2]Node.Index = undefined;
                const params = tree.builtinCallParams(&buffer, node).?;
                if (params.len == 0) return null;
                for ([_][]const u8{ "@intCast", "@truncate", "@as" }) |builtin| {
                    if (std.mem.eql(u8, name, builtin)) return t.comptimeKnown(params[params.len - 1]);
                }
                for ([_][]const u8{ "@min", "@max", "@divTrunc", "@divFloor", "@divExact", "@rem", "@mod" }) |builtin| {
                    if (!std.mem.eql(u8, name, builtin)) continue;
                    var known: ?bool = true;
                    for (params) |param| known = knownBoth(known, try t.comptimeKnown(param));
                    return known;
                }
                return null;
            },
            .call_one, .call_one_comma, .call, .call_comma => {
                if (try t.evaluated(node) != null) return true;
                var buffer: [1]Node.Index = undefined;
                const fn_expr = tree.fullCall(&buffer, node).?.ast.fn_expr;
                const target = try t.targetOf(fn_expr, try t.receiverOf(fn_expr)) orelse return null;
                if (target == .gap) return null;
                // No function of the std table is `inline`.
                if (target.function.unit == Table.std_unit) return false;
                const source = try t.sourceOf(target.function.unit);
                const decl = target.function.decl;
                var proto_buffer: [1]Node.Index = undefined;
                const proto = source.tree.fullFnProto(&proto_buffer, decl).?;
                return if (proto.extern_export_inline_token == null and proto.ast.callconv_expr == .none) false else null;
            },
            else => return null,
        }
    }

    /// `a << rhs` or `a >> rhs`: the amount must be less than the bit width
    /// of `a`'s type. By a literal amount, `<<` wraps `a * 2^n` and `>>` is
    /// the floor of `a / 2^n`; by any other, the result is only known to fit
    /// its type.
    fn shift(t: *Translation, node: Node.Index, op: Op, a: Value, b: Value, rhs: Node.Index) Error!Value {
        const tree = t.source.tree;
        const main = tree.nodeMainToken(node);
        if ((a.ty != .int and a.ty != .comptime_int) or (b.ty != .int and b.ty != .comptime_int)) return t.mismatch(node, a.ty, b.ty);
        const amount: ?u8 = if (b.operand == .int and b.operand.int >= 0 and b.operand.int <= max_bits) @intCast(b.operand.int) else null;
        const int = switch (a.ty) {
            .int => |int| int,
            else => {
                const n = amount orelse return t.unsupportedAt(main, "'{s}' of 'comptime_int' by '{s}'", .{ tree.tokenSlice(main), t.text(rhs) });
                return t.shiftBy(node, op, a, n, .comptime_int);
            },
        };
        const bits = int.width();
        try t.obligation(node, try t.call(.lt, &.{ try t.ref(b.operand), try t.c.int(bits) }), "{s} < {d}", .{ t.text(rhs), bits }, "shift amount");
        if (amount) |n| if (n < bits) return t.shiftBy(node, op, a, n, a.ty);
        return t.fitted(int, try t.call(if (op == .shl) .shl else .shr, &.{ try t.ref(a.operand), try t.ref(b.operand) }));
    }

    /// `a` shifted by the literal `n`, as a value of `ty`.
    fn shiftBy(t: *Translation, node: Node.Index, op: Op, a: Value, n: u8, ty: Type) Allocator.Error!Value {
        const power = @as(Number, 1) << n;
        if (op == .shr) {
            const q = try t.hole(node, "{d} > 0", .{power}, "internal");
            return .{ .operand = try t.quotient(.floorDiv, a.operand, .{ .int = power }, &.{q}), .ty = ty };
        }
        const r: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.mul, &.{ try t.ref(a.operand), try t.c.int(power) })) };
        return switch (ty) {
            .int => |int| t.wrap(node, r, int),
            else => .{ .operand = r, .ty = ty },
        };
    }

    /// `@intCast(x)` or `@truncate(x)`, as `truncate` says, to `ty`: a cast
    /// must fit, and a truncation wraps.
    fn cast(t: *Translation, node: Node.Index, truncate: bool, operand: Node.Index, ty: Type) Error!Value {
        const tree = t.source.tree;
        const main = tree.nodeMainToken(node);
        const target = switch (ty) {
            .int => |int| int,
            .unknown => {
                _ = try t.expression(operand);
                if (!truncate) try t.assumeSafe(main, ty);
                return t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
            },
            else => return t.unsupportedAt(main, "'{s}' to '{s}'", .{ tree.tokenSlice(main), ty.name() }),
        };
        const x = try t.expression(operand);
        if (x.ty == .unknown) {
            if (!truncate) try t.assumeSafe(main, x.ty);
            return t.anyValue(ty, try collapsed(t.file.arena, t.text(node)));
        }
        const source: ?Int = switch (x.ty) {
            .int => |int| int,
            .comptime_int => null,
            else => return t.unsupportedAt(main, "'{s}' of '{s}'", .{ tree.tokenSlice(main), x.ty.name() }),
        };
        if (truncate) return t.wrap(node, x.operand, target);
        const kind = try std.fmt.allocPrint(t.file.arena, "{s} cast", .{target.name});
        if (source == null or source.?.max > target.max)
            try t.obligation(node, try t.call(.le, &.{ try t.ref(x.operand), try t.c.int(target.max) }), "{s} <= {d}", .{ try t.looseText(operand), target.max }, kind);
        if (source == null or source.?.min < target.min)
            try t.obligation(node, try t.call(.le, &.{ try t.c.int(target.min), try t.ref(x.operand) }), "{s} >= {d}", .{ t.text(operand), target.min }, kind);
        return .{ .operand = x.operand, .ty = ty };
    }

    /// The length of the slice or array `v`, if it is one.
    fn length(t: *Translation, v: Value) Allocator.Error!?Value {
        switch (v.ty) {
            .slice => |slice| {
                const len = try t.bind(.let, .many, "_", try t.call(.len, &.{ try t.refined(slice.elem.*), try t.ref(v.operand) }));
                return .{ .operand = .{ .level = len }, .ty = .{ .int = usize_type } };
            },
            // Zig knows an array's length at compile time.
            .array => |array| return try t.arrayLengthValue(array),
            .pointer => |p| return if (p.child.* == .array) try t.arrayLengthValue(p.child.array) else null,
            else => return null,
        }
    }

    /// The read of the element that the `array_access` `node` names, given
    /// the proofs that its index is in bounds, with the slice or array,
    /// whose value is `from`, and the index.
    fn readFrom(t: *Translation, node: Node.Index, from: Value) Error!Read {
        const tree = t.source.tree;
        const base = if (from.ty == .pointer and from.ty.pointer.child.* == .array) try t.pointee(from) else from;
        const lhs, const rhs = tree.nodeData(node).node_and_node;
        switch (base.ty) {
            .slice, .array => {},
            else => return t.unsupported(node),
        }
        const i = try t.expressionAs(rhs, .{ .int = usize_type }, .plain);
        const kind = "index out of bounds";
        const index = try t.looseText(rhs);
        const l = try t.hole(node, "{s} >= 0", .{index}, kind);
        switch (base.ty) {
            .slice => |slice| {
                const len = try t.call(.len, &.{ try t.refined(slice.elem.*), try t.ref(base.operand) });
                const u = try t.claimed(node, try t.call(.lt, &.{ try t.ref(i.operand), len }), "{s} < {s}.len", .{ index, t.text(lhs) }, kind);
                const term = try t.call(.at, &.{ try t.refined(slice.elem.*), try t.ref(base.operand), try t.memoryOf(slice.elem.*, base.operand), try t.ref(i.operand), l, try t.ref(u) });
                return .{ .term = term, .elem = slice.elem.*, .base = base, .index = i };
            },
            .array => |array| {
                const len = try t.arrayLengthValue(array);
                const goal = try t.call(.lt, &.{ try t.ref(i.operand), try t.ref(len.operand) });
                const u = if (array.named != null)
                    try t.claimed(node, goal, "{s} < {s}.len", .{ index, t.text(lhs) }, kind)
                else
                    try t.claimed(node, goal, "{s} < {d}", .{ index, array.len }, kind);
                const term = try t.call(.atArray, &.{ try t.arrayLength(array), try t.refined(array.elem.*), try t.ref(base.operand), try t.ref(i.operand), l, try t.ref(u) });
                return .{ .term = term, .elem = array.elem.*, .base = base, .index = i };
            },
            else => unreachable,
        }
    }

    /// The element that the `array_access` `node` names: its index must be
    /// in bounds. Two reads of the same element in the same version of
    /// memory are equal.
    fn element(t: *Translation, node: Node.Index) Error!Value {
        const lhs, const rhs = t.source.tree.nodeData(node).node_and_node;
        const base = try t.expression(lhs);
        if (manyItems(base.ty)) return t.unsupported(node);
        if (base.ty == .unknown or (base.ty == .pointer and base.ty.pointer.child.* == .unknown)) {
            _ = try t.expression(rhs);
            try t.assumeSafe(t.source.tree.nodeMainToken(node), base.ty);
            return t.partOf(lhs, base.ty);
        }
        const r = try t.readFrom(node, base);
        const how: Part.How = .{ .element = .{ .version = if (r.base.ty == .slice) try t.versionOf(r.elem, r.base.operand) else null, .index = r.index.operand } };
        return t.partRead(r.base.operand, how) orelse t.notePart(r.base.operand, how, try t.unpack(r.term, r.elem));
    }

    /// The version of the memory of the values of type `ty`, which holds
    /// what slices and pointers to them point at, as a term, for a read
    /// through `of`. The memory's local is made on first use, with a version
    /// that no fact mentions.
    fn memoryOf(t: *Translation, ty: Type, of: Operand) Allocator.Error!Term {
        return t.ref(try t.versionOf(ty, of));
    }

    /// The version of the memory of `ty` now that `of` leads to.
    fn versionOf(t: *Translation, ty: Type, of: ?Operand) Allocator.Error!Operand {
        if (t.memoryAt(ty, of)) |i| return t.locals.items[i].value.operand;
        if (t.memoryAt(ty, null)) |i| return t.locals.items[i].value.operand;
        const version = t.newVersion();
        try t.locals.append(t.c.arena, .{ .name = "(memory)", .value = .{ .operand = .{ .int = version }, .ty = .comptime_int }, .mutable = true, .memory = ty });
        return .{ .int = version };
    }

    /// The local for the memory of `ty` that only `of` points at, or for the
    /// rest of the memory of `ty` if `of` is null.
    fn memoryAt(t: *Translation, ty: Type, of: ?Operand) ?usize {
        var i = t.locals.items.len;
        while (i > 0) {
            i -= 1;
            const m = t.locals.items[i].memory orelse continue;
            const owner = if (t.locals.items[i].owner) |o| o.operand else null;
            if (std.meta.eql(owner, of) and alike(m, ty)) return i;
        }
        return null;
    }

    /// Gives the allocation that `init` makes, the value of the new `const`
    /// local `name`, a memory of its own: nothing else points at it, so a
    /// write through one says nothing about the other. It starts with the
    /// version of the rest, which no fact mentions for this allocation.
    fn ownMemory(t: *Translation, name: []const u8, value: Value, init: Node.Index) Allocator.Error!void {
        const tree = t.source.tree;
        const ty = switch (value.ty) {
            .slice => |s| s.elem.*,
            .pointer => |p| p.child.*,
            else => return,
        };
        if (tree.nodeTag(init) != .@"try") return;
        const node = tree.nodeData(init).node;
        const made = t.made.get(node) orelse return;
        if (!isAllocator(made.receiver orelse return)) return;
        var buffer: [1]Node.Index = undefined;
        const callee = tree.fullCall(&buffer, node).?.ast.fn_expr;
        if (tree.nodeTag(callee) != .field_access) return;
        const allocator, const method = tree.nodeData(callee).node_and_token;
        for ([_][]const u8{ "alloc", "create", "dupe" }) |known| {
            if (std.mem.eql(u8, tree.tokenSlice(method), known)) break;
        } else return;
        // What it gives is a part of a buffer that code may name.
        if (std.mem.indexOf(u8, tree.source, "FixedBufferAllocator") != null) return;
        try t.locals.append(t.c.arena, .{
            .name = "(memory)",
            .value = .{ .operand = try t.versionOf(ty, null), .ty = .comptime_int },
            .mutable = true,
            .memory = ty,
            .owner = .{ .name = name, .operand = value.operand, .allocator = t.text(allocator) },
        });
    }

    /// Before the statement `node`: an allocation that it may make another
    /// pointer to shares its memory from now on. The newer version stands
    /// for both, so facts from before the other's last write are lost, as
    /// if they had shared it all along. A `defer` counts where it is, and a
    /// loop as a whole.
    fn shareMemory(t: *Translation, node: Node.Index) Allocator.Error!void {
        const tree = t.source.tree;
        for (0..t.locals.items.len) |i| {
            const owner = t.locals.items[i].owner orelse continue;
            if (onlyRead(tree, tree.firstToken(node), tree.lastToken(node), owner)) continue;
            const ty = t.locals.items[i].memory.?;
            const mine = t.locals.items[i].value.operand;
            t.locals.items[i].memory = null;
            t.locals.items[i].owner = null;
            const others = try t.versionOf(ty, null);
            if (std.meta.eql(mine, others)) continue;
            const x = t.stampOf(mine);
            const y = t.stampOf(others);
            if (x != null and y != null and y.? > x.?) continue;
            t.locals.items[t.memoryAt(ty, null).?].value.operand = if (x != null and y != null) mine else .{ .int = t.newVersion() };
        }
    }

    /// A number that grows with each version of memory.
    fn stampOf(t: *Translation, version: Operand) ?Number {
        return switch (version) {
            .int => |n| n,
            .level => |l| t.binders.items[l].stamp,
            .boolean => null,
        };
    }

    /// Whether the call with the arguments `args` frees an allocation that
    /// has a memory of its own, which then changes no other.
    fn freesOwn(t: *Translation, args: Arguments) bool {
        if (args.callee.decl.unit != Table.std_unit) return false;
        for (args.scope) |x| for (t.locals.items) |*local| {
            const owner = local.owner orelse continue;
            if (!std.meta.eql(owner.operand, x.value.operand)) continue;
            local.value.operand = .{ .int = t.newVersion() };
            t.writes += 1;
            return true;
        };
        return false;
    }

    /// A number that is used once, as a memory version or an address.
    fn newVersion(t: *Translation) Number {
        defer t.fresh += 1;
        return t.fresh;
    }

    /// Notes a write that may reach values of type `ty`: each memory that
    /// may hold one, as itself or as part of a bigger value, takes a new
    /// version, so that no fact about what it held before applies, and each
    /// escaped local that may hold one is forgotten.
    fn written(t: *Translation, ty: Type) Allocator.Error!void {
        return t.writtenAt(ty, null);
    }

    /// `written`, through `of`: if nothing else points there, only its own
    /// memory changes.
    fn writtenAt(t: *Translation, ty: Type, of: ?Operand) Allocator.Error!void {
        t.writes += 1;
        if (of != null) for (t.locals.items) |*local| {
            const owner = local.owner orelse continue;
            if (!std.meta.eql(owner.operand, of.?)) continue;
            local.value.operand = .{ .int = t.newVersion() };
            return;
        };
        for (t.locals.items, 0..) |*local, index| {
            if (local.owner != null) continue;
            if (local.memory) |m| {
                if (try t.overlaps(m, ty)) local.value.operand = .{ .int = t.newVersion() };
            } else if (local.address) |k| {
                if (try t.overlaps(local.value.ty, ty)) try t.forget(index, k);
            }
        }
    }

    /// Notes an assignment to the local `index`: if it escaped, each memory
    /// that may hold it, or a part of it, takes a new version, since a
    /// pointer that a callee kept may read it. Other locals never alias it.
    /// No arm of a join assigns a local, so `writes` stays. Provisional
    /// name.
    fn localWritten(t: *Translation, index: usize) Allocator.Error!void {
        if (t.locals.items[index].address == null) return;
        const ty = t.locals.items[index].value.ty;
        for (t.locals.items) |*local| {
            const m = local.memory orelse continue;
            if (local.owner != null) continue;
            if (try t.overlaps(m, ty)) local.value.operand = .{ .int = t.newVersion() };
        }
    }

    /// After the value of a join that began when `writes` was `before` is
    /// bound: if an arm wrote, each escaped local is forgotten, since the
    /// arm's changes to locals are lost. Provisional name.
    fn afterJoin(t: *Translation, before: u32) Allocator.Error!void {
        // An arm may have taken the address of a local first.
        for (t.escapes.items) |e| {
            if (e.local >= t.locals.items.len) continue;
            const local = &t.locals.items[e.local];
            if (std.mem.eql(u8, local.name, e.name) and local.address == null) local.address = e.k;
        }
        if (t.joining == 0) t.escapes.clearRetainingCapacity();
        if (t.writes == before) return;
        for (t.locals.items, 0..) |local, index| {
            const k = local.address orelse continue;
            try t.forget(index, k);
        }
    }

    /// Leaves the arms of a join, which began when `writes` was `before`:
    /// if an arm wrote to memory, each memory takes a new version, since
    /// the arm's changes to locals are lost.
    fn leaveJoin(t: *Translation, before: u32) void {
        t.joining -= 1;
        if (t.writes == before) return;
        for (t.locals.items) |*local| {
            if (local.memory != null) local.value.operand = .{ .int = t.newVersion() };
        }
    }

    /// The value that the pointer `p` points at, in memory now.
    fn pointee(t: *Translation, p: Value) Allocator.Error!Value {
        const child = p.ty.pointer.child.*;
        const version = try t.versionOf(child, p.operand);
        if (t.partRead(p.operand, .{ .load = version })) |v| return v;
        return t.notePart(p.operand, .{ .load = version }, try t.unpack(try t.call(.load, &.{ try t.refined(child), try t.ref(p.operand), try t.ref(version) }), child));
    }

    /// Whether the assignment to `lhs` writes to memory rather than to a
    /// local: `lhs` is an element of a slice, `p.*`, or a field of one of
    /// them or of what the pointer `p` points at, as `p.a` is.
    fn writesMemory(t: *Translation, lhs: Node.Index) Allocator.Error!bool {
        const tree = t.source.tree;
        const array = try t.arrayAssigned(lhs);
        if (array) |a| if ((try t.staticType(a)).? == .pointer) return true;
        var root = array orelse lhs;
        while (tree.nodeTag(root) == .field_access) {
            root = tree.nodeData(root).node_and_token[0];
            if (try t.staticType(root)) |ty| if (ty == .pointer) return true;
        }
        return tree.nodeTag(root) == .array_access or tree.nodeTag(root) == .deref;
    }

    /// `lhs = rhs`, or `lhs op= rhs` if `op` is given, where `lhs` is in
    /// memory (`writesMemory`): an element of a mutable slice, whose index
    /// must be in bounds as for a read, or what a mutable pointer points
    /// at, or a field of a struct in one of them. The memory of the value
    /// written takes a new version. The fields beside the path keep their
    /// values, and an integer written is known, and the length of a slice:
    /// other facts about memory of that type are lost.
    fn memoryWrite(t: *Translation, node: Node.Index, lhs: Node.Index, rhs: Node.Index, op: ?Op) Error!void {
        const tree = t.source.tree;
        var names: std.ArrayList([]const u8) = .empty;
        var fields: std.ArrayList(Ast.TokenIndex) = .empty;
        const array = try t.arrayAssigned(lhs);
        var root = array orelse lhs;
        const direct = array != null and (try t.staticType(root)).? == .pointer;
        // The path from the last pointer on, as `b.c` of `a.p.b.c`.
        var through = direct;
        while (!through and tree.nodeTag(root) == .field_access) {
            const inner, const field = tree.nodeData(root).node_and_token;
            try names.append(t.c.arena, tree.tokenSlice(field));
            try fields.append(t.c.arena, field);
            root = inner;
            if (try t.staticType(root)) |ty| through = ty == .pointer;
        }
        std.mem.reverse([]const u8, names.items);
        std.mem.reverse(Ast.TokenIndex, fields.items);
        // Where the root is: an element of a slice, or what a pointer
        // points at; and its read now, with its obligations.
        var place: MemoryPlace = undefined;
        var old: Term = undefined;
        switch (if (through) .identifier else tree.nodeTag(root)) {
            .array_access => {
                const base = try t.expression(tree.nodeData(root).node_and_node[0]);
                if (manyItems(base.ty)) return t.unsupported(root);
                if (base.ty == .unknown) {
                    _ = try t.expression(tree.nodeData(root).node_and_node[1]);
                    return t.unreadWrite(tree.nodeMainToken(root), rhs, base.ty);
                }
                if (base.ty != .slice or !base.ty.slice.mutable) return t.unsupportedAt(tree.nodeMainToken(root), "assignment to an element of '{s}'", .{base.ty.name()});
                const r = try t.readFrom(root, base);
                place = .{ .element = .{ .base = r.base, .index = r.index } };
                old = r.term;
            },
            else => {
                const p = try t.expression(if (!through and tree.nodeTag(root) == .deref) tree.nodeData(root).node else root);
                if (p.ty == .unknown) return t.unreadWrite(tree.nodeMainToken(root), rhs, p.ty);
                if (p.ty != .pointer) return t.unsupported(root);
                if (!p.ty.pointer.mutable) return t.unsupportedAt(tree.firstToken(lhs), "assignment through '{s}'", .{p.ty.name()});
                place = .{ .pointer = p };
                old = try t.call(.load, &.{ try t.refined(p.ty.pointer.child.*), try t.ref(p.operand), try t.memoryOf(p.ty.pointer.child.*, p.operand) });
            },
        }
        const root_ty = place.ty();
        const structs = try t.c.arena.alloc(Type.Container, names.items.len);
        var ty = root_ty;
        for (names.items, fields.items, structs) |name, field, *st| {
            if (ty == .unknown) return t.unreadWrite(field, rhs, ty);
            if (ty != .structure) return t.unsupportedAt(field, "assignment to a field of '{s}'", .{ty.name()});
            st.* = ty.structure;
            ty = (memberNamed(try t.membersOf(ty), name) orelse return t.unsupportedAt(field, "field '{s}' of '{s}'", .{ name, st.name })).ty.*;
        }
        const value = if (array != null) try t.elementAssigned(node, lhs, rhs, op, ty) else if (op) |o| value: {
            // Zig reads the old value before it evaluates `rhs`.
            const leaf = t.remembered(lhs, false) orelse leaf: {
                var leaf = if (place == .pointer) try t.pointee(place.pointer) else try t.unpack(old, root_ty);
                for (names.items, structs) |name, st| leaf = try t.fieldOf(leaf, name, memberNamed(try t.membersOf(.{ .structure = st }), name).?.ty.*);
                break :leaf leaf;
            };
            try t.remember(lhs, leaf, false);
            const claim = try t.compoundText(node, lhs, rhs);
            break :value try t.assignedAs(node, try t.operationOn(node, o, leaf, lhs, rhs, claim), ty);
        } else value: {
            _ = try t.bind(.let, .zero, "_", old);
            break :value try t.expressionAs(rhs, ty, .plain);
        };
        // The root before and after the write, once the value is known:
        // evaluating it may write too.
        const at = t.offset(tree.firstToken(lhs));
        var before: Value = if (names.items.len > 0) try t.placeValue(place, root_ty, at) else undefined;
        const ruled = array == null and t.anyRuled(structs);
        if (ruled) _ = try t.changed(node, lhs, before, structs, names.items, value, try t.refineValue(if (op == null) rhs else lhs, value, ty), true);
        try t.writtenAt(ty, switch (place) {
            .element => |x| x.base.operand,
            .pointer => |p| p.operand,
        });
        var after = try t.placeValue(place, root_ty, at);
        for (names.items, structs, 0..) |name, st, k| {
            for (try t.membersOf(.{ .structure = st })) |f| {
                if (std.mem.eql(u8, f.name, name)) continue;
                // The other fields are the values they were.
                if (t.partRead(before.operand, .{ .field = f.name })) |same| {
                    _ = try t.notePart(after.operand, .{ .field = f.name }, same);
                    if (!ruled) continue;
                }
                // Of a slice behind a pointer that the code has not read,
                // nothing is known. An element is read anew each time.
                if (!ruled and f.ty.* == .slice and place == .pointer) continue;
                if (try t.fieldSize(after.operand, f)) |a| {
                    try t.fact(at, try t.intEq(a, (try t.fieldSize(before.operand, f)).?));
                }
            }
            const next = memberNamed(try t.membersOf(.{ .structure = st }), name).?.ty.*;
            after = try t.fieldOf(after, name, next);
            if (k + 1 < names.items.len) before = try t.fieldOf(before, name, next);
        }
        if (try t.size(ty, try t.ref(after.operand))) |a| try t.fact(at, try t.intEq(a, (try t.size(ty, try t.ref(value.operand))).?));
    }

    /// `size` of the field `f` of `s`. This binds nothing: where the code
    /// reads the field, it learns its range, and most fields it never reads.
    /// Provisional name.
    fn fieldSize(t: *Translation, s: Operand, f: Type.Member) Allocator.Error!?Term {
        const p = try t.predicate(f.ty.*) orelse return null;
        const field = try t.c.field(try t.ref(s), f.name);
        return t.size(f.ty.*, try t.call(.value, &.{ try t.coreType(f.ty.*), p, field }));
    }

    /// `v` of `ty` itself, if it is an integer, or its length, if it is a
    /// slice. Provisional name.
    fn size(t: *Translation, ty: Type, v: Term) Allocator.Error!?Term {
        return switch (ty) {
            .int => v,
            .slice => |slice| try t.call(.len, &.{ try t.refined(slice.elem.*), v }),
            else => null,
        };
    }

    /// The assignment of `rhs`, or of an operation on it, to a part of a
    /// value of the opaque type `ty`, or to what one points at: it may
    /// change any memory. Provisional name.
    fn unreadWrite(t: *Translation, token: Ast.TokenIndex, rhs: Node.Index, ty: Type) Error!void {
        _ = try t.expressionAs(rhs, t.untyped(), .plain);
        try t.assumeSafe(token, ty);
        try t.written(ty);
    }

    /// The read of `place` in memory now, with its bounds assumed: they
    /// were claimed before.
    fn placeRead(t: *Translation, place: MemoryPlace, at: usize) Allocator.Error!Term {
        return switch (place) {
            .element => |e| t.call(.at, &.{ try t.refined(e.base.ty.slice.elem.*), try t.ref(e.base.operand), try t.memoryOf(e.base.ty.slice.elem.*, e.base.operand), try t.ref(e.index.operand), try t.assumedHole(at), try t.assumedHole(at) }),
            .pointer => |p| t.call(.load, &.{ try t.refined(p.ty.pointer.child.*), try t.ref(p.operand), try t.memoryOf(p.ty.pointer.child.*, p.operand) }),
        };
    }

    /// The value at `place` in memory now, whose type is `ty`. Provisional
    /// name.
    fn placeValue(t: *Translation, place: MemoryPlace, ty: Type, at: usize) Allocator.Error!Value {
        return switch (place) {
            .element => t.unpack(try t.placeRead(place, at), ty),
            .pointer => |p| t.pointee(p),
        };
    }

    /// Binds the fact `prop`, which holds without proof, by an assumed hole
    /// at `at`.
    fn fact(t: *Translation, at: usize, prop: Term) Allocator.Error!void {
        _ = try t.bind(.let, .zero, "_", try t.c.ann(try t.assumedHole(at), prop));
    }

    /// What `node`, sliced, is a slice of: itself, or all of the array that
    /// it is or points at.
    fn slicedValue(t: *Translation, node: Node.Index) Error!Value {
        const ty = try t.staticType(node) orelse try t.placeType(node);
        const value = if (ty != null and ty.? == .array) array: {
            var address: ?Address = null;
            const p = try t.addressOf(node, node, null, &address);
            if (address) |a| try t.escaped(a);
            break :array p;
        } else try t.expression(node);
        return try t.arraySlice(node, value) orelse value;
    }

    /// The slice `xs[a..b]` or `xs[a..]` of a slice: `a <= b <= xs.len`.
    /// Its length is `b - a`.
    fn sliceOf(t: *Translation, node: Node.Index) Error!Value {
        const tree = t.source.tree;
        const full = tree.fullSlice(node).?;
        if (full.ast.sentinel != .none) return t.unsupported(node);
        const base = try t.slicedValue(full.ast.sliced);
        if (manyItems(base.ty)) return t.unsupported(node);
        if (base.ty == .unknown) {
            _ = try t.expression(full.ast.start);
            if (full.ast.end.unwrap()) |end| _ = try t.expression(end);
            try t.assumeSafe(tree.nodeMainToken(node), base.ty);
            return t.partOf(full.ast.sliced, base.ty);
        }
        if (base.ty != .slice) return t.unsupported(node);
        const elem = try t.refined(base.ty.slice.elem.*);
        const usize_ty: Type = .{ .int = usize_type };
        const a = try t.expressionAs(full.ast.start, usize_ty, .plain);
        const xs = t.text(full.ast.sliced);
        const start = try t.looseText(full.ast.start);
        const kind = "index out of bounds";
        const p = try t.hole(node, "{s} >= 0", .{start}, kind);
        var b: Value = undefined;
        var q: Operand = undefined;
        var r: Term = undefined;
        if (full.ast.end.unwrap()) |end| {
            b = try t.expressionAs(end, usize_ty, .plain);
            const stop = try t.looseText(end);
            q = try t.claimed(node, try t.call(.le, &.{ try t.ref(a.operand), try t.ref(b.operand) }), "{s} <= {s}", .{ start, stop }, "slice start after end");
            const len = try t.call(.len, &.{ elem, try t.ref(base.operand) });
            r = try t.ref(try t.claimed(node, try t.call(.le, &.{ try t.ref(b.operand), len }), "{s} <= {s}.len", .{ stop, xs }, kind));
        } else {
            b = (try t.length(base)).?;
            q = try t.claimed(node, try t.call(.le, &.{ try t.ref(a.operand), try t.ref(b.operand) }), "{s} <= {s}.len", .{ start, xs }, kind);
            r = try t.hole(node, "{s}.len <= {s}.len", .{ xs, xs }, "internal");
        }
        const s: Operand = .{ .level = try t.bind(.let, .many, "_", try t.call(.slice, &.{ elem, try t.ref(base.operand), try t.ref(a.operand), try t.ref(b.operand), p, try t.ref(q), r })) };
        const ty = try t.coreType(base.ty);
        _ = try t.bind(.let, .zero, "_", try t.call(.proof, &.{ ty, try t.sliceLength(elem, a.operand, b.operand), try t.ref(s) }));
        const level = try t.bind(.let, .many, "_", try t.call(.value, &.{ ty, try t.sliceLength(elem, a.operand, b.operand), try t.ref(s) }));
        return .{ .operand = .{ .level = level }, .ty = base.ty };
    }

    /// The property in the type of `slice(elem, s, a, b, ...)`, at the
    /// current depth.
    fn sliceLength(t: *Translation, elem: Term, a: Operand, b: Operand) Allocator.Error!Term {
        const inner = t.depth() + 1;
        const len = try t.call(.len, &.{ elem, try t.c.variable(0) });
        const difference = try t.call(.sub, &.{ try t.refAt(b, inner), try t.refAt(a, inner) });
        return t.c.lambda("t", try t.call(.Eq, &.{ try t.c.builtin(.Int), len, difference }));
    }

    /// `@memset(dst, value)`: what `dst` points at changes.
    fn memset(t: *Translation, node: Node.Index, dst_node: Node.Index, value: Node.Index) Error!void {
        const dst = try t.asSlice(dst_node);
        if (dst.ty == .unknown) return t.unreadWrite(t.source.tree.nodeMainToken(node), value, dst.ty);
        if (dst.ty != .slice or !dst.ty.slice.mutable) return t.unsupportedAt(t.source.tree.nodeMainToken(node), "'@memset' of '{s}'", .{dst.ty.name()});
        _ = try t.expressionAs(value, dst.ty.slice.elem.*, .plain);
        try t.writtenAt(dst.ty.slice.elem.*, dst.operand);
    }

    /// The value of `node`, as a slice if it is a pointer to an array.
    fn asSlice(t: *Translation, node: Node.Index) Error!Value {
        const value = try t.expression(node);
        return try t.arraySlice(node, value) orelse value;
    }

    /// `@memcpy(dst, src)` or `@memmove(dst, src)` on slices: their lengths
    /// must be equal. What `dst` points at changes.
    fn memcpy(t: *Translation, node: Node.Index, dst_node: Node.Index, src_node: Node.Index) Error!void {
        const dst = try t.asSlice(dst_node);
        const src = try t.asSlice(src_node);
        const token = t.source.tree.nodeMainToken(node);
        const name = t.source.tree.tokenSlice(token);
        const ok = dst.ty == .slice and dst.ty.slice.mutable and src.ty == .slice and src.ty.slice.elem.coerces(dst.ty.slice.elem.*);
        if (!ok) return t.unsupportedAt(token, "'{s}' of '{s}' to '{s}'", .{ name, src.ty.name(), dst.ty.name() });
        const dst_len = (try t.length(dst)).?;
        const src_len = (try t.length(src)).?;
        const goal = try t.call(.Eq, &.{ try t.c.builtin(.Int), try t.ref(dst_len.operand), try t.ref(src_len.operand) });
        try t.obligation(node, goal, "{s}.len == {s}.len", .{ t.text(dst_node), t.text(src_node) }, if (std.mem.eql(u8, name, "@memcpy")) "@memcpy lengths" else "@memmove lengths");
        try t.writtenAt(dst.ty.slice.elem.*, dst.operand);
    }

    /// Whether the callee `node` is `std.debug.assert`, or `assert` where
    /// the file declares `const assert = std.debug.assert;`.
    fn peerCoerces(v: Value, to: Type) bool {
        return if (v.ty == .comptime_int) v.coerces(to) else v.ty.coerces(to);
    }

    /// `absurd(motive, h)`, where the hole `h` claims that the path is
    /// impossible. An `assumed` hole is never reported: the path is one that
    /// the precondition rules out. The facts from depth `floor` up, when it
    /// is given, deny `claim`.
    fn absurdAt(t: *Translation, token: Ast.TokenIndex, motive: Term, claim: []const u8, kind: []const u8, assumed: bool, floor: ?u32) Allocator.Error!Term {
        const h = try t.holeAt(token, "{s}", .{claim}, kind);
        const o = &t.obligations.items[t.obligations.items.len - 1];
        o.assumed = assumed or t.visit != null;
        o.floor = floor;
        return t.call(.absurd, &.{ motive, h });
    }

    /// The end of the path at `node`, as a value of type `motive`, if `node`
    /// is code that never goes on: `unreachable`, `@panic` and
    /// `std.debug.panic`, which claim that no path reaches them, and a call
    /// of any other `noreturn` function, whose own contract says when it may
    /// be called. Provisional name.
    fn stopped(t: *Translation, node: Node.Index, motive: Term) Error!?Term {
        const tree = t.source.tree;
        const main = tree.nodeMainToken(node);
        const mark = t.binders.items.len;
        switch (tree.nodeTag(node)) {
            .unreachable_literal => return try t.impossible(main, motive),
            .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => {
                if (!std.mem.eql(u8, tree.tokenSlice(main), "@panic")) return null;
                var buffer: [2]Node.Index = undefined;
                for (tree.builtinCallParams(&buffer, node).?) |param| {
                    if (tree.nodeTag(param) != .string_literal) _ = try t.expression(param);
                }
                return try t.close(mark, try t.impossible(main, motive));
            },
            .call_one, .call_one_comma, .call, .call_comma => {
                if (!never(try t.calledType(node) orelse return null)) return null;
                var buffer: [1]Node.Index = undefined;
                const callee_ = tree.fullCall(&buffer, node).?.ast.fn_expr;
                const first = tree.firstToken(node);
                _ = try t.callExpression(node);
                if (!std.mem.eql(u8, t.text(callee_), "std.debug.panic")) return try t.close(mark, try t.absurdAt(first, motive, "", "assumed", true, null));
                // zct knows all there is to know of it.
                _ = t.file.output.unresolved.orderedRemove(node);
                return try t.close(mark, try t.impossible(first, motive));
            },
            else => return null,
        }
    }

    /// `unreachable` at `token`, as a value of type `motive`.
    fn impossible(t: *Translation, token: Ast.TokenIndex, motive: Term) Allocator.Error!Term {
        return t.absurdAt(token, motive, "this path is impossible", "unreachable", false, null);
    }

    /// The type of the arithmetic `a op b` by Zig's peer type resolution:
    /// an integer, `comptime_int` or float type. A `comptime_int` coerces
    /// to an integer type only if it fits; a value of an integer type known
    /// at compile time, such as an array's length, keeps its type.
    fn peer(t: *Translation, node: Node.Index, a: Value, b: Value) Error!Type {
        if ((a.exact or b.exact) and (a.ty == .int or a.exact or a.ty == .comptime_int) and (b.ty == .int or b.exact or b.ty == .comptime_int)) return .comptime_int;
        const ty = if (peerCoerces(a, b.ty)) b.ty else if (peerCoerces(b, a.ty)) a.ty else return t.mismatch(node, a.ty, b.ty);
        return switch (ty) {
            .int, .comptime_int, .float => ty,
            .bool, .slice, .array, .void, .enumeration, .optional, .error_union, .error_set, .structure, .tagged_union, .pointer, .unknown => t.mismatch(node, a.ty, b.ty),
        };
    }

    fn mismatch(t: *Translation, node: Node.Index, a: Type, b: Type) Error {
        const main = t.source.tree.nodeMainToken(node);
        return t.unsupportedAt(main, "'{s}' on '{s}' and '{s}'", .{ t.source.tree.tokenSlice(main), a.name(), b.name() });
    }

    /// The float operation `op` on `a` and `b` of type `ty`: opaque, with no
    /// obligation.
    fn floatOp(t: *Translation, op: core.Builtin, ty: Type, a: Value, b: Value) Allocator.Error!Value {
        const level = try t.bind(.let, .many, "_", try t.call(op, &.{ try t.c.int(ty.float.bits), try t.ref(a.operand), try t.ref(b.operand) }));
        return .{ .operand = .{ .level = level }, .ty = ty };
    }

    /// A hole that claims `goal`, bound by an erased `let`.
    fn obligation(t: *Translation, node: Node.Index, goal: Term, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!void {
        _ = try t.claimed(node, goal, claim, args, kind);
    }

    /// The proof of `goal`, claimed by a hole. The code after it may rely on
    /// the claim even if zct cannot prove it, since the program would have
    /// stopped there, so one mistake gives one error.
    fn claimed(t: *Translation, node: Node.Index, goal: Term, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!Operand {
        const h = try t.hole(node, claim, args, kind);
        const term = try t.c.ann(h, goal);
        const level = try t.bind(.let, .zero, "_", term);
        if (t.visit == null and t.file.output.found != null) t.madeAgain(level, term);
        return .{ .level = level };
    }

    /// Notes that the last obligation is the binder `level`, which stands for
    /// `term`, and whether this path made it before. Provisional name.
    fn madeAgain(t: *Translation, level: u32, term: Term) void {
        const all = t.obligations.items;
        const o = &all[all.len - 1];
        o.bound = .{ .level = level, .term = term };
        for (all[0 .. all.len - 1]) |other| {
            const b = other.bound orelse continue;
            if (other.offset != o.offset or !std.mem.eql(u8, other.claim, o.claim)) continue;
            if (b.level < level and t.binders.items[b.level].term == b.term) o.repeated = true;
        }
    }

    /// A hole for an obligation of the operation `node`.
    fn hole(t: *Translation, node: Node.Index, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!Term {
        return t.holeAt(t.source.tree.nodeMainToken(node), claim, args, kind);
    }

    /// A hole for an obligation reported at `token`.
    fn holeAt(t: *Translation, token: Ast.TokenIndex, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!Term {
        return t.holeAtOffset(t.offset(token), claim, args, kind);
    }

    /// A hole for an obligation reported at the offset `at` of the file.
    /// Inside a loop, it keeps the names of the binders in scope.
    fn holeAtOffset(t: *Translation, at: usize, comptime claim: []const u8, args: anytype, kind: []const u8) Allocator.Error!Term {
        // The callee's own check proves it.
        if (t.visit != null) return t.assumedHole(at);
        std.debug.assert(t.obligations.items.len == t.c.holes);
        try t.obligations.append(t.c.arena, .{
            .offset = at,
            .claim = try std.fmt.allocPrint(t.file.arena, claim, args),
            .kind = kind,
            .shown = try t.shownBinders(),
            .in_loop = t.loops > 0,
            .guess = t.step.s.role == .guess,
        });
        return t.c.hole();
    }

    /// The binders in scope as notes show them, or null if there is none.
    fn shownBinders(t: *Translation) Allocator.Error!?*const Shown {
        const binders = t.binders.items;
        var i = binders.len;
        while (i > 0 and binders[i - 1].shown == null) i -= 1;
        var outer: ?*const Shown = if (i > 0) binders[i - 1].shown else null;
        for (binders[i..], i..) |*b, depth_| {
            const shown = try t.c.arena.create(Shown);
            shown.* = .{ .name = b.name, .stamp = b.stamp, .depth = depth_, .outer = outer };
            b.shown = shown;
            outer = shown;
        }
        return outer;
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
        _ = checked: {
            check.checkDefinitions(t.c) catch |err| break :checked err;
            break :checked check.infer(t.c, .{ .unfilled = &unfilled }, try t.c.ann(term, ty));
        } catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return t.file.fail(t.file.tree.tokenStart(t.file.tree.nodeMainToken(t.node)), "internal error: the translation does not check: {s}", .{@errorName(err)}),
        };
        const levels = try t.c.arena.alloc([]const u8, t.binders.items.len);
        for (t.binders.items, levels) |b, *name| name.* = b.name;
        const names: explain.Names = .{ .levels = levels, .functions = &t.functions, .joins = &t.joins, .addresses = &t.addresses };
        if (t.file.output.found) |found| for (t.obligations.items) |o| {
            if (!o.assumed and !o.possible and !o.guess and !o.repeated) try found.claimed.append(t.file.arena, .{ .offset = o.offset, .source = o.claim });
        };
        var reported: std.StringHashMapUnmanaged(void) = .empty;
        for (unfilled.items) |unproven| {
            const o = t.obligations.items[unproven.hole];
            if (o.assumed or o.log != null) continue;
            if (o.possible or o.guess) {
                const found = t.file.output.found.?;
                if (o.guess) {
                    found.traps = true;
                } else if (!found.possible) {
                    const met = try arith.denial(t.c, t.c.arena, unproven.depth, unproven.scope, unproven.claims, o.floor.?, .{});
                    found.possible = met.values != null;
                }
                continue;
            }
            const via = if (o.via) |v| v.offset else 0;
            const key = try std.fmt.allocPrint(t.c.arena, "{d}\x00{d}\x00{s}", .{ o.offset, via, o.claim });
            if ((try reported.getOrPut(t.c.arena, key)).found_existing and t.file.output.found == null) continue;
            var u = unproven;
            if (o.floor) |floor| u.why = try arith.denial(t.c, t.c.arena, u.depth, u.scope, u.claims, floor, .{});
            if (u.gave_up) {
                try t.file.fail(o.offset, "cannot prove {s} ({s}): the arithmetic procedure gave up", .{ o.claim, o.kind });
            } else {
                try t.file.fail(o.offset, "cannot prove {s} ({s})", .{ o.claim, o.kind });
            }
            const own = try t.namesAt(o, names);
            if (t.file.output.found != null) {
                try t.file.output.claims.put(t.file.arena, t.file.output.messages.items.len - 1, try t.claimOf(o, unproven, own));
                continue;
            }
            try t.explainHole(o, u, own);
        }
        try t.tellLogs(unfilled.items, names);
    }

    /// `names`, with the binders in scope at `o`. Provisional name.
    fn namesAt(t: *Translation, o: Obligation, names: explain.Names) Allocator.Error!explain.Names {
        const innermost = o.shown orelse return names;
        const levels = try t.c.arena.alloc([]const u8, innermost.depth + 1);
        const stamps = try t.c.arena.alloc(?Number, innermost.depth + 1);
        var next: ?*const Shown = innermost;
        while (next) |b| : (next = b.outer) {
            levels[b.depth] = b.name;
            stamps[b.depth] = b.stamp;
        }
        var own = names;
        own.levels = levels;
        own.stamps = stamps;
        return own;
    }

    /// Notes what the facts say of each value of each compile log in the
    /// function, on each path that a run may take. Provisional name.
    fn tellLogs(t: *Translation, unfilled: []const check.Unfilled, names: explain.Names) Allocator.Error!void {
        const arena = t.file.arena;
        const output = t.file.output;
        var logs: std.ArrayList(usize) = .empty;
        for (t.file.blocks) |block| {
            if (annotations.functionAround(t.file.tree, block.token) == t.node) try File.logsIn(arena, block, &logs);
        }
        for (logs.items) |log| _ = try output.logs.getOrPutValue(arena, log, .empty);
        var next: usize = 0;
        while (next < unfilled.len) {
            const o = t.obligations.items[unfilled[next].hole];
            const log = o.log orelse {
                next += 1;
                continue;
            };
            var facts: std.ArrayList([]const u8) = .empty;
            try facts.appendSlice(arena, log.tests);
            var only = log.only;
            var none = false;
            var some = false;
            var reached = false;
            while (next < unfilled.len) : (next += 1) {
                const u = unfilled[next];
                const asked = t.obligations.items[u.hole];
                if (asked.log != log) break;
                var scope: std.ArrayList(@TypeOf(u.goal)) = .empty;
                var said: std.ArrayList(bool) = .empty;
                for (u.scope, u.claims, 0..) |fact_, claimed_, level| {
                    if (level >= log.floor and claimed_) continue;
                    try scope.append(t.c.arena, fact_);
                    try said.append(t.c.arena, claimed_);
                }
                if (arith.prove(t.c, t.c.arena, u.depth, scope.items, u.goal, .{})) |verdict| {
                    if (verdict == .proven) continue;
                } else |err| if (err == error.OutOfMemory) return error.OutOfMemory;
                if (try arith.contradictory(t.c, t.c.arena, u.depth, scope.items, said.items, .{})) continue;
                reached = true;
                if (asked.case) |case| if (std.mem.eql(u8, case, "none")) {
                    none = true;
                } else {
                    some = true;
                };
                const known = try arith.known(t.c, t.c.arena, u.depth, scope.items, u.goal) orelse continue;
                var own = try t.namesAt(o, names);
                const newest = try explain.newest(t.c, arena, u.depth, own, known.facts, &.{known.of});
                own.newest = &newest;
                own.now = log.memory;
                const levels = try t.c.arena.dupe([]const u8, own.levels);
                for (log.renamed) |level| levels[level] = try std.fmt.allocPrint(arena, "{s} (earlier)", .{levels[level]});
                own.levels = levels;
                if (log.whole and known.value == null) {
                    const stands_for = try explain.value(t.c, arena, u.depth, own, known.of);
                    if (!std.mem.eql(u8, stands_for, log.source.?)) try facts.append(arena, try std.fmt.allocPrint(arena, "{s} == {s}", .{ log.source.?, stands_for }));
                }
                for (try explain.facts(t.c, arena, u.depth, own, known.facts)) |text_| {
                    for (facts.items) |f| {
                        if (std.mem.eql(u8, f, text_)) break;
                    } else try facts.append(arena, text_);
                }
                if (known.value) |n| if (log.whole) {
                    only = try std.fmt.allocPrint(arena, "{d}", .{n});
                };
            }
            if (!reached) continue;
            if (none and !some) only = "null";
            if (some and !none) try facts.append(arena, try std.fmt.allocPrint(arena, "{s} != null", .{log.source.?}));
            const source = log.source orelse {
                try output.say(arena, log.at, log.offset, "a run may reach this");
                continue;
            };
            const list = try std.mem.join(arena, ", ", facts.items);
            const text_ = if (only) |value|
                if (list.len == 0) try std.fmt.allocPrint(arena, "'{s}' is {s}", .{ source, value }) else try std.fmt.allocPrint(arena, "'{s}' is {s}, known facts: {s}", .{ source, value, list })
            else if (list.len == 0)
                try std.fmt.allocPrint(arena, "no known facts about '{s}'", .{source})
            else
                try std.fmt.allocPrint(arena, "known facts about '{s}': {s}", .{ source, list });
            try output.say(arena, log.at, log.offset, text_);
        }
    }

    /// What the obligation `o` claims, which the hole `u` leaves unproven.
    fn claimOf(t: *Translation, o: Obligation, u: check.Unfilled, names: explain.Names) Allocator.Error!Claim {
        const arena = t.c.arena;
        var claim: Claim = .{ .source = o.claim, .solved = null, .refuted = false };
        const floor = o.floor orelse {
            claim.solved = try explain.claim(t.c, t.file.arena, u.depth, names, u.goal, true);
            if (claim.solved == null) return claim;
            const facts = try std.mem.concat(arena, @TypeOf(u.goal), &.{ u.scope, &.{u.goal} });
            const claimed_too = try std.mem.concat(arena, bool, &.{ u.claims, &.{false} });
            claim.refuted = try arith.contradictory(t.c, arena, u.depth, facts, claimed_too, .{});
            return claim;
        };
        // The facts from `floor` up deny the claim. One alone is its
        // negation.
        var denied: ?@TypeOf(u.goal) = null;
        for (u.scope[floor..], u.claims[floor..]) |fact_, claimed_| {
            if (claimed_ or try explain.claim(t.c, arena, u.depth, names, fact_, false) == null) continue;
            if (denied != null) return claim;
            denied = fact_;
        }
        const fact_ = denied orelse return claim;
        claim.solved = try explain.claim(t.c, t.file.arena, u.depth, names, fact_, false);
        claim.refuted = if (arith.prove(t.c, arena, u.depth, u.scope[0..floor], fact_, .{})) |verdict| verdict == .proven else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.GaveUp => false,
        };
        return claim;
    }

    /// The notes after the error for the obligation `o` that the hole `u`
    /// leaves unproven (diagnostics spec): the known facts, the values that
    /// break the claim when the procedure found them, where a precondition
    /// comes from, and last a hint for a common fix.
    fn explainHole(t: *Translation, o: Obligation, u: check.Unfilled, all: explain.Names) Allocator.Error!void {
        const arena = t.file.arena;
        const atoms = try arena.alloc(@TypeOf(u.why.facts[0]), if (u.why.values) |values| values.len else 0);
        if (u.why.values) |values| for (values, atoms) |a, *slot| {
            slot.* = a.atom;
        };
        const newest = try explain.newest(t.c, arena, u.depth, all, u.why.facts, atoms);
        var names = all;
        names.newest = &newest;
        if (o.via) |via| switch (via.kind) {
            .entry => try t.file.note(via.offset, "when the loop starts here", .{}),
            .end => try t.file.note(via.offset, "after an iteration that ends here", .{}),
            .@"continue" => try t.file.note(via.offset, "after an iteration that continues here", .{}),
        };
        const known = try explain.facts(t.c, arena, u.depth, names, u.why.facts);
        if (known.len == 0) {
            try t.file.note(o.offset, "no known facts share a variable with the claim", .{});
        } else {
            try t.file.note(o.offset, "known facts: {s}", .{try std.mem.join(arena, ", ", known)});
        }
        if (u.why.values) |values| if (values.len > 0) {
            // Older reads of one place all print alike.
            var parts: std.StringArrayHashMapUnmanaged(void) = .empty;
            for (values) |a| {
                try parts.put(arena, try std.fmt.allocPrint(arena, "{s} = {d}", .{ try explain.value(t.c, arena, u.depth, names, a.atom), a.value }), {});
            }
            try t.file.note(o.offset, "the facts allow {s}", .{try std.mem.join(arena, ", ", parts.keys())});
        };
        if (o.after) try t.file.note(o.offset, "these facts are from before the assignment, and the claim is about the values after it", .{});
        if (o.origin) |origin| try t.file.noteIn(o.origin_unit, origin, "{s} of '{s}' declared here", .{ o.origin_kind, o.callee });
        // Inside a loop, the facts may be missing for want of an invariant.
        const in_loop = o.in_loop;
        if (std.mem.endsWith(u8, o.kind, " overflow")) {
            const invariant = if (in_loop) ", state a loop invariant" else "";
            if (wrappingForm(t.file.tree.source[o.offset..])) |op| {
                try t.file.note(o.offset, "to fix: assert a bound at the start of the function{s}, or use '{s}'", .{ invariant, op });
            } else if (in_loop) {
                try t.file.note(o.offset, "to fix: assert a bound at the start of the function, or state a loop invariant", .{});
            } else {
                try t.file.note(o.offset, "to fix: assert a bound at the start of the function", .{});
            }
        } else if (std.mem.eql(u8, o.kind, "null unwrap")) {
            try t.file.note(o.offset, "to fix: test 'if ({s})' first, or use 'orelse'", .{o.claim});
        } else if (std.mem.eql(u8, o.kind, "index out of bounds") or std.mem.eql(u8, o.kind, "division by zero") or std.mem.eql(u8, o.kind, "negative dividend")) {
            if (in_loop) {
                try t.file.note(o.offset, "to fix: test 'if ({s})' first, assert it at the start of the function, or state a loop invariant", .{o.claim});
            } else {
                try t.file.note(o.offset, "to fix: test 'if ({s})' first, or assert it at the start of the function", .{o.claim});
            }
        }
    }

    /// Fails if a word annotates the statement at `token`: words on
    /// statements come in later tasks. Ghost code is translated with the
    /// statements, by `statements`.
    fn noBlockAt(t: *Translation, token: Ast.TokenIndex) Error!void {
        for (t.file.blocks) |block| {
            if (block.token != token or block.start < t.start or block.start >= t.end) continue;
            const word = block.word orelse continue;
            if (word == .ignore) continue;
            return t.refuse(wordOffset(t.file.tree.source, block.start), "unsupported construct: '{t}'", .{word}, false);
        }
    }

    fn unsupported(t: *Translation, node: Node.Index) Error {
        const tree = t.source.tree;
        const main = tree.nodeMainToken(node);
        const tag = tree.nodeTag(node);
        switch (tag) {
            .call_one, .call_one_comma, .call, .call_comma => {
                var buffer: [1]Node.Index = undefined;
                const fn_expr = tree.fullCall(&buffer, node).?.ast.fn_expr;
                return t.refuse(t.placeOfToken(tree.firstToken(node)), "unsupported construct: call to '{s}'", .{t.text(fn_expr)}, true);
            },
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

    /// The error for the call at `token` of the function `name`, whose
    /// return type `ret`, a node of `tree`, zct cannot read. When zct would
    /// have to evaluate comptime code to tell it, the error says so
    /// (zig-subset spec, "Calls to unchecked functions").
    fn returnTypeError(t: *Translation, token: Ast.TokenIndex, name: []const u8, tree: Ast, ret: Node.Index) Error {
        const at = t.placeOfToken(token);
        if (comptimeType(tree, ret)) return t.refuse(at, "unsupported construct: call of '{s}', whose return type '{s}' needs comptime evaluation", .{ name, nodeText(tree, ret) }, true);
        return t.refuse(at, "unsupported construct: call of '{s}', whose return type is '{s}'", .{ name, nodeText(tree, ret) }, true);
    }

    fn unsupportedType(t: *Translation, node: Node.Index) Error {
        return t.unsupportedAt(t.source.tree.firstToken(node), "type '{s}'", .{t.text(node)});
    }

    fn unsupportedAt(t: *Translation, token: Ast.TokenIndex, comptime format: []const u8, args: anytype) Error {
        return t.failAt(token, "unsupported construct: " ++ format, args);
    }

    /// Reports an error at `token` and ends the path.
    fn failAt(t: *Translation, token: Ast.TokenIndex, comptime format: []const u8, args: anytype) Error {
        return t.refuse(t.placeOfToken(token), format, args, false);
    }

    /// The offset in the file of `token` of the source being translated.
    fn offset(t: *Translation, token: Ast.TokenIndex) usize {
        return t.source.base + t.source.tree.tokenStart(token);
    }

    /// Where the function's file has `token` of the source being translated.
    /// The default of a field may be in another file: then where the
    /// statement starts that uses it. Provisional name.
    fn placeOfToken(t: *Translation, token: Ast.TokenIndex) usize {
        if (t.source.unit == t.file.index) return t.offset(token);
        const s = t.step.s;
        if (s.source.unit == t.file.index) return s.source.base + s.source.tree.tokenStart(s.source.tree.firstToken(s.node));
        return t.file.tree.tokenStart(t.fn_token);
    }

    /// Like `unsupportedAt`, at `token` of the contract expression `e`.
    fn unsupportedIn(t: *Translation, e: Expr, token: Ast.TokenIndex, comptime format: []const u8, args: anytype) Error {
        return t.refuse(e.offset(token), "unsupported construct: " ++ format, args, false);
    }

    /// Reports the error at `offset`, once however many paths reach it, and
    /// ends the path. `wrappable` says whether a `trusted` wrapper is a way around
    /// it. Provisional name.
    fn refuse(t: *Translation, at: usize, comptime format: []const u8, args: anytype, wrappable: bool) Error {
        if (t.quiet) return error.Unsupported;
        const messages = t.file.output.messages.items;
        const message = try std.fmt.allocPrint(t.file.arena, format, args);
        for (messages) |m| {
            if (m.kind == .@"error" and m.offset == at and m.unit == null and std.mem.eql(u8, m.text, message)) return error.Unsupported;
        }
        try t.file.fail(at, "{s}", .{message});
        if (wrappable) try t.file.note(at, "to call it from checked code, wrap it in a '//@ trusted' function with a contract", .{});
        return error.Unsupported;
    }

    /// The source of `node`.
    fn text(t: *Translation, node: Node.Index) []const u8 {
        return nodeText(t.source.tree, node);
    }

    /// The text of `node` for a claim that puts it beside an operator: in
    /// parentheses when `node` binds more loosely than every operator.
    fn looseText(t: *Translation, node: Node.Index) Allocator.Error![]const u8 {
        return switch (t.source.tree.nodeTag(node)) {
            .@"orelse", .@"catch", .@"if", .if_simple, .@"switch", .switch_comma => std.fmt.allocPrint(t.file.arena, "({s})", .{t.text(node)}),
            else => t.text(node),
        };
    }

    fn depth(t: *Translation) u32 {
        return @intCast(t.binders.items.len);
    }

    /// Drops the binders from `mark` up, and what was read of values there.
    fn unbind(t: *Translation, mark: usize) void {
        t.binders.shrinkRetainingCapacity(mark);
        while (t.bound.items.len > 0 and t.bound.items[t.bound.items.len - 1].level.? >= mark) t.bound.pop().?.level = null;
        while (t.parts.items.len > 0 and t.parts.items[t.parts.items.len - 1].depth > mark) _ = t.parts.pop();
        while (t.unfoldings.items.len > 0 and t.unfoldings.items[t.unfoldings.items.len - 1].depth > mark) _ = t.unfoldings.pop();
    }

    /// What was read of `of` as `how` says, if it was.
    fn partRead(t: *Translation, of: Operand, how: Part.How) ?Value {
        var i = t.parts.items.len;
        const last = i -| max_parts;
        while (i > last) {
            i -= 1;
            const part = t.parts.items[i];
            if (std.meta.eql(part.of, of) and part.how.same(how)) return part.value;
        }
        return null;
    }

    /// Records that `of`, read as `how` says, is `value`, for the code under
    /// the binders in scope now.
    fn notePart(t: *Translation, of: Operand, how: Part.How, value: Value) Allocator.Error!Value {
        if (of == .level) try t.parts.append(t.c.arena, .{ .of = of, .how = how, .value = value, .depth = t.binders.items.len });
        return value;
    }

    /// `value`, with the payload that a test showed it holds, if one did.
    fn withHeld(t: *Translation, value: Value) Value {
        if (value.payload != null or (value.ty != .optional and value.ty != .tagged_union)) return value;
        const known = t.partRead(value.operand, .held) orelse return value;
        var v = value;
        v.payload = known.payload;
        v.variant = known.variant;
        return v;
    }

    /// Records whether the enum, union or bool `of` has the variant `name`,
    /// for the code under the binders in scope now.
    fn noteVariant(t: *Translation, of: Operand, name: []const u8, holds: bool) Allocator.Error!void {
        _ = try t.notePart(of, if (holds) .{ .is = name } else .{ .isnt = name }, undefined);
    }

    /// Whether `of`, with the variants `members`, has the variant `name`, if
    /// the tests on this path tell.
    fn variantKnown(t: *Translation, of: Operand, members: []const Type.Member, name: []const u8) ?bool {
        const active = t.activeVariant(of) orelse {
            if (t.partRead(of, .{ .isnt = name }) != null) return false;
            for (members) |m| {
                if (!std.mem.eql(u8, m.name, name) and t.partRead(of, .{ .isnt = m.name }) == null) return null;
            }
            return true;
        };
        return std.mem.eql(u8, active, name);
    }

    fn activeVariant(t: *Translation, of: Operand) ?[]const u8 {
        var i = t.parts.items.len;
        const last = i -| max_parts;
        while (i > last) {
            i -= 1;
            const part = t.parts.items[i];
            if (std.meta.eql(part.of, of)) switch (part.how) {
                .is => |name| return name,
                .held => return part.value.variant orelse continue,
                else => {},
            };
        }
        return null;
    }

    /// `k`, where `of` is known to have the variant `name`, or not to have
    /// any of `names`.
    fn noting(t: *Translation, k: *const K, of: Operand, names: []const []const u8, holds: bool) Allocator.Error!*const K {
        if (names.len == 0) return k;
        return t.kPointer(.{ .noted = .{ .of = of, .names = names, .holds = holds, .k = k } });
    }

    /// `k`, the prong `p` of a `switch` on `of`, which knows the variants it
    /// is taken for.
    fn notingProng(t: *Translation, k: *const K, of: Operand, p: Prong, members: []const Type.Member) Allocator.Error!*const K {
        var names: std.ArrayList([]const u8) = .empty;
        for (members, 0..) |m, i| {
            if (p.takes(i) == (p.count == 1)) try names.append(t.c.arena, m.name);
        }
        return t.noting(k, of, names.items, p.count == 1);
    }

    /// The prong of a variant that the value switched on is known not to have.
    fn excludedArm(t: *Translation, motive: Term) Allocator.Error!Term {
        _ = try t.bind(.branch, .many, "_", undefined);
        const term = try t.absurdAt(t.source.tree.nodeMainToken(t.step.s.node), motive, "the variant is another", "unreachable", true, null);
        t.pop();
        return term;
    }

    /// The field `name` of the struct `s`, of type `ty`.
    fn fieldOf(t: *Translation, s: Value, name: []const u8, ty: Type) Allocator.Error!Value {
        if (t.partRead(s.operand, .{ .field = name })) |v| return v;
        return t.notePart(s.operand, .{ .field = name }, try t.unpack(try t.c.field(try t.ref(s.operand), name), ty));
    }

    /// The field that `node` reads of `x`, whose type zct cannot read: of
    /// its declared type, if zct finds the declaration, as for an untagged
    /// union. zct assumes that the field of one is the active one.
    fn unreadField(t: *Translation, node: Node.Index, x: Value, u: Type.Unknown) Error!Value {
        const tree = t.source.tree;
        const lhs, const field = tree.nodeData(node).node_and_token;
        const name = tree.tokenSlice(field);
        const c = try t.unreadContainer(u);
        const is_struct = if (c) |found| is_struct: {
            const declaring = (try t.sourceOf(found.unit)).tree;
            var buffer: [2]Node.Index = undefined;
            break :is_struct declaring.tokenTag(declaring.fullContainerDecl(&buffer, found.node).?.ast.main_token) == .keyword_struct;
        } else false;
        if (!is_struct) try t.assumeSafe(field, x.ty);
        // A value of an unknown type may be a pointer, whose field a write
        // changes.
        const found = c orelse return t.partOf(lhs, x.ty);
        if (t.partRead(x.operand, .{ .field = name })) |v| return v;
        const ty: Type = if (is_struct) .{ .structure = found } else .{ .tagged_union = found };
        const member = memberNamed(try t.membersOf(ty), name) orelse return t.partOf(lhs, x.ty);
        return t.notePart(x.operand, .{ .field = name }, try t.anyValue(member.ty.*, try collapsed(t.file.arena, t.text(node))));
    }

    /// Adds a binder and returns its level.
    fn bind(t: *Translation, kind: @FieldType(Binder, "kind"), multiplicity: Multiplicity, name: []const u8, term: Term) Allocator.Error!u32 {
        const level = t.depth();
        try t.binders.append(t.c.arena, .{ .kind = kind, .multiplicity = multiplicity, .name = name, .term = term });
        return level;
    }

    /// The locals as they are, for `restore` to put back once a path is
    /// done. Between the two, each `save` has its own `restore`, or fails.
    /// Provisional name.
    fn save(t: *Translation) Allocator.Error!Saved {
        const at = t.saved.items.len;
        try t.saved.appendSlice(t.c.arena, t.locals.items);
        return .{ .at = at, .len = t.locals.items.len, .open = t.open };
    }

    fn restore(t: *Translation, s: Saved) Allocator.Error!void {
        t.locals.clearRetainingCapacity();
        try t.locals.appendSlice(t.c.arena, t.saved.items[s.at..][0..s.len]);
        t.saved.shrinkRetainingCapacity(s.at);
        t.open = s.open;
    }

    const Saved = struct { at: usize, len: usize, open: []const []const u8 };

    /// Removes the binder of a prong.
    fn pop(t: *Translation) void {
        std.debug.assert(t.binders.items[t.binders.items.len - 1].kind == .branch);
        t.unbind(t.binders.items.len - 1);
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
        t.unbind(mark);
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

    /// The statements of the block `node`. In real code, the statements
    /// of each ghost block come before the statement it annotates, and
    /// those of a ghost block before the closing brace come last.
    fn statements(t: *Translation, node: Node.Index) Allocator.Error![]const Statement {
        const tree = t.source.tree;
        var list: std.ArrayList(Statement) = .empty;
        var buffer: [2]Node.Index = undefined;
        for (tree.blockStatements(&buffer, node).?) |statement_node| {
            try t.ghostAt(&list, tree.firstToken(statement_node));
            try list.append(t.c.arena, .{ .node = statement_node, .source = t.source });
        }
        try t.ghostAt(&list, tree.lastToken(node));
        return list.items;
    }

    /// Appends the statements of the ghost blocks that annotate `token` of
    /// real code, except the claims of the precondition, which the body
    /// assumes.
    fn ghostAt(t: *Translation, list: *std.ArrayList(Statement), token: Ast.TokenIndex) Allocator.Error!void {
        if (t.source.ghost) return;
        for (t.file.blocks, 0..) |block, i| {
            if (block.token != token or block.word != null) continue;
            const assumed = std.mem.indexOfScalar(usize, t.contract.ghost, i) != null;
            const ghost = block.text orelse continue;
            const source = try t.c.arena.create(Source);
            source.* = .{ .tree = ghost.tree, .base = ghost.base, .ghost = true, .unit = t.file.index };
            var buffer: [2]Node.Index = undefined;
            for (ghost.tree.blockStatements(&buffer, ghost.node).?) |statement_node| {
                if (assumed and !annotations.isLog(ghost.tree, statement_node)) continue;
                try list.append(t.c.arena, .{ .node = statement_node, .source = source });
            }
        }
    }

    /// `node` of the source being translated, as a list of one statement.
    fn one(t: *Translation, node: Node.Index) Allocator.Error![]const Statement {
        return t.c.arena.dupe(Statement, &.{.{ .node = node, .source = t.source }});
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

test "a return type needs comptime evaluation when a call, if, switch, block or comptime names it" {
    const cases = [_]struct { []const u8, bool }{
        .{ "Pair(u8)", true },
        .{ "Pair(u8,)", true },
        .{ "Map(u8, u16, u32)", true },
        .{ "Map(u8, u16, u32,)", true },
        .{ "@Int(.unsigned, 8)", true },
        .{ "@Int(.unsigned, 8,)", true },
        .{ "@Pick(u8, u16, u32)", true },
        .{ "@Pick(u8, u16, u32,)", true },
        .{ "if (big) u64", true },
        .{ "if (big) u64 else u8", true },
        .{ "switch (n) { 0 => u8, else => u16 }", true },
        .{ "switch (n) { 0 => u8, else => u16, }", true },
        .{ "blk: { break :blk u8; }", true },
        .{ "blk: { {} }", true },
        .{ "blk: { _ = 1; _ = 2; break :blk u8; }", true },
        .{ "blk: { {} {} {} }", true },
        .{ "comptime u8", true },
        .{ "?Pair(u8)", true },
        .{ "Pair(u8)!u8", true },
        .{ "anyerror!Pair(u8)", true },
        .{ "*const Pair(u8)", true },
        .{ "[*:0]Pair(u8)", true },
        .{ "*align(4) Pair(u8)", true },
        .{ "*align(1:0:1) Pair(u8)", true },
        .{ "[*:0]align(4) Pair(u8)", true },
        .{ "[@sizeOf(u32)]u8", true },
        .{ "[4]Pair(u8)", true },
        .{ "[4:0]Pair(u8)", true },
        .{ "u32", false },
        .{ "?*const [4:0]u8", false },
        .{ "anyerror![]u8", false },
        .{ "std.ArrayList(u8)", true },
        .{ "std.mem.Allocator", false },
    };
    for (cases) |case| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const text = try std.fmt.allocPrintSentinel(arena.allocator(), "fn f() {s} {{}}", .{case[0]}, 0);
        const tree = try Ast.parse(arena.allocator(), text, .{});
        try std.testing.expectEqual(0, tree.errors.len);
        var buffer: [1]Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, tree.rootDecls()[0]).?;
        std.testing.expectEqual(case[1], comptimeType(tree, proto.ast.return_type.unwrap().?)) catch |err| {
            std.debug.print("return type '{s}'\n", .{case[0]});
            return err;
        };
    }
}
