//! The ownership passes (ownership spec, design D8): which resources each
//! function must free, on which paths it does, and which pointers and
//! slices borrow from what. Provisional name.
//!
//! A `Flow` is what `flow.zig` makes of a checked function: its control
//! flow, with only what happens to resources and to the values that may
//! hold pointers. `solve` runs over the flows of the whole run, since what a
//! call does depends on the callee, and repeats until no `Summary` changes.
//!
//! The analysis of a flow is a forward dataflow over its blocks. Its state
//! says for each cell, which is a variable, a field of one or a temporary,
//! which resources it may be and which loans it may hold, and for each
//! resource whether it may be alive or used up. Where two paths meet, the
//! states are united, so an error means that some path may go wrong, even
//! one that the code's conditions rule out.
//!
//! A slice or pointer is an alias of its allocation: `const b = a;` makes
//! both the same resource. A value of a type with a `deinit` moves instead.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const annotations = @import("annotations.zig");
const Message = @import("source.zig").Message;
const timing = @import("timing.zig");

/// The number of a cell in its flow.
pub const Cell = u32;
/// A function by its unit and its node there.
pub const Key = struct { unit: u32, node: u32 };
/// The names of the fields that lead somewhere, where `*` follows a pointer.
pub const Path = []const []const u8;

pub const CellInfo = struct {
    /// How the source names it.
    name: []const u8,
    /// The cell it is a part of, and the part: a field, or `*` for what a
    /// pointer points at.
    parent: ?Cell = null,
    part: []const u8 = "",
    /// The index of the parameter it is.
    param: ?u32 = null,
    temporary: bool = false,
    /// Whether it is a slice, so that a write to what it points at is one to
    /// an element.
    slice: bool = false,
    /// The `deinit` of the type of what it is a part of.
    deinit: ?Key = null,
    /// Whether its type is one of the library's.
    library: bool = false,
    /// Whether it is an arena, so that ending it ends all that it made.
    arena: bool = false,
};

/// A place that code names: the cell `cell`, or what is `path` inside it,
/// or inside what it points at if `deref`, or, if `far`, inside what values
/// there point at in turn.
pub const Place = struct { cell: Cell, deref: bool = false, far: bool = false, path: Path = &.{} };

/// What uses a resource up.
pub const How = enum {
    freed,
    destroyed,
    deinitialized,
    moved,
    returned,
    stored,
    passed,

    fn text(how: How) []const u8 {
        return switch (how) {
            .freed => "freed",
            .destroyed => "destroyed",
            .deinitialized => "deinitialized",
            .moved => "moved",
            .returned => "returned",
            .stored => "stored",
            .passed => "used up",
        };
    }

    fn isFree(how: How) bool {
        return switch (how) {
            .freed, .destroyed, .deinitialized, .passed => true,
            .moved, .returned, .stored => false,
        };
    }
};

/// What a resource is, which says how it is used up.
pub const Kind = enum {
    memory,
    item,
    value,

    fn done(kind: Kind) []const u8 {
        return switch (kind) {
            .memory => "freed",
            .item => "destroyed",
            .value => "deinitialized",
        };
    }
};

/// Why a cell ends or loses its value.
pub const Exit = enum {
    scope,
    @"return",
    failure,
    jump,
    assignment,

    fn text(exit: Exit) []const u8 {
        return switch (exit) {
            .scope => "before it goes out of scope",
            .@"return" => "before this return",
            .failure => "if this fails",
            .jump => "before this jump",
            .assignment => "before this assignment drops it",
        };
    }
};

/// The allocators that a new resource may come from: cells, and whether
/// one of them is an arena by its name.
pub const Source = struct {
    cells: []const Cell = &.{},
    arena: bool = false,
    /// The parameters that are among them, one bit each. Whether one is an
    /// arena, the callers say.
    params: u32 = 0,
    /// The fields that are among them. What the code that sets one gives it,
    /// says whether it is an arena.
    fields: []const Field = &.{},
};

/// The allocator that the field `index` of the values of a type is, whose
/// declaration is `key`. Provisional name.
pub const Field = struct { key: Key, index: u5, name: []const u8 };

/// What code sets a `Field` to: an allocator from `origin`. Of a literal
/// whose type zct does not know, `key` is null. Provisional name.
pub const Stored = struct { key: ?Key, index: u5 = 0, name: []const u8, origin: Origin, at: usize };

/// Where an allocator comes from, as the source says. Provisional name.
pub const Origin = union(enum) {
    /// zct cannot tell, or it is no allocator.
    none,
    arena,
    /// A general-purpose one.
    other,
    /// `std.testing.allocator`, which only tests may use, so that what gets
    /// it says nothing about the rest of the code.
    tested,
    param: u32,
    field: Field,
};

/// What a change does to a pointer or slice that leads to what changes, from
/// least to most (ownership spec, "What ends a borrow"; design D1 of
/// `quiet-ownership`). Provisional names.
pub const Harm = enum {
    /// Another value is in the same place.
    written,
    /// Elements change all at once, or in a callee.
    shuffled,
    /// zct cannot tell.
    unsure,
    /// One of the items is gone, and the others stay, as in a hash map.
    removed,
    /// What was there is gone: freed, moved, or no longer that item.
    ended,

    pub fn most(a: ?Harm, b: ?Harm) ?Harm {
        const x = a orelse return b;
        const y = b orelse return a;
        return if (@backingInt(x) > @backingInt(y)) x else y;
    }
};

pub const Arg = struct {
    /// What the argument is, or what it is the address of if `address`.
    cell: ?Cell,
    /// The value passed, which holds the loan of an address.
    value: ?Cell,
    address: bool = false,
    /// Whether the callee may write through it.
    mutable: bool = false,
    /// What it leads to that a callee without a flow may change, and that
    /// its result may point at.
    changes: []const Memory = &.{},
    gives: []const Memory = &.{},
    /// Whether that says all that the callee does to it.
    known: bool = false,
    allocator: Origin = .none,
    /// How many containers of the library it is a field in, each in the
    /// next, as 1 for `set.entries`.
    within: u8 = 0,
    /// Whether it is a handle, such as an allocator: what gets it borrows
    /// what the handle does, and not the handle.
    handle: bool = false,
    /// Whether it is a container of the library.
    container: bool = false,
    /// Whether it uses an allocator that it holds, and none that the call
    /// passes.
    managed: bool = false,
    /// Whether it is only a part of a buffer.
    partial: bool = false,
    /// The arguments that lead to where an unchecked callee keeps it, one
    /// bit each.
    kept: u32 = 0,
    /// Whether nothing says if an unchecked callee keeps it: no leak then,
    /// and no borrow.
    lost: bool = false,
    /// Whether the call uses it up where it succeeds, as `realloc` does.
    takes: bool = false,
    /// Whether the call leaves it owning nothing, as `toOwnedSlice` does.
    empties: bool = false,
    /// Whether the result owns it from now on, as that of `fromOwnedSlice`
    /// does. Provisional name.
    becomes: bool = false,
};

/// Whether something goes through the items of a container, and if so whether
/// they are in memory that the container may move, or stay where the
/// container is, as those of an `EnumMap`. Provisional names.
pub const Iterates = enum { no, memory, fixed };

pub const Call = struct {
    /// The callee, if its flow says what it does to its arguments.
    callee: ?Key,
    args: []const Arg,
    /// The arguments that the result borrows from, where only the contract
    /// says so.
    borrows: []const u32 = &.{},
    /// Whether the result points into what the first argument, a container,
    /// holds, as that of `addOne` does.
    inside: bool = false,
    /// Whether the result goes through the items of the first argument, a
    /// container, and points at none of them.
    iterates: Iterates = .no,
    /// The index of the argument that the call deinitializes, as `x` in
    /// `x.deinit()`.
    ends: ?usize = null,
    /// Whether it is a `deinit` of the first argument by its name only, as
    /// zct cannot read the type: it may own no more what it is a part of.
    ends_some: bool = false,
    /// Whether that argument is a pointer to what the call deinitializes:
    /// the pointer stays, and what it points at must still be destroyed.
    /// Provisional name.
    through: bool = false,
    /// Whether the result may say what the call did, as a `bool` does.
    /// Provisional name.
    tells: bool = false,
    /// Whether the result holds no pointer once it is no error.
    flat: bool = false,
    /// Whether zct does not know the type of the result. Provisional name.
    vague: bool = false,
    /// Whether it takes an item out of the first argument, a container.
    /// Provisional name.
    removes: bool = false,
    /// The cell that gets the result, if it may hold a pointer, and whether
    /// it is a value of a type with a `deinit`.
    to: ?Cell,
    value: bool = false,
    /// Whether the caller owns the result, where no flow says.
    owned: bool = false,
    source: Source = .{},
    /// Whether the result owns nothing yet, where no flow says.
    idle: bool = false,
    /// Whether the result only got an allocator, from which it made nothing
    /// yet, as that could fail. Provisional name.
    empty: bool = false,
    /// Whether what it changes without an allocator may need a `deinit`
    /// afterwards, as for a type of the project's own.
    grows: bool = false,
    /// Set if zct assumes that the callee only borrows its arguments.
    gap: ?Gap = null,
    text: []const u8,
    at: usize,
};

/// The callee of a call that may do more with its arguments than zct knows:
/// how the call names it, and its declaration if zct has that.
pub const Gap = struct { name: []const u8, key: ?Key };

pub const Op = union(enum) {
    /// The cell starts with a value that owns and borrows nothing.
    plain: Cell,
    /// The cell goes out of scope.
    end: struct { cell: Cell, exit: Exit },
    /// The cell gets a new resource, unless it comes from an arena.
    fresh: struct { to: Cell, kind: Kind, source: Source, text: []const u8 },
    /// The cell is a value with a `deinit` made of its parts, such as
    /// `.empty` or `.{ .buf = buf }`.
    build: struct { to: Cell, text: []const u8 },
    /// The cell gets the value read from the place.
    /// A `handle`, such as an allocator, does not need the place later.
    load: struct { to: Cell, from: Place, handle: bool = false },
    /// The temporary also is or holds what `from` does.
    join: struct { to: Cell, from: Cell },
    /// The cell gets the address of the place, or a slice of it. The place
    /// is `above` fields below a union or optional whose payload it is in,
    /// if it is in one.
    /// `maybe` if the place may be behind a pointer that zct does not see,
    /// and `advances` if it is a slice of a variable that the variable gets.
    /// `passed` if only the call that follows gets it.
    borrow: struct { to: Cell, of: Place, region: bool = false, above: ?usize = null, maybe: bool = false, advances: bool = false, passed: bool = false },
    /// Code reads the place.
    read: Place,
    /// Code writes to the place.
    write: struct { place: Place, harm: Harm = .written },
    /// The values at the place, or what they point at if `inside`, are gone,
    /// as those of a slice whose `len` shrinks.
    spoil: struct { of: Place, harm: Harm, inside: bool },
    /// The cell gets the value of `from`, which came from `origin`.
    /// Nothing leads on from what `from` points at if it is a `leaf`.
    assign: struct { to: Cell, from: Cell, origin: ?Cell = null, leaf: bool = false },
    /// What `from` is goes into a part of `to` that has no cell.
    store: struct { to: Cell, from: Cell, leaf: bool = false },
    /// The resource at the cell is used up.
    take: struct { of: Cell, how: How },
    /// Code that zct cannot read may keep or free what the cell is.
    lose: Cell,
    /// zct cannot tell whether what the cell is owns anything here.
    /// Provisional name.
    doubt: Cell,
    /// The cell turned out to be `null` or an error, or not to be.
    absent: Cell,
    present: Cell,
    /// The union at the cell is one of the variants `parts`, or, if `others`,
    /// none of them. Provisional name.
    only: struct { cell: Cell, parts: []const []const u8, others: bool },
    /// The container that the call whose result the cell is put something
    /// in had the key already, and did not keep the new one. Provisional
    /// name.
    existing: Cell,
    call: *const Call,
    /// The function returns the cell's value, or an error if `failure`.
    leave: struct { value: ?Cell, by_value: bool = false, failure: bool = false },
};

/// `failing` if it is in the code of an `errdefer`.
pub const Event = struct { at: usize, op: Op, failing: bool = false };

pub const Block = struct {
    events: std.ArrayList(Event) = .empty,
    next: std.ArrayList(u32) = .empty,
    /// Whether it is where an `if` without an `else` ends. Code that frees
    /// something only there may know why, so zct cannot tell whether what
    /// the other path does is wrong: always, or if the `if` seems to test
    /// something else, only if this function may not have made it.
    /// Provisional name.
    guard: enum { no, weak, always } = .no,
};

pub const Flow = struct {
    key: Key,
    name: []const u8,
    /// Where the function's name is.
    at: usize,
    params: []const ?Cell,
    cells: std.ArrayList(CellInfo) = .empty,
    /// The first block is where the function starts.
    blocks: []Block,
    /// The call of a generic function that this instance is for.
    instance: ?Message = null,
    /// What the result may borrow from, as the contract says.
    borrows: []const Borrows = &.{},
    /// Whether the result is a pointer or a slice, or may be one.
    points: bool = false,
    /// The allocators among its parameters, and those named an arena, one
    /// bit each.
    allocators: u32 = 0,
    arenas: u32 = 0,
    /// Those named a general-purpose one.
    general: u32 = 0,
    /// Which of all its parameters are `comptime T: type`, one bit each:
    /// `params` has none of these. Provisional name.
    types: u32 = 0,
    unread: []const Unread = &.{},
    /// The allocators that it puts in fields.
    stored: []const Stored = &.{},
    /// Whether zct could not read all of the function. It then says nothing
    /// about it, but its callers need what zct could read.
    partial: bool = false,
};

/// A call that zct could not read, in code after a construct that it does
/// not know, say. All that it knows is what the source names. Provisional
/// name.
pub const Unread = struct {
    /// Null if that takes the type of what comes before the name.
    callee: ?Key,
    name: []const u8,
    args: []const Origin,
    at: usize,
};

/// A line `ensures |r| borrows(r, p)` for the parameter `param`, at `at`.
pub const Borrows = struct { param: u32, at: usize };

/// What a function does with one of its parameters.
const Use = struct {
    /// What it uses up where it succeeds, and where it returns an error.
    ok: []const Path = &.{},
    err: []const Path = &.{},
    /// Those of these that it uses up on some paths only.
    some: []const Path = &.{},
    /// Whether one of these is an arena.
    arena: bool = false,
    /// Whether something that zct cannot read may keep or free it.
    lost: bool = false,
    /// The memory it may keep the argument in.
    kept: []const Memory = &.{},
    /// Whether it keeps it on some paths only. Provisional name.
    keeps_some: bool = false,
    /// Whether something else of the caller's points at it afterwards, and so
    /// may own it. Provisional name.
    leads: bool = false,
    /// The memory that it may change.
    changes: []const Memory = &.{},
    /// The parts that the result now owns instead, as after
    /// `const out = b.buf; b.buf = &.{}; return out;`.
    emptied: []const Path = &.{},
    /// The containers that it may add to, which then need a `deinit`.
    grown: []const Path = &.{},
};

/// Memory that a parameter leads to: what is `inner` in what its part
/// `path` points at. If `deep`, also what the values there point at, and if
/// `far`, only something that they do.
pub const Memory = struct {
    param: u32,
    path: Path = &.{},
    inner: Path = &.{},
    deep: bool = false,
    far: bool = false,
    /// Whether it is what an arena made.
    region: bool = false,
    /// The part of the result that points there, for a result.
    holder: Path = &.{},
    /// For a result, how much of `inner` leads to a union or optional whose
    /// payload it is in.
    variant: ?usize = null,
    /// For a change, what it does, and whether that is to what the values
    /// there point at alone, or to the payload of a union or optional there.
    harm: Harm = .ended,
    inside: bool = false,
    payload: bool = false,
    /// For a result, whether zct cannot tell if it points there.
    maybe: bool = false,

    fn same(a: Memory, b: Memory) bool {
        return a.param == b.param and a.region == b.region and a.deep == b.deep and a.far == b.far and samePath(a.path, b.path) and samePath(a.inner, b.inner) and samePath(a.holder, b.holder) and a.harm == b.harm and a.inside == b.inside and a.payload == b.payload and a.variant == b.variant and a.maybe == b.maybe;
    }

    /// Whether `b` is a part of `a`.
    fn covers(a: Memory, b: Memory) bool {
        return a.param == b.param and a.region == b.region and samePath(a.holder, b.holder) and (a.deep or !b.deep) and a.far == b.far and samePath(a.path, b.path) and a.inner.len <= b.inner.len and samePath(a.inner, b.inner[0..a.inner.len]) and
            @backingInt(a.harm) >= @backingInt(b.harm) and a.inside == b.inside and a.payload == b.payload and a.variant == b.variant and (!a.maybe or b.maybe);
    }

    fn less(_: void, a: Memory, b: Memory) bool {
        if (a.param != b.param) return a.param < b.param;
        if (a.deep != b.deep) return b.deep;
        if (a.far != b.far) return b.far;
        if (a.region != b.region) return b.region;
        if (!samePath(a.path, b.path)) return lessPath({}, a.path, b.path);
        if (!samePath(a.inner, b.inner)) return lessPath({}, a.inner, b.inner);
        if (a.harm != b.harm) return @backingInt(a.harm) < @backingInt(b.harm);
        if (a.inside != b.inside) return b.inside;
        if (a.payload != b.payload) return b.payload;
        if (!std.meta.eql(a.variant, b.variant)) return (a.variant orelse 0) < (b.variant orelse 1);
        if (a.maybe != b.maybe) return b.maybe;
        return lessPath({}, a.holder, b.holder);
    }
};

fn sameMemories(a: []const Memory, b: []const Memory) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!x.same(y)) return false;
    return true;
}

/// A part of a result, and whether it owns nothing yet.
const Owned = struct {
    path: Path,
    idle: bool,
    /// Whether zct cannot tell if the caller must free it. Provisional name.
    maybe: bool = false,
    /// The `deinit` of the type of what it is a part of (`CellInfo.deinit`).
    deinit: ?Key = null,
    /// The part of a parameter that it was before, if it only owns what that
    /// did: nothing says that such a part owns anything, as in an iterator.
    /// Provisional name.
    was: ?struct { param: u32, path: Path } = null,

    fn less(_: void, a: Owned, b: Owned) bool {
        return lessPath({}, a.path, b.path);
    }
};

const Summary = struct {
    uses: []const Use,
    /// The parts of the result that the caller owns.
    owned: []const Owned = &.{},
    /// The memory that the result may point at.
    from: []const Memory = &.{},
    /// Whether zct could read only a part of the function, so that all this
    /// says is what it may keep or free.
    partial: bool = false,

    fn same(a: Summary, b: Summary) bool {
        if (a.owned.len != b.owned.len or !sameMemories(a.from, b.from)) return false;
        for (a.owned, b.owned) |x, y| if (x.idle != y.idle or x.maybe != y.maybe or (x.was == null) != (y.was == null) or !samePath(x.path, y.path)) return false;
        for (a.uses, b.uses) |x, y| {
            if (!sameMemories(x.kept, y.kept) or !sameMemories(x.changes, y.changes) or !samePaths(x.emptied, y.emptied) or !samePaths(x.grown, y.grown) or x.arena != y.arena or x.lost != y.lost or x.keeps_some != y.keeps_some or x.leads != y.leads or !samePaths(x.some, y.some) or !samePaths(x.ok, y.ok) or !samePaths(x.err, y.err)) return false;
        }
        return true;
    }
};

pub fn samePath(a: Path, b: Path) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn samePaths(a: []const Path, b: []const Path) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!samePath(x, y)) return false;
    return true;
}

fn hasPath(paths: []const Path, path: Path) bool {
    for (paths) |p| if (samePath(p, path)) return true;
    return false;
}

/// `path` without the pointer that it starts with, if it does.
fn pastPointer(path: Path) Path {
    return if (path.len > 0 and std.mem.eql(u8, path[0], "*")) path[1..] else path;
}

pub fn hasName(path: Path, name: []const u8) bool {
    for (path) |part| if (std.mem.eql(u8, part, name)) return true;
    return false;
}

/// Whether one of `a` and `b` is a part of the other, or they are the same.
fn overlap(a: Path, b: Path) bool {
    const n = @min(a.len, b.len);
    return samePath(a[0..n], b[0..n]);
}

/// A note for each callee that is an ownership gap, at its first call in each
/// file.
pub fn gaps(arena: Allocator, flows: []const Flow) Allocator.Error![]const Message {
    var out: std.ArrayList(Message) = .empty;
    var by_key: std.AutoHashMapUnmanaged(struct { u32, Key }, void) = .empty;
    var by_name: std.StringHashMapUnmanaged(void) = .empty;
    for (flows) |flow| for (flow.blocks) |block| for (block.events.items) |event| {
        if (event.op != .call) continue;
        const made = event.op.call;
        const gap = made.gap orelse continue;
        const known = if (gap.key) |key|
            (try by_key.getOrPut(arena, .{ flow.key.unit, key })).found_existing
        else
            (try by_name.getOrPut(arena, try std.fmt.allocPrint(arena, "{d} {s}", .{ flow.key.unit, gap.name }))).found_existing;
        if (known) continue;
        const text = try std.fmt.allocPrint(arena, "'{s}' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments", .{gap.name});
        try out.append(arena, .{ .kind = .note, .offset = made.at, .text = text, .unit = flow.key.unit });
    };
    return out.items;
}

/// A file of the run, and the list its messages go to. Provisional name.
pub const File = struct { tree: Ast, blocks: []const annotations.Block, messages: *std.ArrayList(Message) };

/// How serious a borrow conflict is.
pub const Level = enum { @"error", warning };

/// What a doubt does: only counts, is also a note, or is an error.
/// Provisional names.
pub const Doubts = enum { count, note, @"error" };

/// What the messages of the files do not tell: how many borrow conflicts
/// comments hid, a note for each comment that hid one, and how many doubts
/// there are. Provisional name.
pub const Rest = struct { conflicts: u32 = 0, notes: []const Message = &.{}, doubts: u32 = 0 };

/// Appends to the messages of each file the errors in `flows`, which are
/// those of the whole run, with borrow conflicts at the level `borrows`
/// and doubts at `doubts`.
/// `files` has the file of each unit. `gpa` backs what the analysis needs.
pub fn solve(gpa: Allocator, arena: Allocator, all: []const Flow, files: []const File, borrows: Level, doubts: Doubts) Allocator.Error!Rest {
    const outer = timing.enter(.ownership);
    defer timing.leave(outer);
    var states = std.heap.ArenaAllocator.init(gpa);
    defer states.deinit();
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    var solver: Solver = .{ .scratch = &scratch, .arena = arena, .state_arena = states.allocator(), .files = files };
    try solver.findArenas(all);
    const flows = try solver.state_arena.dupe(Flow, all);
    const partial = try solver.state_arena.alloc(bool, flows.len);
    for (flows, partial) |flow, *to| to.* = flow.partial;
    solver.partial = partial;
    for (flows, 0..) |flow, i| {
        const entry = try solver.by_key.getOrPutValue(solver.state_arena, flow.key, .empty);
        try entry.value_ptr.append(solver.state_arena, @intCast(i));
        const uses = try solver.state_arena.alloc(Use, flow.params.len);
        @memset(uses, .{});
        try solver.summaries.append(solver.state_arena, .{ .uses = uses, .partial = flow.partial });
    }
    // The callees of each flow, and the callers, which a change of its
    // summary affects.
    const callees = try solver.state_arena.alloc(std.ArrayList(u32), flows.len);
    @memset(callees, .empty);
    for (flows, callees) |*flow, *list| {
        for (flow.blocks) |block| for (block.events.items) |event| {
            const key = switch (event.op) {
                .call => |call| call.callee orelse continue,
                else => continue,
            };
            try list.appendSlice(solver.state_arena, (solver.by_key.get(key) orelse continue).items);
        };
        for (flow.cells.items) |cell| try list.appendSlice(solver.state_arena, (solver.by_key.get(cell.deinit orelse continue) orelse continue).items);
    }
    const callers = try solver.state_arena.alloc(std.ArrayList(u32), flows.len);
    @memset(callers, .empty);
    for (callees, 0..) |list, caller| for (list.items) |callee| try callers[callee].append(solver.state_arena, @intCast(caller));
    const order = try calleesFirst(solver.state_arena, callees);
    const due = try solver.state_arena.alloc(bool, flows.len);
    @memset(due, true);
    // What the last analysis of each flow, with its callees' summaries as
    // they ended up, has to say.
    const said = try solver.state_arena.alloc(std.ArrayList(Message), flows.len);
    // A summary only grows in most code, but nothing makes it, so a limit
    // ends the search.
    var changed = true;
    var round: usize = 0;
    while (changed and round < max_rounds) : (round += 1) {
        changed = false;
        for (order) |i| {
            if (!due[i]) continue;
            due[i] = false;
            said[i] = .empty;
            const summary = try solver.analyze(&flows[i], &said[i]);
            if (summary.same(solver.summaries.items[i])) continue;
            solver.summaries.items[i] = summary;
            changed = true;
            for (callers[i].items) |caller| due[caller] = true;
        }
    }
    var hider: Hider = .{ .arena = solver.state_arena, .files = files };
    // The instances of a generic function have the same doubt.
    var doubted: std.StringHashMapUnmanaged(void) = .empty;
    // One change that several values may borrow across is one doubt, and so
    // are the parts that a function may use up.
    var places: std.AutoHashMapUnmanaged([2]u32, void) = .empty;
    for (flows, said) |flow, added| {
        if (flow.partial) continue;
        const list = files[flow.key.unit].messages;
        var shown = false;
        var another = false;
        for (added.items) |m| {
            if (m.kind == .@"error") {
                // The note about an instance ends each of its errors.
                if (shown) if (flow.instance) |instance| try list.append(arena, instance);
                shown = !(m.conflict or m.doubt) or !try hider.hides(flow.key.unit, m);
                if (shown and m.doubt) {
                    shown = doubts != .count and !(try doubted.getOrPut(solver.state_arena, try placed(solver.state_arena, flow.key.unit, m))).found_existing;
                    another = (try places.getOrPut(solver.state_arena, .{ flow.key.unit, @intCast(m.offset) })).found_existing;
                }
            }
            if (!shown) continue;
            try list.append(arena, m);
            const last = &list.items[list.items.len - 1];
            if (m.doubt) {
                if (doubts == .note or another) last.kind = .note;
            } else if (m.conflict and borrows == .warning) last.kind = .warning;
        }
        if (shown) if (flow.instance) |instance| try list.append(arena, instance);
    }
    return .{ .conflicts = hider.hidden.count(), .notes = try hider.tell(arena, &solver), .doubts = places.count() };
}

/// The message `m` of the file `unit`, as the key of a set.
fn placed(arena: Allocator, unit: u32, m: Message) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{d}:{d}:{s}", .{ unit, m.offset, m.text });
}

/// Hides the borrow conflicts and doubts that `ignore` comments cover. Provisional
/// name.
const Hider = struct {
    arena: Allocator,
    files: []const File,
    /// The comments that hid something, by file and index in its blocks.
    used: std.AutoHashMapUnmanaged([2]usize, void) = .empty,
    /// What was hidden, by file, place and text: the instances of a generic
    /// function have the same conflict.
    hidden: std.StringHashMapUnmanaged(void) = .empty,

    /// Whether a comment covers the conflict or doubt `m` in the file `unit`.
    fn hides(h: *Hider, unit: u32, m: Message) Allocator.Error!bool {
        const file = h.files[unit];
        for (file.blocks, 0..) |block, i| {
            if (!annotations.ignores(file.tree, block, .borrow, m.offset)) continue;
            try h.used.put(h.arena, .{ unit, i }, {});
            try h.hidden.put(h.arena, try placed(h.arena, unit, m), {});
            return true;
        }
        return false;
    }

    /// Returns a note for each comment that hid something, and warns about
    /// each other one in a function that `solver` analyzed.
    fn tell(h: *Hider, arena: Allocator, solver: *Solver) Allocator.Error![]const Message {
        var notes: std.ArrayList(Message) = .empty;
        for (h.files, 0..) |file, unit| for (file.blocks, 0..) |block, i| {
            const ignore = block.ignore orelse continue;
            if (h.used.contains(.{ unit, i })) {
                const text = try std.fmt.allocPrint(arena, "ignored borrow conflict: {s}", .{ignore.reason});
                try notes.append(arena, .{ .kind = .note, .offset = block.start, .text = text, .unit = @intCast(unit) });
                continue;
            }
            const function = annotations.functionAround(file.tree, block.token) orelse continue;
            const flows = solver.by_key.get(.{ .unit = @intCast(unit), .node = @backingInt(function) }) orelse continue;
            // zct says nothing about a function that it read only in part.
            if (for (flows.items) |flow| {
                if (!solver.partial[flow]) break false;
            } else true) continue;
            try file.messages.append(arena, .{ .kind = .warning, .offset = block.start, .text = "this 'ignore' hides no borrow conflict: remove it" });
        };
        return notes.items;
    }
};

/// The numbers of the flows whose callees `callees` lists, each after its
/// callees, but for those that call it in turn.
fn calleesFirst(arena: Allocator, callees: []const std.ArrayList(u32)) Allocator.Error![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    const seen = try arena.alloc(bool, callees.len);
    @memset(seen, false);
    var stack: std.ArrayList(struct { flow: u32, next: usize }) = .empty;
    for (0..callees.len) |start| {
        if (seen[start]) continue;
        seen[start] = true;
        try stack.append(arena, .{ .flow = @intCast(start), .next = 0 });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            const list = callees[top.flow].items;
            if (top.next == list.len) {
                try out.append(arena, top.flow);
                _ = stack.pop();
                continue;
            }
            const callee = list[top.next];
            top.next += 1;
            if (seen[callee]) continue;
            seen[callee] = true;
            try stack.append(arena, .{ .flow = callee, .next = 0 });
        }
    }
    return out.items;
}

/// How often a function may be analyzed again because of what it calls.
const max_rounds = 8;

/// How long the path to the memory that a call changes or gives may be: a
/// recursive callee may lead ever deeper.
const max_depth = 6;

const Solver = struct {
    /// For one analysis, and then the next.
    scratch: *std.heap.ArenaAllocator,
    /// For the messages.
    arena: Allocator,
    /// For the summaries.
    state_arena: Allocator,
    files: []const File,
    /// The flows of each function: several for a generic one.
    by_key: std.AutoHashMapUnmanaged(Key, std.ArrayList(u32)) = .empty,
    summaries: std.ArrayList(Summary) = .empty,
    /// Whether zct could read only a part of each flow.
    partial: []const bool = &.{},
    /// Which parameters of each function are arenas, and which fields of each
    /// type.
    regions: std.AutoHashMapUnmanaged(Key, Regions) = .empty,
    /// The functions with an allocator among their parameters, by name.
    named: std.StringHashMapUnmanaged(std.ArrayList(Key)) = .empty,
    /// The fields that code sets to an allocator, by name.
    fields: std.StringHashMapUnmanaged(std.ArrayList(Field)) = .empty,

    /// Of the allocators among a function's parameters, one bit each.
    const Regions = struct {
        allocators: u32,
        params: u32,
        types: u32,
        /// Those that each call so far passes the allocator of an arena.
        all: u32 = 0,
        /// Those that some call passes one.
        some: u32 = 0,
        /// Those that some call passes a general-purpose one.
        other: u32 = 0,
        /// Those that are named an arena.
        named: u32,
        /// The first call that passes no arena, or that may not.
        not: [32]?struct { unit: u32, at: usize } = @splat(null),

        /// Which of its parameters gets the argument `i` of `count`, in a
        /// call that may leave out the receiver, or null if none that is a
        /// value does.
        fn index(r: Regions, i: usize, count: usize) ?u5 {
            const all = r.params + @popCount(r.types);
            if (count > all or all > 32) return null;
            const at: u5 = @intCast(all - count + i);
            const bit = @as(u32, 1) << at;
            return if (r.types & bit != 0) null else at - @as(u5, @intCast(@popCount(r.types & (bit - 1))));
        }

        /// Those that count as arenas.
        fn arenas(r: Regions) u32 {
            return r.all | r.named & ~r.other;
        }

        /// Those that some calls pass one, and the others something that zct
        /// cannot tell.
        fn unsure(r: Regions) u32 {
            return r.some & ~r.arenas() & ~r.other;
        }

        /// Some call passes what `origin` says as the argument `i`.
        fn starts(r: *Regions, i: usize, origin: Origin) void {
            if (i < 32 and origin != .tested) r.all |= r.allocators & @as(u32, 1) << @intCast(i);
        }
    };

    /// Finds the parameters that only get arenas (ownership spec, "Arenas
    /// behind parameters"): each one that a call passes something starts as
    /// one, and each call that passes something else turns that off, until
    /// none does.
    fn findArenas(s: *Solver, flows: []const Flow) Allocator.Error!void {
        for (flows) |flow| {
            if (flow.allocators == 0) continue;
            const again = s.regions.contains(flow.key);
            const known = try s.regions.getOrPutValue(s.state_arena, flow.key, .{ .allocators = 0, .named = 0, .params = @intCast(flow.params.len), .types = flow.types });
            known.value_ptr.allocators |= flow.allocators;
            known.value_ptr.named |= flow.arenas;
            const same = try s.named.getOrPutValue(s.state_arena, flow.name, .empty);
            if (!again) try same.value_ptr.append(s.state_arena, flow.key);
        }
        for (flows) |flow| for (flow.stored) |x| {
            const known = try s.regions.getOrPutValue(s.state_arena, x.key orelse continue, .{ .allocators = 0, .named = 0, .params = 0, .types = 0 });
            const bit = @as(u32, 1) << x.index;
            if (known.value_ptr.allocators & bit == 0) {
                known.value_ptr.allocators |= bit;
                const same = try s.fields.getOrPutValue(s.state_arena, x.name, .empty);
                try same.value_ptr.append(s.state_arena, .{ .key = x.key.?, .index = x.index, .name = x.name });
            }
            known.value_ptr.starts(x.index, x.origin);
        };
        for (flows) |flow| {
            for (flow.blocks) |block| for (block.events.items) |event| {
                if (event.op == .call) if (s.regions.getPtr(event.op.call.callee orelse continue)) |to| {
                    for (event.op.call.args[0..@min(event.op.call.args.len, 32)], 0..) |arg, i| to.starts(i, arg.allocator);
                };
            };
            for (flow.unread) |call| for (if (call.callee) |key| &.{key} else (s.named.get(call.name) orelse continue).items) |key| {
                const to = s.regions.getPtr(key) orelse continue;
                for (call.args, 0..) |arg, i| to.starts(to.index(i, call.args.len) orelse continue, arg);
            };
        }
        // Of a function that nothing calls, the name says it.
        for (flows) |flow| if (s.regions.getPtr(flow.key)) |known| {
            known.other |= flow.general & ~known.all;
        };
        var changed = true;
        while (changed) {
            changed = false;
            for (flows) |flow| {
                for (flow.blocks) |block| for (block.events.items) |event| {
                    if (event.op != .call) continue;
                    const call = event.op.call;
                    const to = s.regions.getPtr(call.callee orelse continue) orelse continue;
                    for (call.args[0..@min(call.args.len, 32)], 0..) |arg, i| {
                        if (s.passes(flow, to, i, arg.allocator, event.at, true)) changed = true;
                    }
                };
                for (flow.stored) |x| if (x.key) |key| {
                    if (s.passes(flow, s.regions.getPtr(key).?, x.index, x.origin, x.at, true)) changed = true;
                } else for ((s.fields.get(x.name) orelse continue).items) |of| {
                    // It may be of another type, so it settles nothing.
                    const to = s.regions.getPtr(of.key).?;
                    const old = to.*;
                    _ = s.passes(flow, to, of.index, x.origin, x.at, false);
                    to.other = old.other;
                    if (to.all != old.all or to.some != old.some) changed = true;
                };
                for (flow.unread) |call| {
                    // Any function of its name may be the callee.
                    const callees = if (call.callee) |key| &.{key} else (s.named.get(call.name) orelse continue).items;
                    for (callees) |key| {
                        const to = s.regions.getPtr(key) orelse continue;
                        for (call.args, 0..) |arg, i| {
                            if (s.passes(flow, to, to.index(i, call.args.len) orelse continue, arg, call.at, call.callee != null)) changed = true;
                        }
                    }
                }
            }
        }
    }

    /// Notes that a call at `at` in `flow` passes an allocator from `origin`
    /// as the argument `i` of the function that `to` is about, or of another
    /// one of its name unless `sure`. Returns whether that says something
    /// new.
    fn passes(s: *Solver, flow: Flow, to: *Regions, i: usize, origin: Origin, at: usize, sure: bool) bool {
        const bit = @as(u32, 1) << @intCast(i);
        if (to.allocators & bit == 0 or origin == .tested) return false;
        const old = to.*;
        const arena, const other = switch (origin) {
            .none, .tested => .{ false, false },
            .arena => .{ true, false },
            .other => .{ false, true },
            .param => |p| of: {
                const from = s.regions.get(flow.key).?;
                // What only some callers pass an arena, it passes on.
                if (from.some >> @intCast(p) & 1 != 0) to.some |= bit;
                break :of .{ from.arenas() >> @intCast(p) & 1 != 0, from.other >> @intCast(p) & 1 != 0 };
            },
            .field => |f| of: {
                const from = s.regions.get(f.key) orelse break :of .{ false, false };
                if (from.some >> f.index & 1 != 0) to.some |= bit;
                break :of .{ from.arenas() >> f.index & 1 != 0, from.other >> f.index & 1 != 0 };
            },
        };
        if (arena) {
            to.some |= bit;
            return to.some != old.some;
        }
        to.all &= ~bit;
        // A name says more about it than a call that may be another's.
        if (!sure and to.named & bit != 0) return to.all != old.all or to.some != old.some;
        // What fills a field is one step further away.
        if (other and (sure or origin != .field)) to.other |= bit;
        if (to.not[i] == null or to.other != old.other) to.not[i] = .{ .unit = flow.key.unit, .at = at };
        return to.all != old.all or to.some != old.some or to.other != old.other;
    }

    /// Whether the call `c` may let something that zct cannot read keep or
    /// free the argument `i`.
    fn loses(s: *Solver, c: *const Call, i: usize) bool {
        if (c.args[i].lost) return true;
        const flows = s.by_key.get(c.callee orelse return false) orelse return false;
        for (flows.items) |flow| if (s.summaries.items[flow].uses[i].lost) return true;
        return false;
    }

    /// What the function `key` does, over all its instances, or null if it
    /// has no flow, or zct could read only a part of it.
    fn summaryOf(s: *Solver, key: Key) ?Summary {
        const flows = s.by_key.get(key) orelse return null;
        for (flows.items) |i| if (s.summaries.items[i].partial) return null;
        // The instances of one function treat its parameters alike, but for
        // types that have no `deinit`.
        var best = s.summaries.items[flows.items[0]];
        for (flows.items[1..]) |i| {
            const other = s.summaries.items[i];
            if (other.owned.len > best.owned.len) best.owned = other.owned;
            if (other.from.len > best.from.len) best.from = other.from;
        }
        return best;
    }

    fn analyze(s: *Solver, flow: *Flow, messages: *std.ArrayList(Message)) Allocator.Error!Summary {
        defer _ = s.scratch.reset(.{ .retain_with_limit = 16 << 20 });
        var a: Analysis = .{ .solver = s, .flow = flow, .arena = s.scratch.allocator() };
        const all = try a.run(messages);
        if (!flow.partial) return all;
        // The part that zct could not read may free what the other keeps, or
        // give back something else.
        const uses = try s.state_arena.alloc(Use, all.uses.len);
        for (all.uses, uses, 0..) |known, *to, p| to.* = .{
            .leads = known.leads,
            .lost = known.lost or known.ok.len > 0 or known.err.len > 0 or known.kept.len > 0 or for (all.from) |m| {
                // Memory that it made keeps it, or the result is made of it.
                if (m.param == p and (hasName(m.holder, "*") or m.holder.len > 0 and m.path.len == 0 and m.inner.len == 0)) break true;
            } else false,
        };
        return .{ .uses = uses, .partial = true };
    }
};

/// Where a variable is used after the current event, and whether that is
/// where the function returns, or what uses it up, by freeing it without a
/// look at its fields if `freeing`. `hidden` if it is only a call that gets a
/// pointer to what the variable is a part of, which may not look at it.
const Later = struct { at: usize, leaving: bool, ending: bool, freeing: bool, hidden: bool = false };

/// A sorted list of numbers without duplicates, never changed in place.
const Set = []const u32;

fn has(set: Set, x: u32) bool {
    return std.mem.indexOfScalar(u32, set, x) != null;
}

fn unite(arena: Allocator, a: Set, b: Set) Allocator.Error!Set {
    if (b.len == 0 or a.ptr == b.ptr and a.len == b.len) return a;
    if (a.len == 0) return b;
    for (b) |x| {
        if (!has(a, x)) break;
    } else return a;
    var out: std.ArrayList(u32) = .empty;
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len or j < b.len) {
        if (j == b.len or (i < a.len and a[i] < b[j])) {
            try out.append(arena, a[i]);
            i += 1;
        } else {
            if (i < a.len and a[i] == b[j]) i += 1;
            try out.append(arena, b[j]);
            j += 1;
        }
    }
    return out.items;
}

fn without(arena: Allocator, set: Set, x: u32) Allocator.Error!Set {
    if (!has(set, x)) return set;
    var out: std.ArrayList(u32) = .empty;
    for (set) |y| if (y != x) try out.append(arena, y);
    return out.items;
}

fn single(arena: Allocator, x: u32) Allocator.Error!Set {
    return arena.dupe(u32, &.{x});
}

/// Where a resource was used up. `leaves` says whether the fields that hold
/// no memory, such as an allocator, still have their values after that, or
/// is null if zct cannot tell. `frees` has the parts that it frees, if it is
/// a `deinit` that leaves the others. Provisional names.
const Spent = struct { at: usize, how: How, into: []const u8 = "", leaves: ?bool = false, maybe: bool = false, frees: ?[]const Path = null };

const Flag = enum {
    /// It does not exist, or a path found it to be `null`.
    absent,
    /// It has a `deinit` that would free nothing.
    idle,
    /// This function must use it up.
    live,
    /// It is a parameter's, and the caller's until this function takes it.
    held,
    /// Something may keep it, and so may free it.
    lent,
    gone,
    /// It is a parameter's and is used up, and only the parameter names it:
    /// a name that got it on another path may still use it.
    done,
    /// It is a parameter's and is used up, and the parameter has another
    /// value in its place.
    replaced,
    /// The same, but nothing used it up.
    out,
};
const Flags = std.EnumSet(Flag);

fn isUsedUp(flags: Flags) bool {
    return flags.contains(.gone) or flags.contains(.done);
}

/// Whether something must or may still use it up, and nothing has.
fn isOpen(flags: Flags) bool {
    return !isUsedUp(flags) and (flags.contains(.live) or flags.contains(.held));
}

const ResourceState = struct {
    flags: Flags,
    spent: ?Spent = null,
    /// The call that made it own something for the first time, which it did
    /// not if the call failed.
    woken: ?*const Call = null,
    /// The call that left it owning nothing, which it did not if it failed.
    emptied: ?*const Call = null,
    /// What it was before something kept it.
    before: Flags = .initOne(.lent),
    /// The resources that its fields got, if it is a literal that owns
    /// nothing else yet. Provisional name.
    parts: ?Set = null,
};

const CellState = struct {
    /// The resources that the cell may be.
    own: Set = &.{},
    /// Whether one of them may be alive on a path where the cell is not it.
    weak: bool = false,
    /// The loans on what its value points at.
    loans: Set = &.{},
    /// Those of what the values in memory that it leads to may point at,
    /// such as the elements of a list.
    holds: Set = &.{},
    /// Set when what the cell was is used up and is no known resource, or
    /// its value moved.
    spent: ?Spent = null,
    /// Where another variable got the value of this one: the two are the
    /// same until one of them changes. Provisional name.
    moved: ?Spent = null,
    /// The call that gave the cell its value, which used nothing up if the
    /// value is an error.
    fails: ?*const Call = null,

    fn same(a: CellState, b: CellState) bool {
        return std.mem.eql(u32, a.own, b.own) and a.weak == b.weak and std.mem.eql(u32, a.loans, b.loans) and std.mem.eql(u32, a.holds, b.holds) and (a.spent == null) == (b.spent == null) and (a.moved == null) == (b.moved == null) and a.fails == b.fails;
    }
};

const State = struct {
    /// The cells that are not what they start as (`Analysis.initial`).
    cells: std.AutoArrayHashMapUnmanaged(Cell, CellState) = .empty,
    resources: std.ArrayList(ResourceState) = .empty,
    /// The loans on arenas that ended.
    dead: Set = &.{},
    died: ?Spent = null,
    /// The resources of which zct cannot tell whether this function must
    /// still free them, or may. Provisional name.
    doubted: Set = &.{},
    /// Those that `Resource.empty` says nothing about any more. Provisional
    /// name.
    touched: Set = &.{},

    fn clone(s: State, arena: Allocator) Allocator.Error!State {
        return .{ .cells = try s.cells.clone(arena), .resources = try s.resources.clone(arena), .dead = s.dead, .died = s.died, .doubted = s.doubted, .touched = s.touched };
    }
};

const Resource = struct {
    kind: Kind,
    at: usize,
    name: []const u8,
    named: bool = false,
    /// The parameter it is a part of, the part, and the cell of that.
    param: ?u32 = null,
    path: Path = &.{},
    cell: Cell = 0,
    /// The parameters among the allocators that made it, one bit each.
    source: u32 = 0,
    fields: []const Field = &.{},
    /// Whether it owns nothing until something changes it (`Call.empty`).
    empty: bool = false,
};

/// What a loan is on: the storage of a variable, what a cell that is no
/// known resource points at, or a resource.
const Root = union(enum) { storage: Cell, content: Cell, resource: u32 };
/// If `far`, something that the values there point at.
const Target = struct {
    root: Root,
    path: Path,
    far: bool = false,
    /// How much of `path` leads to a union or optional whose payload the
    /// place is in.
    variant: ?usize = null,
};

/// A change to some places: what it does, and to what there. Provisional
/// name.
const Change = struct {
    harm: Harm = .ended,
    /// Whether what the values there point at goes with them, or, if
    /// `inside`, only that.
    deep: bool = false,
    inside: bool = false,
    /// Whether only the payload of a union or optional there may go.
    payload: bool = false,
    /// Whether it fills a buffer, so that what an earlier call wrote there
    /// is gone.
    fills: bool = false,

    fn of(m: Memory) Change {
        return .{ .harm = m.harm, .deep = m.deep, .inside = m.inside, .payload = m.payload };
    }
};

const Loan = struct {
    at: usize,
    targets: std.ArrayList(Target) = .empty,
    /// Whether it is on an arena, or on what borrows from one.
    region: bool = false,
    /// Whether it only names again what a field points at, and is on the
    /// field: a write to what that points at does no harm, but growing what
    /// the field is a part of moves it.
    alias: bool = false,
    /// The field, if `alias`.
    source: Cell = 0,
    /// Whether it is on what a call wrote to all of a buffer, so that the
    /// next such call ends it. Provisional name.
    filled: bool = false,
    /// Whether it is that of an iterator (`Call.iterates`).
    iterates: Iterates = .no,
    /// Whether it is a slice of a variable that the variable then got, so
    /// that a write through it leaves what came before alone. Provisional
    /// name.
    advances: bool = false,
    /// Whether zct cannot tell if the value borrows at all. Provisional name.
    maybe: bool = false,
    /// Whether it is on what a library container holds, and only on some of
    /// that. Provisional name.
    item: bool = false,
    /// Whether it is the address of a place that the source names.
    /// Provisional name.
    exact: bool = false,
    /// Whether the source of a callee without a flow says so.
    unchecked: bool = false,
    /// Whether it is that of a part of memory that a callee made.
    /// Provisional name.
    told: bool = false,
    /// Whether it is on what an allocator leads to, and a value that the
    /// allocator made has it too. Provisional name.
    handled: bool = false,
};

const Analysis = struct {
    solver: *Solver,
    flow: *Flow,
    arena: Allocator,
    resources: std.ArrayList(Resource) = .empty,
    /// The two resources for each one that an event makes: what it made last,
    /// and what it made before in a loop.
    made: std.AutoHashMapUnmanaged(struct { *const Event, usize }, u32) = .empty,
    /// The resource of each part of a parameter.
    held: std.AutoHashMapUnmanaged(Cell, u32) = .empty,
    loans: std.ArrayList(Loan) = .empty,
    /// The loan for each one on what an event made before, by that and what
    /// the event makes.
    older: std.AutoHashMapUnmanaged(struct { u32, u32 }, u32) = .empty,
    loan_of: std.AutoHashMapUnmanaged(struct { *const Event, bool, usize }, u32) = .empty,
    messages: ?*std.ArrayList(Message) = null,
    /// The parts of each cell, and the cells that are a part.
    kids: std.ArrayList(std.ArrayList(Cell)) = .empty,
    nested: std.ArrayList(Cell) = .empty,
    /// Set when the flow got a new cell, so that earlier states lack it.
    grew: bool = false,
    s: State = .{},
    at: usize = 0,
    /// Whether the event is in an `errdefer`.
    failing: bool = false,
    block: u32 = 0,
    index: usize = 0,
    /// What the exits so far did to the resources of the parameters.
    ok: std.ArrayList(Flags) = .empty,
    err: std.ArrayList(Flags) = .empty,
    /// The resources of parameters that a callee uses up on some paths only:
    /// what zct says of that is about the callee.
    inherited: Set = &.{},
    emptied: std.ArrayList(u32) = .empty,
    /// The containers in parameters that this function adds to.
    grown: std.ArrayList(struct { param: u32, path: Path }) = .empty,
    kept: []std.ArrayList(Memory) = &.{},
    /// Whether this is the last pass, over the states of every path.
    exits: bool = false,
    /// The event of each call that may keep an argument.
    keeping: std.AutoHashMapUnmanaged(*const Call, *const Event) = .empty,
    /// The resources that each call may keep.
    keeps: std.AutoHashMapUnmanaged(*const Call, Set) = .empty,
    /// The resources of its arguments that the result of each call has.
    /// Provisional name.
    handed: std.AutoHashMapUnmanaged(*const Call, Set) = .empty,
    /// Whether the flow made a loan so far.
    borrowing: bool = false,
    /// The uses of what is used up that an error names already, by block:
    /// one for each place that used it up is enough.
    told: std.AutoHashMapUnmanaged(struct { u32, usize }, void) = .empty,
    /// The loans that an error says some code breaks, by where that is: many
    /// values may hold one.
    conflicts: std.AutoHashMapUnmanaged(struct { usize, u32 }, void) = .empty,
    /// The resources that an error says leak where something fails.
    failed: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// What the callee that ends a value now does to it.
    ending: ?struct { of: Cell, changes: []const Memory, use: Use } = null,
    /// Whether what a callee uses up now, it does on some paths only, or
    /// keeps on others.
    /// Provisional name.
    partly: bool = false,
    /// Whether what ends now is a container of the library, which frees none
    /// of what its items point at. Provisional name.
    shallow: bool = false,
    /// The pointer that the callee gets to what it ends now, which has
    /// another name.
    pointer: ?Cell = null,
    /// The parameters that something may keep or free that zct cannot read,
    /// one bit each.
    lost_params: u64 = 0,
    /// The parameters that lead to memory which something else of the caller's
    /// points at afterwards, one bit each. Provisional name.
    leading_params: u64 = 0,
    /// The arena that ended, for the notes.
    died_name: []const u8 = "",
    owned: std.ArrayList(Owned) = .empty,
    from: std.ArrayList(Memory) = .empty,
    changes: std.ArrayList(Memory) = .empty,

    fn run(a: *Analysis, messages: *std.ArrayList(Message)) Allocator.Error!Summary {
        a.kept = try a.arena.alloc(std.ArrayList(Memory), a.flow.params.len);
        @memset(a.kept, .empty);
        for (0..a.flow.cells.items.len) |c| try a.link(@intCast(c));
        const blocks = a.flow.blocks;
        var entries = try a.arena.alloc(?State, blocks.len);
        while (true) {
            a.grew = false;
            @memset(entries, null);
            entries[0] = .{};
            var queue: std.ArrayList(u32) = .empty;
            try queue.append(a.arena, 0);
            var steps: usize = 0;
            while (queue.pop()) |b| : (steps += 1) {
                if (steps > 64 * blocks.len) break;
                a.s = try entries[b].?.clone(a.arena);
                try a.pass(b);
                try a.sweep();
                for (blocks[b].next.items) |n| {
                    if (try a.meet(&entries[n], blocks[n].guard)) if (!has(queue.items, n)) try queue.insert(a.arena, 0, n);
                }
            }
            if (!a.grew) break;
        }
        a.messages = messages;
        for (entries, 0..) |entry, b| {
            a.s = try (entry orelse continue).clone(a.arena);
            a.exits = true;
            try a.pass(@intCast(b));
        }
        return a.summary();
    }

    /// Forgets the resources that are used up and that no cell is any more,
    /// as after `free(buf); buf = try alloc(...)`: on a path where the cell
    /// is still the old one, that says nothing about it. One of a parameter
    /// is used up for the parameter alone, as in a loop over a list.
    fn sweep(a: *Analysis) Allocator.Error!void {
        for (a.s.resources.items, 0..) |state, i| {
            const r: u32 = @intCast(i);
            if (!state.flags.contains(.gone)) continue;
            const param = a.resources.items[r].param != null;
            for (a.s.cells.keys(), a.s.cells.values()) |c, s| {
                if (has(s.own, r) and !(param and a.held.get(c) == r)) break;
            } else {
                var flags = state.flags;
                flags.remove(.gone);
                if (param) flags.insert(if (try a.isAnother(r)) .out else .done) else flags = .empty;
                try a.setResource(r, .{ .flags = flags, .spent = state.spent });
            }
        }
    }

    /// Whether the part of a parameter that the used up resource `r` was is
    /// another one now, which code that has the old one must know.
    fn isAnother(a: *Analysis, r: u32) Allocator.Error!bool {
        const c = a.resources.items[r].cell;
        if (has((try a.cell(c)).own, r)) return false;
        try a.noteChange(try a.storage(c), .{ .inside = true });
        return true;
    }

    /// Goes through the events of the block `b`.
    fn pass(a: *Analysis, b: u32) Allocator.Error!void {
        a.block = b;
        for (a.flow.blocks[b].events.items, 0..) |*event, i| {
            a.index = i;
            a.at = event.at;
            a.failing = event.failing;
            try a.step(event);
        }
    }

    /// Unites the state with that of the start of a block, and returns
    /// whether that changed it. If the block is a `guard`, what only one of
    /// the two paths used up is in doubt.
    fn meet(a: *Analysis, entry: *?State, guard: @FieldType(Block, "guard")) Allocator.Error!bool {
        const old = if (entry.*) |*e| e else {
            entry.* = try a.s.clone(a.arena);
            return true;
        };
        var changed = false;
        for (try std.mem.concat(a.arena, Cell, &.{ old.cells.keys(), a.s.cells.keys() })) |c| {
            const x = try a.cellIn(old, c);
            const y = try a.cellIn(&a.s, c);
            var z: CellState = .{
                .own = try unite(a.arena, x.own, y.own),
                .weak = x.weak or y.weak,
                .loans = try unite(a.arena, x.loans, y.loans),
                .holds = try unite(a.arena, x.holds, y.holds),
                .spent = x.spent orelse y.spent,
                .moved = x.moved orelse y.moved,
                .fails = if (x.fails == y.fails) x.fails else null,
            };
            for (z.own) |r| {
                if (!has(x.own, r) and a.resourceIn(old, r).flags.contains(.live)) z.weak = true;
                if (!has(y.own, r) and a.resourceIn(&a.s, r).flags.contains(.live)) z.weak = true;
            }
            if (z.same(x)) continue;
            changed = true;
            try old.cells.put(a.arena, c, z);
        }
        for (a.resources.items, 0..) |_, i| {
            const r: u32 = @intCast(i);
            const x = a.resourceIn(old, r);
            const y = a.resourceIn(&a.s, r);
            if ((guard == .always or guard == .weak and try a.isWeak(r)) and (isUsedUp(x.flags) and isOpen(y.flags) or isUsedUp(y.flags) and isOpen(x.flags)))
                a.s.doubted = try unite(a.arena, a.s.doubted, try single(a.arena, r));
            const z: ResourceState = .{ .flags = x.flags.unionWith(y.flags), .spent = x.spent orelse y.spent, .woken = if (x.woken == y.woken) x.woken else null, .emptied = if (x.emptied == y.emptied) x.emptied else null, .parts = if (x.flags.eql(.initOne(.absent)))
                y.parts
            else if (y.flags.eql(.initOne(.absent)))
                x.parts
            else if (x.parts != null and y.parts != null)
                try unite(a.arena, x.parts.?, y.parts.?)
            else
                null };
            const same = if (z.parts) |all| x.parts != null and all.len == x.parts.?.len else x.parts == null;
            if (same and z.flags.eql(x.flags) and z.woken == x.woken and z.emptied == x.emptied) continue;
            changed = true;
            try a.setResourceIn(old, r, z);
        }
        const doubted = try unite(a.arena, old.doubted, a.s.doubted);
        if (doubted.len != old.doubted.len) changed = true;
        old.doubted = doubted;
        const touched = try unite(a.arena, old.touched, a.s.touched);
        if (touched.len != old.touched.len) changed = true;
        old.touched = touched;
        const dead = try unite(a.arena, old.dead, a.s.dead);
        if (dead.len != old.dead.len) changed = true;
        old.dead = dead;
        old.died = old.died orelse a.s.died;
        return changed;
    }

    /// Whether a cell that may be the resource `r` may also be something
    /// else.
    fn isWeak(a: *Analysis, r: u32) Allocator.Error!bool {
        for (a.s.cells.values()) |s| {
            if (has(s.own, r) and (s.weak or s.own.len > 1 or s.loans.len > 0)) return true;
        }
        return false;
    }

    // Cells and resources.

    fn info(a: *Analysis, c: Cell) CellInfo {
        return a.flow.cells.items[c];
    }

    fn cellIn(a: *Analysis, s: *const State, c: Cell) Allocator.Error!CellState {
        return s.cells.get(c) orelse a.initial(s, c);
    }

    fn cell(a: *Analysis, c: Cell) Allocator.Error!CellState {
        return a.cellIn(&a.s, c);
    }

    fn setCell(a: *Analysis, c: Cell, to: CellState) Allocator.Error!void {
        try a.s.cells.put(a.arena, c, to);
    }

    /// What a cell is before anything assigns it: a part of a parameter is
    /// the caller's, and a part of another cell is part of what that is.
    fn initial(a: *Analysis, s: *const State, c: Cell) Allocator.Error!CellState {
        const i = a.info(c);
        if (i.param) |_| return .{ .own = try single(a.arena, try a.heldBy(c)) };
        const parent = i.parent orelse return .{};
        const p = try a.cellIn(s, parent);
        // What a pointer borrows from is what it leads to, and says nothing
        // about where that points.
        const loans: Set = if (std.mem.eql(u8, i.part, "*")) &.{} else p.loans;
        if (p.own.len == 1 and a.held.get(parent) == p.own[0]) return .{ .own = try single(a.arena, try a.heldBy(c)), .loans = loans, .holds = p.holds };
        return .{ .loans = loans, .holds = p.holds };
    }

    /// The resource that the parameter or the part of one `c` is.
    fn heldBy(a: *Analysis, c: Cell) Allocator.Error!u32 {
        if (a.held.get(c)) |r| return r;
        var path: std.ArrayList([]const u8) = .empty;
        var at = c;
        while (a.info(at).parent) |parent| : (at = parent) try path.insert(a.arena, 0, a.info(at).part);
        const r: u32 = @intCast(a.resources.items.len);
        try a.resources.append(a.arena, .{ .kind = .memory, .at = a.flow.at, .name = a.info(c).name, .named = true, .param = a.info(at).param, .path = path.items, .cell = c });
        try a.held.put(a.arena, c, r);
        return r;
    }

    fn resourceIn(a: *Analysis, s: *const State, r: u32) ResourceState {
        if (r < s.resources.items.len) return s.resources.items[r];
        return .{ .flags = .initOne(if (a.resources.items[r].param == null) .absent else .held) };
    }

    fn resource(a: *Analysis, r: u32) ResourceState {
        return a.resourceIn(&a.s, r);
    }

    fn setResourceIn(a: *Analysis, s: *State, r: u32, to: ResourceState) Allocator.Error!void {
        while (s.resources.items.len <= r) try s.resources.append(a.arena, a.resourceIn(s, @intCast(s.resources.items.len)));
        s.resources.items[r] = to;
    }

    fn setResource(a: *Analysis, r: u32, to: ResourceState) Allocator.Error!void {
        return a.setResourceIn(&a.s, r, to);
    }

    /// The cell that is the part `part` of `c`, made now if no code named
    /// it before.
    fn child(a: *Analysis, c: Cell, part: []const u8, deinit: ?Key) Allocator.Error!Cell {
        if (a.childIf(c, part)) |found| {
            const known = &a.flow.cells.items[found].deinit;
            known.* = known.* orelse deinit;
            return found;
        }
        const cells = &a.flow.cells;
        const name = if (std.mem.eql(u8, part, "*")) a.info(c).name else try std.fmt.allocPrint(a.solver.arena, "{s}.{s}", .{ a.info(c).name, part });
        try cells.append(a.solver.arena, .{ .name = name, .parent = c, .part = part, .deinit = deinit });
        a.grew = true;
        const new: Cell = @intCast(cells.items.len - 1);
        try a.link(new);
        return new;
    }

    /// Notes that `c` is a part of its parent.
    fn link(a: *Analysis, c: Cell) Allocator.Error!void {
        while (a.kids.items.len <= c) try a.kids.append(a.arena, .empty);
        const parent = a.info(c).parent orelse return;
        try a.kids.items[parent].append(a.arena, c);
        try a.nested.append(a.arena, c);
    }

    /// `c` and the parts of it, each after what it is a part of.
    fn partsOf(a: *Analysis, c: Cell) Allocator.Error![]const Cell {
        var out: std.ArrayList(Cell) = .empty;
        try out.append(a.arena, c);
        var i: usize = 0;
        while (i < out.items.len) : (i += 1) try out.appendSlice(a.arena, a.kids.items[out.items[i]].items);
        return out.items;
    }

    /// `partsOf`, without what is behind a pointer.
    fn ownParts(a: *Analysis, c: Cell) Allocator.Error![]const Cell {
        var out: std.ArrayList(Cell) = .empty;
        for (try a.partsOf(c)) |part| {
            if (part == c or !a.behind(part)) try out.append(a.arena, part);
        }
        return out.items;
    }

    fn childIf(a: *Analysis, c: Cell, part: []const u8) ?Cell {
        for (a.kids.items[c].items) |kid| if (std.mem.eql(u8, a.info(kid).part, part)) return kid;
        return null;
    }

    fn base(a: *Analysis, c: Cell) Cell {
        var at = c;
        while (a.info(at).parent) |parent| at = parent;
        return at;
    }

    /// Whether one of `x` and `y` is a part of the other.
    fn touches(a: *Analysis, x: Cell, y: Cell) bool {
        return a.within(x, y) or a.within(y, x);
    }

    /// Whether code that reads `place` may follow a pointer in `c`, which it
    /// does if `c` leads to the place. A field that no cell stands for holds
    /// none, but an element may.
    fn readBy(a: *Analysis, place: Place, c: Cell) bool {
        var at = place.cell;
        var follows = false;
        while (at != c) {
            if (std.mem.eql(u8, a.info(at).part, "*")) follows = true;
            at = a.info(at).parent orelse break;
        } else if (follows) return true;
        const none = !place.deref and place.path.len > 0 and !std.mem.eql(u8, place.path[0], "[]");
        return !none and a.touches(place.cell, c);
    }

    /// Whether `c` is `of` or a part of it.
    fn within(a: *Analysis, c: Cell, of: Cell) bool {
        var at = c;
        while (at != of) at = a.info(at).parent orelse return false;
        return true;
    }

    /// Whether `c` is reached through a pointer, so that it is no part of
    /// this function's own variables.
    fn behind(a: *Analysis, c: Cell) bool {
        var at = c;
        while (a.info(at).parent) |parent| : (at = parent) {
            if (std.mem.eql(u8, a.info(at).part, "*")) return true;
        }
        return false;
    }

    // Loans.

    fn loanOf(a: *Analysis, event: *const Event, region: bool) Allocator.Error!u32 {
        return a.loanFor(event, region, 0);
    }

    /// The loan number `n` of `event`.
    fn loanFor(a: *Analysis, event: *const Event, region: bool, n: usize) Allocator.Error!u32 {
        const entry = try a.loan_of.getOrPut(a.arena, .{ event, region, n });
        if (!entry.found_existing) {
            entry.value_ptr.* = @intCast(a.loans.items.len);
            try a.loans.append(a.arena, .{ .at = event.at, .region = region });
        }
        return entry.value_ptr.*;
    }

    fn addTarget(a: *Analysis, loan: u32, target: Target) Allocator.Error!void {
        const targets = &a.loans.items[loan].targets;
        for (targets.items) |t| if (std.meta.eql(t.root, target.root) and t.far == target.far and t.variant == target.variant and samePath(t.path, target.path)) return;
        if (targets.items.len < 32) try targets.append(a.arena, target);
    }

    fn extended(a: *Analysis, targets: []const Target, path: Path) Allocator.Error![]const Target {
        if (path.len == 0) return targets;
        const out = try a.arena.dupe(Target, targets);
        for (out) |*t| {
            t.path = try std.mem.concat(a.arena, []const u8, &.{ t.path, path });
            t.variant = null;
        }
        return out;
    }

    /// What the cell `c` itself is stored in.
    fn storage(a: *Analysis, c: Cell) Allocator.Error![]const Target {
        const i = a.info(c);
        const parent = i.parent orelse return a.arena.dupe(Target, &.{.{ .root = .{ .storage = c }, .path = &.{} }});
        if (std.mem.eql(u8, i.part, "*")) return a.content(parent);
        return a.extended(try a.storage(parent), try a.arena.dupe([]const u8, &.{i.part}));
    }

    /// What the cell `c`, a pointer or a slice, points at, but for what an
    /// arena made, where only the end of the arena counts.
    fn content(a: *Analysis, c: Cell) Allocator.Error![]const Target {
        var out: std.ArrayList(Target) = .empty;
        const s = try a.cell(c);
        for (s.own) |r| try out.append(a.arena, .{ .root = .{ .resource = r }, .path = &.{} });
        for (s.loans) |l| if (!a.loans.items[l].region) try out.appendSlice(a.arena, a.pointees(l));
        if (out.items.len > 0) return out.items;
        for (s.loans) |l| if (a.loans.items[l].alias) try out.append(a.arena, .{ .root = .{ .content = a.loans.items[l].source }, .path = &.{} });
        if (out.items.len == 0) try out.append(a.arena, .{ .root = .{ .content = c }, .path = &.{} });
        return out.items;
    }

    /// What of the content of `c` goes with it: neither the state of the
    /// allocator that made it, nor what a value of a library type only may
    /// point at. Provisional name.
    fn goesWith(a: *Analysis, c: Cell) Allocator.Error![]const Target {
        var out: std.ArrayList(Target) = .empty;
        const s = try a.cell(c);
        const kept = for (s.loans) |l| {
            const loan = a.loans.items[l];
            if (loan.handled or loan.maybe and a.info(c).library) break true;
        } else false;
        if (!kept) return a.content(c);
        for (s.own) |r| try out.append(a.arena, .{ .root = .{ .resource = r }, .path = &.{} });
        for (s.loans) |l| {
            const loan = a.loans.items[l];
            if (!loan.region and !loan.handled and !(loan.maybe and a.info(c).library)) try out.appendSlice(a.arena, a.pointees(l));
        }
        return out.items;
    }

    /// What a value with the loan `l` points at because of it.
    fn pointees(a: *Analysis, l: u32) []const Target {
        const loan = a.loans.items[l];
        return if (loan.alias) &.{} else loan.targets.items;
    }

    fn targetsOf(a: *Analysis, place: Place) Allocator.Error![]const Target {
        if (place.far) return a.beyond(place.cell);
        return a.extended(if (place.deref) try a.content(place.cell) else try a.storage(place.cell), place.path);
    }

    /// What the values in the memory that `c` leads to may point at.
    fn beyond(a: *Analysis, c: Cell) Allocator.Error![]const Target {
        var out: std.ArrayList(Target) = .empty;
        try out.appendSlice(a.arena, try a.farther(c));
        for ((try a.cell(c)).holds) |l| try out.appendSlice(a.arena, a.pointees(l));
        return out.items;
    }

    /// Something that the values which `c` points at point at.
    fn farther(a: *Analysis, c: Cell) Allocator.Error![]const Target {
        const out = try a.arena.dupe(Target, try a.content(c));
        for (out) |*t| t.* = .{ .root = t.root, .path = &.{}, .far = true };
        return out;
    }

    /// Adds to `out` the memory of a parameter that `targets` are, if they
    /// are one's, for the part `holder` of the result.
    fn record(a: *Analysis, out: *std.ArrayList(Memory), targets: []const Target, how: struct { region: bool = false, maybe: bool = false }, holder: Path) Allocator.Error!void {
        for (targets) |t| {
            if (t.root != .resource) continue;
            const known = a.resources.items[t.root.resource];
            try a.addMemory(out, .{ .param = known.param orelse continue, .path = known.path, .inner = t.path, .far = t.far, .region = how.region, .maybe = how.maybe, .holder = holder, .variant = t.variant });
        }
    }

    /// Notes that this function makes `change` to `targets`, where they are
    /// memory of a parameter.
    fn noteChange(a: *Analysis, targets: []const Target, change: Change) Allocator.Error!void {
        for (targets) |t| {
            if (t.root != .resource) continue;
            const known = a.resources.items[t.root.resource];
            const element = a.info(known.cell).slice or hasName(t.path, "[]");
            try a.addMemory(&a.changes, .{
                .param = known.param orelse continue,
                .path = known.path,
                .inner = t.path,
                .far = t.far,
                .deep = change.deep,
                .inside = change.inside,
                .payload = change.payload,
                .harm = if (change.harm == .written and element) .shuffled else change.harm,
            });
        }
    }

    fn addMemory(a: *Analysis, out: *std.ArrayList(Memory), m: Memory) Allocator.Error!void {
        const arena = a.solver.state_arena;
        for (out.items) |known| if (known.covers(m)) return;
        var i: usize = 0;
        while (i < out.items.len) {
            if (m.covers(out.items[i])) _ = out.swapRemove(i) else i += 1;
        }
        var new = m;
        new.path = try copyPath(arena, m.path);
        new.inner = try copyPath(arena, m.inner);
        new.holder = try copyPath(arena, m.holder);
        try out.append(arena, new);
    }

    /// The callee may change the memory `m` of the argument `arg`, and fills
    /// it if `fills`.
    fn mayChange(a: *Analysis, arg: Arg, m: Memory, fills: bool) Allocator.Error!void {
        const by = arg.cell orelse arg.value orelse return;
        var c = by;
        var rest = m.path;
        if (arg.address and rest.len > 0) rest = rest[1..];
        while (rest.len > 0) : (rest = rest[1..]) c = a.childIf(c, rest[0]) orelse break;
        if (rest.len == 0) {
            var change: Change = .of(m);
            change.fills = fills and !arg.partial;
            return a.invalidate(try a.memoryOf(arg, m), change, by, null);
        }
        // Nothing here names it, so nothing here borrows from it, but the
        // caller may.
        const pointer = std.mem.eql(u8, rest[0], "*");
        for (if (pointer) try a.content(c) else try a.storage(c)) |t| {
            if (t.root != .resource or t.far) continue;
            const known = a.resources.items[t.root.resource];
            const path = try std.mem.concat(a.arena, []const u8, &.{ known.path, &.{"*"}, t.path, if (pointer) rest[1..] else rest });
            if (path.len > max_depth) continue;
            try a.addMemory(&a.changes, .{ .param = known.param orelse continue, .path = path, .inner = m.inner, .deep = m.deep, .harm = m.harm, .inside = m.inside, .payload = m.payload });
        }
    }

    /// The memory `m` of the argument `arg` for the callee.
    fn memoryOf(a: *Analysis, arg: Arg, m: Memory) Allocator.Error![]const Target {
        const part = if (m.path.len > 0) try a.argumentPart(arg, m.path) orelse return &.{} else arg.value orelse arg.cell orelse return &.{};
        if (m.far) return a.farther(part);
        const targets = if (m.path.len > 0)
            try a.content(part)
        else if (arg.address and arg.cell != null)
            try a.storage(arg.cell.?)
        else
            try a.content(part);
        const out = try a.extended(targets, m.inner);
        if (m.variant) |v| for (try a.arena.dupe(Target, out), 0..) |t, i| {
            @constCast(out)[i].variant = t.path.len - m.inner.len + v;
        };
        return out;
    }

    /// `targets`, and what the cells stored in them point at or are. If they
    /// are a value that a callee ends, that is only what the callee frees,
    /// or `perhaps` does.
    fn deepened(a: *Analysis, targets: []const Target) Allocator.Error!struct { sure: []const Target, perhaps: []const Target } {
        var sure: std.ArrayList(Target) = .empty;
        var perhaps: std.ArrayList(Target) = .empty;
        try sure.appendSlice(a.arena, targets);
        var inside: std.ArrayList(Cell) = .empty;
        for (targets) |t| if (t.root == .storage) try inside.append(a.arena, t.root.storage);
        // A field is only where what it is a field of is, which comes first.
        const near = try a.arena.alloc(bool, a.flow.cells.items.len);
        for (near, 0..) |*n, c| n.* = a.info(@intCast(c)).parent == null;
        for (a.nested.items) |c| {
            const i = a.info(c);
            const field = !std.mem.eql(u8, i.part, "*");
            near[c] = (!field or near[i.parent.?]) and meets(try a.storage(c), targets);
            if (near[c]) try inside.append(a.arena, c);
        }
        for (inside.items) |c| {
            const out = if (a.ending != null and c != a.ending.?.of) out: {
                break :out if (try a.endsIn(c) orelse continue) &sure else &perhaps;
            } else &sure;
            for ((try a.cell(c)).own) |r| try out.append(a.arena, .{ .root = .{ .resource = r }, .path = &.{} });
            try out.append(a.arena, .{ .root = .{ .content = c }, .path = &.{} });
        }
        return .{ .sure = sure.items, .perhaps = perhaps.items };
    }

    // Messages.

    fn report(a: *Analysis, comptime format: []const u8, args: anytype) Allocator.Error!bool {
        const list = a.messages orelse return false;
        const text = try std.fmt.allocPrint(a.solver.arena, format, args);
        for (list.items) |m| if (m.kind == .@"error" and m.offset == a.at and std.mem.eql(u8, m.text, text)) return false;
        try list.append(a.solver.arena, .{ .kind = .@"error", .offset = a.at, .text = text });
        return true;
    }

    fn note(a: *Analysis, at: usize, comptime format: []const u8, args: anytype) Allocator.Error!void {
        const text = try std.fmt.allocPrint(a.solver.arena, format, args);
        try a.messages.?.append(a.solver.arena, .{ .kind = .note, .offset = at, .text = text });
    }

    // Uses.

    /// Reports a use of the cell `c` after what it is, or is a part of, was
    /// used up: by `how` if that would use it up again. Returns whether it
    /// was.
    fn use(a: *Analysis, c: Cell, how: ?How) Allocator.Error!bool {
        return a.useOf(c, how, false);
    }

    /// `use`, of something that holds no memory if `flat`.
    fn useOf(a: *Analysis, c: Cell, how: ?How, flat: bool) Allocator.Error!bool {
        var at: ?Cell = c;
        while (at) |i| : (at = a.info(i).parent) {
            const s = try a.cell(i);
            var died = false;
            var maybe = false;
            const spent: Spent = s.spent orelse for (s.own) |r| {
                const state = a.resource(r);
                const own = a.held.get(i) == r;
                if (state.flags.contains(.gone) or state.flags.contains(if (own) .done else .replaced)) {
                    break state.spent.?;
                }
            } else for (s.loans) |l| {
                if (!has(a.s.dead, l)) continue;
                died = true;
                maybe = a.loans.items[l].maybe;
                break a.s.died.?;
            } else continue;
            if (spent.frees) |frees| if (i != c) {
                const part = try a.partPath(c, i);
                for (frees) |path| {
                    if (overlap(pastPointer(path), part)) break;
                } else continue;
            };
            maybe = maybe or spent.maybe;
            // What got the value has the same one, and where that fails, it
            // may be gone already.
            if (spent.how == .stored and (how == null or a.failing and how.?.isFree())) continue;
            if (flat) if (spent.leaves) |leaves| {
                if (leaves) continue;
            } else {
                maybe = true;
            };
            if (a.messages != null and (try a.told.getOrPut(a.arena, .{ a.block, spent.at })).found_existing) return true;
            const name = a.info(c).name;
            const twice = if (how) |h| h.isFree() and spent.how.isFree() else false;
            const kind = if (twice) "double free" else if (spent.how.isFree()) "use after free" else "use after move";
            if (try a.report("{s}: '{s}' {s} already {s}", .{ kind, name, if (maybe) "may be" else "is", spent.how.text() })) {
                a.messages.?.items[a.messages.?.items.len - 1].doubt = maybe;
                if (spent.into.len > 0)
                    try a.note(spent.at, "'{s}' is {s} into '{s}' here", .{ a.info(i).name, spent.how.text(), spent.into })
                else
                    try a.note(spent.at, "'{s}' is {s} {s}", .{ if (died) a.died_name else a.info(i).name, spent.how.text(), if (spent.how == .passed) "by this call" else "here" });
            }
            return true;
        }
        return false;
    }

    /// Uses up the resource that the cell `c` is.
    fn take(a: *Analysis, c: Cell, how: How) Allocator.Error!void {
        return a.takeBy(c, how, null, .{});
    }

    /// Uses up the resource that the cell `c` is, by a callee that does
    /// `does` to it, if that is known, and uses it as `used` says.
    fn takeBy(a: *Analysis, c: Cell, how: How, does: ?[]const Memory, used: Use) Allocator.Error!void {
        if (try a.use(c, how)) {
            // Freed twice on some paths, it is freed on all of them.
            if (how.isFree()) for ((try a.cell(c)).own) |r| {
                var old = a.resource(r);
                if (!old.flags.contains(.gone)) continue;
                old.flags = .initOne(.gone);
                try a.setResource(r, old);
            };
            return;
        }
        const maybe = used.some.len > 0;
        const leaves: ?bool = if (how != .deinitialized) false else if (does) |changes| for (changes) |m| {
            if (m.path.len > 0 or m.inner.len > 0 or m.inside) continue;
            if (m.harm == .ended or m.harm == .written) break false;
            if (m.harm == .unsure) break null;
        } else true else if (a.info(c).library) false else null;
        a.partly = maybe or used.kept.len > 0;
        defer a.partly = false;
        a.ending = if (does) |changes| .{ .of = c, .changes = changes, .use = used } else null;
        defer a.ending = null;
        const targets = try std.mem.concat(a.arena, Target, &.{ if (how.isFree()) try a.goesWith(c) else try a.content(c), if (how == .deinitialized) try a.storage(c) else &.{} });
        try a.invalidate(targets, .{ .deep = how == .deinitialized }, c, how);
        const frees = if (does != null and leaves == true) try std.mem.concat(a.arena, Path, &.{ used.ok, used.err }) else null;
        try a.spend(c, .{ .at = a.at, .how = how, .leaves = leaves, .maybe = maybe, .frees = frees });
    }

    /// What used `c` up.
    fn spentOf(a: *Analysis, c: Cell) Allocator.Error!?Spent {
        const s = try a.cell(c);
        if (s.spent) |spent| return spent;
        return for (s.own) |r| {
            if (a.resource(r).spent) |spent| break spent;
        } else null;
    }

    fn spend(a: *Analysis, c: Cell, spent: Spent) Allocator.Error!void {
        var s = try a.cell(c);
        for (s.own) |r| {
            const old = a.resource(r);
            var flags: Flags = .initOne(.gone);
            if (s.weak and old.flags.contains(.live)) flags.insert(.live) else a.s.doubted = try without(a.arena, a.s.doubted, r);
            try a.setResource(r, .{ .flags = flags, .spent = spent });
        }
        if (s.own.len == 0) {
            s.spent = spent;
            try a.setCell(c, s);
        }
        try a.spendParts(c, spent);
    }

    /// What the value `c` with a `deinit` owns goes with it.
    fn spendParts(a: *Analysis, c: Cell, spent: Spent) Allocator.Error!void {
        for (try a.partsOf(c)) |part| {
            if (part == c or !try a.ownedField(part)) continue;
            for ((try a.cell(part)).own) |r| {
                if (a.resource(r).flags.contains(.live)) try a.setResource(r, .{ .flags = .initOne(.gone), .spent = spent });
            }
        }
    }

    /// Whether the `deinit` of a type that the cell `c` is a field of uses
    /// the field up.
    fn ownedField(a: *Analysis, c: Cell) Allocator.Error!bool {
        var path: std.ArrayList([]const u8) = .empty;
        var at = c;
        while (a.info(at).parent) |parent| : (at = parent) {
            const i = a.info(at);
            if (std.mem.eql(u8, i.part, "*")) return false;
            try path.insert(a.arena, 0, i.part);
            const does = a.solver.summaryOf(i.deinit orelse continue) orelse continue;
            if (does.uses.len == 0) continue;
            for (does.uses[0].ok) |used| {
                const of = if (used.len > 0 and std.mem.eql(u8, used[0], "*")) used[1..] else used;
                if (samePath(of, path.items)) return true;
            }
        }
        return false;
    }

    /// Something may keep the resource `r`: it is up to that to use it up,
    /// for certain if `owned`.
    fn keep(a: *Analysis, r: u32, owned: bool) Allocator.Error!void {
        var state = a.resource(r);
        if (state.flags.contains(.gone)) return;
        if (owned) {
            state = .{ .flags = .initOne(.gone), .spent = .{ .at = a.at, .how = .stored } };
        } else {
            if (!state.flags.contains(.lent)) state.before = state.flags;
            state.flags.remove(.live);
            state.flags.remove(.idle);
            state.flags.remove(.held);
            state.flags.insert(.lent);
        }
        try a.setResource(r, state);
    }

    /// Something that zct cannot read may keep or free what `c` is.
    fn lose(a: *Analysis, c: Cell) Allocator.Error!void {
        for (try a.ownParts(c)) |part| for ((try a.cell(part)).own) |r| {
            if (a.resources.items[r].param) |p| if (!hasName(a.resources.items[r].path, "*")) {
                a.lost_params |= @as(u64, 1) << @intCast(@min(p, 63));
            };
            try a.keep(r, false);
        };
    }

    /// `lose`, for the value `value` of the argument `arg`. Who gets the
    /// address of a field that is a struct, such as the node of a list,
    /// finds what the field is in with `@fieldParentPtr`. Provisional name.
    fn loseAt(a: *Analysis, arg: Arg, value: Cell) Allocator.Error!void {
        try a.lose(value);
        const field = arg.cell orelse return;
        if (!arg.address or a.info(field).parent == null) return;
        for (try a.storage(field)) |t| if (t.root == .resource and t.path.len > 0) try a.keep(t.root.resource, false);
    }

    /// Reports each loan on `places` that `change` ends and that something
    /// still uses after this event, which uses them up as `how` says, or
    /// changes them. A loan on an arena ends without an error until
    /// something uses it. `by` is the cell that the code goes through.
    fn invalidate(a: *Analysis, places: []const Target, made: Change, by: Cell, how: ?How) Allocator.Error!void {
        // A `deinit` that frees some parts only where a flag says so may
        // leave what the parts moved to alone, and a change to one item of a
        // container the other items.
        const maybe = how != null and a.partly or try a.uncertain(by) or try a.itemOf(by);
        var change = made;
        if (maybe and @backingInt(change.harm) > @backingInt(Harm.unsure)) change.harm = .unsure;
        try a.noteChange(places, change);
        if (!a.borrowing) return;
        // Most changes meet no loan that needs them.
        var targets: ?[]const Target = if (change.deep or change.inside) null else places;
        var perhaps: []const Target = &.{};
        // What leads to `by` is no other name of it.
        var mine = (try a.cell(by)).loans;
        if (a.pointer) |x| mine = try unite(a.arena, mine, (try a.cell(x)).loans);
        var above = by;
        while (a.info(above).parent) |parent| : (above = parent) mine = try unite(a.arena, mine, (try a.cell(parent)).loans);
        for (a.s.cells.keys(), a.s.cells.values()) |c, s| {
            if (s.loans.len == 0 and s.holds.len == 0) continue;
            if (a.base(c) == a.base(by)) continue;
            // A list may hold what is freed through its elements, or before
            // the list itself, so only the resource's own name counts.
            const held = if (how != null and how.?.isFree() and (try a.cell(by)).own.len > 0) try unite(a.arena, s.loans, s.holds) else s.loans;
            for (held) |l| {
                if (has(mine, l)) continue;
                const loan = a.loans.items[l];
                const hit: Hit = if (loan.alias) hit: {
                    if (!change.deep and !change.inside or @backingInt(change.harm) < @backingInt(Harm.unsure)) continue;
                    if (a.ending != null) if (try a.endsIn(loan.source)) |sure| {
                        if (!sure) break :hit .{ .on = partOf(loan.targets.items, places) orelse continue, .doubt = true };
                    } else continue;
                    break :hit .{ .on = partOf(loan.targets.items, places) orelse continue, .doubt = change.harm == .unsure };
                } else hit: {
                    const all = targets orelse all: {
                        const deepened_ = try a.deepened(places);
                        perhaps = deepened_.perhaps;
                        break :all if (change.inside) deepened_.sure[places.len..] else deepened_.sure;
                    };
                    targets = all;
                    if (how != null) {
                        if (meeting(loan.targets.items, all, how == .deinitialized and !a.shallow)) |on| break :hit .{ .on = on, .doubt = false };
                        break :hit .{ .on = meeting(loan.targets.items, perhaps, true) orelse continue, .doubt = true };
                    }
                    break :hit hitting(loan, all, change) orelse continue;
                };
                if (loan.region) {
                    // What an arena made stays where it is if the arena moves.
                    if (how == null or how == .moved) continue;
                    a.s.dead = try unite(a.arena, a.s.dead, try single(a.arena, l));
                    a.s.died = .{ .at = a.at, .how = how.?, .into = "" };
                    a.died_name = a.info(by).name;
                    continue;
                }
                if (a.messages == null) continue;
                if (a.conflicts.contains(.{ a.at, l })) continue;
                const later = try a.laterUse(c) orelse continue;
                if (later.ending and !has(s.loans, l) or later.freeing and c != a.base(c)) continue;
                const owner = a.rootName(hit.on.root);
                const unsure = maybe or later.hidden and how != null;
                const verb = if (hit.doubt) "may change" else "changes";
                const still = if (loan.maybe or (unsure or hit.doubt) and how != null) "may still borrow" else "still borrows";
                const reported = if (how) |h|
                    try a.report("'{s}' is {s} while '{s}' {s} from it", .{ owner, h.text(), a.info(c).name, still })
                else if (std.mem.startsWith(u8, owner, a.info(by).name))
                    try a.report("'{s}' {s} while '{s}' {s} from it", .{ a.info(by).name, verb, a.info(c).name, still })
                else
                    try a.report("'{s}' {s} through '{s}' while '{s}' {s} from it", .{ owner, verb, a.info(by).name, a.info(c).name, still });
                try a.conflicts.put(a.arena, .{ a.at, l }, {});
                if (!reported) continue;
                const last = &a.messages.?.items[a.messages.?.items.len - 1];
                last.conflict = how == null;
                last.doubt = hit.doubt or loan.maybe or unsure;
                try a.noteLoan(loan, c, later);
            }
        }
    }

    /// Whether the callee that ends a value now frees what the field `c` of
    /// that points at: true if it does, false if zct cannot tell, as it only
    /// frees something else, and null if it frees nothing.
    fn endsIn(a: *Analysis, c: Cell) Allocator.Error!?bool {
        const ending = a.ending.?;
        if (!a.within(c, ending.of)) return true;
        if (ending.use.arena) return true;
        const field = try a.partPath(c, ending.of);
        var some: ?bool = null;
        for (ending.use.ok) |path| {
            const freed_ = pastPointer(path);
            if (freed_.len == 0) continue;
            if (samePath(freed_, field[0..@min(field.len, freed_.len)])) return true;
            some = false;
        }
        for (ending.changes) |m| {
            if (@backingInt(m.harm) < @backingInt(Harm.unsure)) continue;
            some = false;
            const place = if (m.path.len == 0) m.inner else try std.mem.concat(a.arena, []const u8, &.{ pastPointer(m.path), &.{"*"}, m.inner });
            const pointee = try std.mem.concat(a.arena, []const u8, &.{ field, &.{"*"} });
            if (place.len > pointee.len or !samePath(place, pointee[0..place.len])) continue;
            if (m.deep or m.inside or m.far or place.len == pointee.len) return true;
        }
        return some;
    }

    /// What of a loan a change ends, or only may end if `doubt`.
    const Hit = struct { on: Target, doubt: bool };

    /// What of `loan` the change `change` to `places` ends (design D1 of
    /// `quiet-ownership`). Provisional name.
    fn hitting(loan: Loan, places: []const Target, change: Change) ?Hit {
        if (loan.iterates == .fixed) return null;
        var doubt: ?Hit = null;
        for (loan.targets.items) |t| for (places) |place| {
            if (t.far or place.far or !std.meta.eql(t.root, place.root)) continue;
            const elements = change.harm == .shuffled and place.path.len > 0 and std.mem.eql(u8, place.path[place.path.len - 1], "[]");
            const path = place.path[0 .. place.path.len - @intFromBool(elements)];
            // What the change is a part of stays where it is.
            if (path.len > t.path.len or !samePath(path, t.path[0..path.len])) continue;
            // It may be another variant now, or `null`.
            const variant = if (t.variant) |v| path.len <= v else false;
            const sure = switch (change.harm) {
                .written => if (variant) true else continue,
                .shuffled => variant or (loan.filled and change.fills),
                .unsure => if (change.payload and !variant) continue else false,
                .removed => loan.iterates == .no,
                .ended => true,
            };
            if (sure) return .{ .on = t, .doubt = false };
            doubt = .{ .on = t, .doubt = true };
        };
        return doubt;
    }

    fn noteLoan(a: *Analysis, loan: Loan, holder: Cell, later: Later) Allocator.Error!void {
        try a.note(loan.at, "borrowed here", .{});
        if (!later.leaving) try a.note(later.at, "'{s}' is used later here", .{a.info(a.base(holder)).name});
    }

    fn rootName(a: *Analysis, root: Root) []const u8 {
        return switch (root) {
            .storage, .content => |c| a.info(c).name,
            .resource => |r| a.resources.items[r].name,
        };
    }

    /// Where code uses `c`, or something it is a part of, after this event,
    /// before it gets another value.
    fn laterUse(a: *Analysis, c: Cell) Allocator.Error!?Later {
        const blocks = a.flow.blocks;
        const seen = try a.arena.alloc(bool, blocks.len);
        @memset(seen, false);
        var stack: std.ArrayList(u32) = .empty;
        if (try a.usedIn(blocks[a.block].events.items[a.index + 1 ..], c)) |found| switch (found) {
            .use => |later| return later,
            .kill => return null,
        };
        try stack.appendSlice(a.arena, blocks[a.block].next.items);
        while (stack.pop()) |b| {
            if (seen[b]) continue;
            seen[b] = true;
            if (try a.usedIn(blocks[b].events.items, c)) |found| switch (found) {
                .use => |later| return later,
                .kill => continue,
            };
            try stack.appendSlice(a.arena, blocks[b].next.items);
        }
        return null;
    }

    /// Whether `pointer` is one that leads to `c`, so that code that only
    /// hands it on may not look at `c`.
    fn onlyLeads(a: *Analysis, pointer: Cell, c: Cell) bool {
        return pointer != c and a.within(c, pointer) and a.behind(c) and !a.behind(pointer);
    }

    fn usedIn(a: *Analysis, events: []const Event, c: Cell) Allocator.Error!?union(enum) { use: Later, kill } {
        for (events) |event| {
            var hidden = false;
            const used, const killed = switch (event.op) {
                .plain => |to| .{ false, a.within(c, to) },
                .end => |e| .{ false, a.within(c, e.cell) },
                .fresh => |f| .{ false, a.within(c, f.to) },
                .build => .{ false, false },
                .load => |l| used: {
                    hidden = !l.from.deref and l.from.path.len == 0 and a.onlyLeads(l.from.cell, c);
                    break :used .{ a.readBy(l.from, c), a.within(c, l.to) };
                },
                .join => |j| .{ a.touches(j.from, c), false },
                .borrow => |b| .{ a.readBy(b.of, c), a.within(c, b.to) },
                .read => |place| used: {
                    hidden = !place.deref and place.path.len == 0 and a.onlyLeads(place.cell, c);
                    break :used .{ a.readBy(place, c), false };
                },
                .write => |w| .{ w.place.deref and a.touches(w.place.cell, c), false },
                .spoil => .{ false, false },
                .assign => |x| .{ a.touches(x.from, c), a.within(c, x.to) },
                .store => |x| .{ a.touches(x.from, c), false },
                .take => |t| .{ a.touches(t.of, c), false },
                .lose, .doubt, .absent, .present, .only, .existing => .{ false, false },
                .call => |made| used: {
                    for (made.args) |arg| {
                        for ([_]?Cell{ arg.cell, arg.value }) |x| if (x) |y| if (a.touches(y, c)) {
                            hidden = a.onlyLeads(y, c);
                            break :used .{ true, false };
                        };
                    }
                    break :used .{ false, if (made.to) |to| a.within(c, to) else false };
                },
                // What a parameter leads to outlives the function.
                .leave => |l| .{ if (l.value) |v| a.touches(v, c) or a.info(a.base(c)).param != null else a.info(a.base(c)).param != null, false },
            };
            if (used) return .{ .use = .{ .at = event.at, .leaving = event.op == .leave, .ending = event.op == .take or (event.op == .call and event.op.call.ends != null), .freeing = event.op == .take and (event.op.take.how == .freed or event.op.take.how == .destroyed), .hidden = hidden } };
            if (killed) return .kill;
        }
        return null;
    }

    // Events.

    fn step(a: *Analysis, event: *const Event) Allocator.Error!void {
        switch (event.op) {
            .plain => |c| {
                try a.invalidate(try a.storage(c), .{ .harm = .written }, c, null);
                try a.forget(c);
                if (a.behind(c)) return a.replace(c, .{});
                try a.lost(c, .assignment);
                try a.clear(c);
            },
            .end => |e| {
                try a.lost(e.cell, e.exit);
                if (a.borrowing) try a.outlived(e.cell);
                try a.clear(e.cell);
            },
            .fresh => |f| try a.reset(f.to, try a.madeBy(event, f.kind, f.source, f.text)),
            .build => |f| {
                // It owns what its fields do.
                var live: Set = &.{};
                for (try a.ownParts(f.to)) |part| {
                    if (part == f.to) continue;
                    const owned = try a.ownedField(part);
                    for ((try a.cell(part)).own) |r| {
                        if (a.resource(r).flags.contains(.live) and (owned or try a.sharedIn(part, f.to, r))) live = try unite(a.arena, live, try single(a.arena, r));
                    }
                }
                const made = try a.newResource(event, 0, .value, f.text, if (live.len > 0) .live else .idle);
                if (live.len > 0) try a.setResource(made[0], .{ .flags = .initOne(.live), .parts = live });
                var s = try a.cell(f.to);
                s.own = made;
                try a.setCell(f.to, s);
            },
            .load => |l| {
                _ = try a.useOf(l.from.cell, null, l.handle and !l.from.deref);
                if (l.from.deref or l.from.path.len > 0) {
                    // What a value in memory points at.
                    const loan = try a.loanOf(event, false);
                    a.loans.items[loan].maybe = try a.uncertain(l.from.cell);
                    for (try a.farther(l.from.cell)) |t| try a.addTarget(loan, t);
                    const holds = (try a.cell(l.from.cell)).holds;
                    a.borrowing = true;
                    const loans = try unite(a.arena, holds, try single(a.arena, loan));
                    try a.reset(l.to, .{ .loans = if (l.handle) try a.regions(try unite(a.arena, loans, (try a.cell(l.from.cell)).loans)) else loans, .holds = holds });
                } else if (l.handle and a.info(l.from.cell).parent != null) {
                    try a.reset(l.to, .{ .loans = try a.regions((try a.cell(l.from.cell)).loans) });
                } else {
                    try a.copy(l.to, l.from.cell);
                    try a.named(event, l.to, l.from.cell);
                }
            },
            .join => |j| {
                const from = try a.cell(j.from);
                var to = try a.cell(j.to);
                to.weak = to.weak or from.weak or (to.own.len > 0 and from.own.len > 0);
                to.own = try unite(a.arena, to.own, from.own);
                to.loans = try unite(a.arena, to.loans, from.loans);
                to.holds = try unite(a.arena, to.holds, from.holds);
                try a.setCell(j.to, to);
            },
            .borrow => |b| {
                _ = try a.use(b.of.cell, null);
                const loan = try a.loanOf(event, b.region);
                a.loans.items[loan].maybe = b.maybe or try a.uncertain(b.of.cell);
                a.loans.items[loan].advances = b.advances;
                a.loans.items[loan].exact = !b.region;
                const targets = if (b.region) try a.content(b.of.cell) else try a.targetsOf(b.of);
                for (targets) |t| {
                    var place = t;
                    if (b.above) |n| place.variant = if (n <= t.path.len) t.path.len - n else null;
                    try a.addTarget(loan, place);
                }
                // What the cell points at does not end with the pointers
                // that lead to the cell, unless an arena holds it all.
                const leading_ = try a.leading(b.of.cell);
                const parent = if (b.of.deref) try unite(a.arena, (try a.cell(b.of.cell)).loans, try a.regions(leading_)) else leading_;
                a.s.dead = try without(a.arena, a.s.dead, loan);
                a.borrowing = true;
                try a.reset(b.to, .{ .loans = try unite(a.arena, parent, try single(a.arena, loan)) });
                if (!b.passed) try a.touch(b.of.cell);
            },
            .read => |place| _ = try a.useOf(place.cell, null, !place.deref),
            .write => |w| {
                if (w.place.deref and try a.use(w.place.cell, null)) return;
                try a.invalidate(try a.targetsOf(w.place), .{ .harm = w.harm }, w.place.cell, null);
            },
            .spoil => |x| try a.invalidate(try a.targetsOf(x.of), .{ .harm = x.harm, .inside = x.inside }, x.of.cell, null),
            .assign => |x| try a.assign(event, x.to, x.from, x.origin, x.leaf),
            .store => |x| {
                if (!x.leaf) try a.acyclic(x.from, try a.content(x.to), a.info(x.to).name);
                const loans = try a.stored(event, x.from, try a.content(x.to), false);
                var to = try a.cell(x.to);
                to.holds = try unite(a.arena, to.holds, loans);
                try a.setCell(x.to, to);
            },
            .take => |t| try a.take(t.of, t.how),
            .lose => |c| try a.lose(c),
            .doubt => |c| for (try a.ownParts(c)) |part| {
                a.s.doubted = try unite(a.arena, a.s.doubted, (try a.cell(part)).own);
            },
            .absent => |c| try a.isAbsent(c),
            .only => |o| for (try a.arena.dupe(Cell, a.kids.items[o.cell].items)) |kid| {
                const part = a.info(kid).part;
                if (std.mem.eql(u8, part, "*")) continue;
                const listed = for (o.parts) |name| {
                    if (std.mem.eql(u8, name, part)) break true;
                } else false;
                if (listed == o.others) try a.isAbsent(kid);
            },
            .existing => |c| if ((try a.cell(c)).fails) |made| try a.unkeep(made, c),
            .present => |c| {
                const s = try a.cell(c);
                if (s.own.len != 1 or s.weak) return;
                var state = a.resource(s.own[0]);
                state.flags.remove(.absent);
                if (state.flags.count() > 0) try a.setResource(s.own[0], state);
            },
            .call => |c| try a.call(event, c),
            .leave => |l| try a.leave(l.value, l.by_value, l.failure),
        }
    }

    /// Gives the cell `c` the state `to`, and each part of it what that
    /// makes it.
    /// Something may have changed what `c` is a part of. Provisional name.
    fn touch(a: *Analysis, c: Cell) Allocator.Error!void {
        for (try a.ownParts(a.base(c))) |part| for ((try a.cell(part)).own) |r| {
            if (a.resources.items[r].empty) a.s.touched = try unite(a.arena, a.s.touched, try single(a.arena, r));
        };
    }

    fn reset(a: *Analysis, c: Cell, to: CellState) Allocator.Error!void {
        try a.setCell(c, to);
        for ((try a.partsOf(c))[1..]) |part| _ = a.s.cells.swapRemove(part);
    }

    /// The variable or temporary `c` starts, or ends.
    fn clear(a: *Analysis, c: Cell) Allocator.Error!void {
        for (try a.partsOf(c)) |part| _ = a.s.cells.swapRemove(part);
    }

    /// Makes `to` another name of what `from` is.
    fn copy(a: *Analysis, to: Cell, from: Cell) Allocator.Error!void {
        try a.reset(to, try a.cell(from));
        for ((try a.partsOf(from))[1..]) |part| {
            const s = a.s.cells.get(part) orelse continue;
            if (s.spent == null and s.loans.len == 0 and s.own.len == 0) continue;
            try a.setCell(try a.sameIn(part, from, to), s);
        }
    }

    /// `to` got the value of the field `from`, which points at memory that
    /// growing or freeing what the field is a part of moves or frees.
    fn named(a: *Analysis, event: *const Event, to: Cell, from: Cell) Allocator.Error!void {
        if (a.info(from).parent == null) return;
        var s = try a.cell(to);
        if (s.loans.len > 0) return;
        for (s.own) |r| if (a.resources.items[r].param == null) return;
        const loan = try a.loanOf(event, false);
        a.loans.items[loan].alias = true;
        a.loans.items[loan].source = from;
        for (try a.storage(from)) |t| try a.addTarget(loan, t);
        a.borrowing = true;
        s.loans = try single(a.arena, loan);
        try a.setCell(to, s);
    }

    /// The loans of the cell `c`, and those of the pointers that lead to it.
    fn leading(a: *Analysis, c: Cell) Allocator.Error!Set {
        var out = (try a.cell(c)).loans;
        var at = c;
        while (a.behind(at)) {
            at = a.info(at).parent.?;
            out = try unite(a.arena, out, (try a.cell(at)).loans);
        }
        return out;
    }

    /// Whether zct cannot tell what the cell `c`, or a pointer that leads to
    /// it, points at (`Loan.maybe`).
    fn uncertain(a: *Analysis, c: Cell) Allocator.Error!bool {
        var at = c;
        while (true) : (at = a.info(at).parent.?) {
            const s = try a.cell(at);
            for (s.loans) |l| if (a.loans.items[l].advances) return true;
            const all = s.own.len == 0 and s.loans.len > 0 and for (s.loans) |l| {
                if (!a.loans.items[l].maybe) break false;
            } else true;
            if (all) return true;
            if (!a.behind(at)) return false;
        }
    }

    /// Whether the cell `c` is or leads to what a library container's method
    /// said is one of the items, so that zct cannot tell which. Provisional name.
    fn itemOf(a: *Analysis, c: Cell) Allocator.Error!bool {
        var at = c;
        while (true) {
            const s = try a.cell(at);
            if (s.own.len == 0) for (s.loans) |l| if (a.loans.items[l].item) return true;
            if (!a.behind(at)) return false;
            at = a.info(at).parent.?;
        }
    }

    /// Those of `loans` that are on an arena.
    fn regions(a: *Analysis, loans: Set) Allocator.Error!Set {
        var out: Set = &.{};
        for (loans) |l| if (a.loans.items[l].region) {
            out = try unite(a.arena, out, try single(a.arena, l));
        };
        return out;
    }

    /// The part of `to` that `part` is of `from`.
    fn sameIn(a: *Analysis, part: Cell, from: Cell, to: Cell) Allocator.Error!Cell {
        if (part == from) return to;
        const i = a.info(part);
        return a.child(try a.sameIn(i.parent.?, from, to), i.part, i.deinit);
    }

    /// The `n`th resource that `event` makes.
    fn newResource(a: *Analysis, event: *const Event, n: usize, kind: Kind, text: []const u8, flag: Flag) Allocator.Error!Set {
        const entry = try a.made.getOrPut(a.arena, .{ event, n });
        if (!entry.found_existing) {
            entry.value_ptr.* = @intCast(a.resources.items.len);
            for (0..2) |_| try a.resources.append(a.arena, .{ .kind = kind, .at = event.at, .name = text });
        }
        const new = entry.value_ptr.*;
        // What this event made before is another resource from now on.
        const before = a.resource(new);
        if (!before.flags.eql(.initOne(.absent)) and before.flags.count() > 0) {
            const older = a.resource(new + 1);
            var flags = older.flags.unionWith(before.flags);
            flags.remove(.absent);
            try a.setResource(new + 1, .{ .flags = flags, .spent = before.spent orelse older.spent, .before = before.before });
            for (a.s.cells.values()) |*s| {
                s.loans = try a.outdated(s.loans, new);
                s.holds = try a.outdated(s.holds, new);
                if (!has(s.own, new)) continue;
                s.own = try unite(a.arena, try without(a.arena, s.own, new), try single(a.arena, new + 1));
            }
        }
        if (has(a.s.doubted, new)) a.s.doubted = try unite(a.arena, try without(a.arena, a.s.doubted, new), try single(a.arena, new + 1));
        try a.setResource(new, .{ .flags = .initOne(flag) });
        return single(a.arena, new);
    }

    /// `loans` once the resource `new` is what its event made before: those
    /// on it are on `new + 1` instead.
    fn outdated(a: *Analysis, loans: Set, new: u32) Allocator.Error!Set {
        var out = loans;
        for (loans) |l| {
            const loan = a.loans.items[l];
            for (loan.targets.items) |t| {
                if (std.meta.eql(t.root, .{ .resource = new })) break;
            } else continue;
            const entry = try a.older.getOrPut(a.arena, .{ l, new });
            if (!entry.found_existing) {
                entry.value_ptr.* = @intCast(a.loans.items.len);
                var copied = loan;
                copied.targets = .empty;
                try a.loans.append(a.arena, copied);
            }
            const other = entry.value_ptr.*;
            for (loan.targets.items) |t| try a.addTarget(other, if (std.meta.eql(t.root, .{ .resource = new })) .{ .root = .{ .resource = new + 1 }, .path = t.path, .far = t.far, .variant = t.variant } else t);
            out = try unite(a.arena, try without(a.arena, out, l), try single(a.arena, other));
        }
        return out;
    }

    /// Notes that the new resource `own`, and what its event made before, may
    /// come from the allocators in `source`.
    fn comesFrom(a: *Analysis, own: Set, source: Source) void {
        for (a.resources.items[own[0]..][0..2]) |*r| {
            r.source |= source.params;
            r.fields = source.fields;
        }
    }

    /// The state of a cell that gets a new resource from `source`: one
    /// from an arena is only a loan on it.
    fn madeBy(a: *Analysis, event: *const Event, kind: Kind, source: Source, text: []const u8) Allocator.Error!CellState {
        const loans = try a.arenasOf(source);
        if (loans.len > 0) return .{ .loans = loans };
        if (a.fromArena(source)) {
            // An arena of the caller's.
            const loan = try a.loanOf(event, true);
            for (source.cells) |c| for (try a.content(c)) |t| try a.addTarget(loan, t);
            a.borrowing = true;
            return .{ .loans = try single(a.arena, loan) };
        }
        const own = try a.newResource(event, 0, kind, text, .live);
        a.comesFrom(own, source);
        return .{ .own = own };
    }

    /// Whether one of the allocators in `source` is an arena, by its name or
    /// by what the callers pass.
    fn fromArena(a: *Analysis, source: Source) bool {
        if (source.arena) return true;
        for (source.fields) |field| if (a.solver.regions.get(field.key)) |known| {
            if (known.arenas() >> field.index & 1 != 0) return true;
        };
        const known = a.solver.regions.get(a.flow.key) orelse return false;
        return source.params & known.arenas() != 0;
    }

    /// Whether only some of what sets the allocators that made `made` gives
    /// them an arena's, as far as zct can tell. Provisional name.
    fn maybeArena(a: *Analysis, made: Resource) bool {
        for (made.fields) |field| if (a.solver.regions.get(field.key)) |known| {
            if (known.unsure() >> field.index & 1 != 0) return true;
        };
        const known = a.solver.regions.get(a.flow.key) orelse return false;
        return made.source & known.unsure() != 0;
    }

    /// The loans on arenas of the allocators in `source`.
    fn arenasOf(a: *Analysis, source: Source) Allocator.Error!Set {
        var out: Set = &.{};
        for (source.cells) |c| {
            for ((try a.cell(c)).loans) |l| if (a.loans.items[l].region) {
                out = try unite(a.arena, out, try single(a.arena, l));
            };
        }
        return out;
    }

    /// Reports each resource that only the variable `c` is, or a part of
    /// it, and that is alive when `c` ends or gets another value.
    fn lost(a: *Analysis, c: Cell, exit: Exit) Allocator.Error!void {
        for (try a.ownParts(c)) |part| {
            for ((try a.cell(part)).own) |r| {
                const state = a.resource(r);
                if (!state.flags.contains(.live) or try a.elsewhere(r, c) or (exit == .@"return" and try a.returned(r))) continue;
                const known = a.resources.items[r];
                // A literal whose fields are freed one by one.
                if (state.parts) |parts| for (parts) |x| {
                    const flags = a.resource(x).flags;
                    if ((flags.contains(.live) or flags.contains(.lent)) and !try a.elsewhere(x, c)) break;
                } else continue;
                // One `errdefer` covers every way to fail.
                const again = a.messages != null and exit == .failure and (try a.failed.getOrPut(a.arena, r)).found_existing;
                const doubt = has(a.s.doubted, r) or a.maybeArena(known);
                if (!again and try a.report("{s}leak: '{s}' is not {s} {s}", .{ if (doubt) "possible " else "", known.name, known.kind.done(), exit.text() })) {
                    a.messages.?.items[a.messages.?.items.len - 1].doubt = doubt;
                    try a.note(known.at, "'{s}' is {s} here", .{ known.name, if (known.kind == .value) "made" else "allocated" });
                    try a.noArena(known);
                }
                // One report for each path is enough, and for a value and
                // the fields it owns.
                try a.setResource(r, .{ .flags = .initOne(.lent) });
                if (known.kind != .value) continue;
                for (try a.partsOf(part)) |field| {
                    if (field == part or !try a.ownedField(field)) continue;
                    for ((try a.cell(field)).own) |q| try a.setResource(q, .{ .flags = .initOne(.lent) });
                }
            }
        }
    }

    /// Says which call passes no arena, if others do or the name says so.
    fn noArena(a: *Analysis, made: Resource) Allocator.Error!void {
        const params = made.source;
        for (made.fields) |field| {
            const known = a.solver.regions.get(field.key) orelse continue;
            if (known.some >> field.index & 1 == 0) continue;
            const place = known.not[field.index] orelse continue;
            if (known.other >> field.index & 1 != 0)
                try a.note(place.at, "'{s}' gets a general-purpose allocator here", .{field.name})
            else
                try a.note(place.at, "zct cannot tell whether '{s}' gets an arena's allocator here", .{field.name});
            a.messages.?.items[a.messages.?.items.len - 1].unit = place.unit;
        }
        const known = a.solver.regions.get(a.flow.key) orelse return;
        for (a.flow.params[0..@min(a.flow.params.len, 32)], 0..) |param, i| {
            const bit = @as(u32, 1) << @intCast(i);
            if (params & (known.some | known.named) & bit == 0) continue;
            const call_ = known.not[i] orelse continue;
            const name = a.info(param orelse continue).name;
            if (known.other & bit != 0)
                try a.note(call_.at, "this call passes '{s}' a general-purpose allocator", .{name})
            else
                try a.note(call_.at, "zct cannot tell whether '{s}' is an arena's allocator in this call", .{name});
            a.messages.?.items[a.messages.?.items.len - 1].unit = call_.unit;
        }
    }

    /// Whether a cell that is no part of `c` is the resource `r`.
    fn elsewhere(a: *Analysis, r: u32, c: Cell) Allocator.Error!bool {
        for (a.s.cells.keys(), a.s.cells.values()) |other, s| {
            if (has(s.own, r) and !a.within(other, c)) return true;
        }
        return false;
    }

    /// Whether the value that the function returns now is a slice of the
    /// resource `r`, leads to it, or points at a field of it, as code that
    /// embeds a struct in another does.
    fn returned(a: *Analysis, r: u32) Allocator.Error!bool {
        for (a.s.cells.keys(), a.s.cells.values()) |c, s| {
            if (!a.info(a.base(c)).temporary) continue;
            for (try unite(a.arena, s.loans, s.holds)) |l| {
                const loan = a.loans.items[l];
                if (loan.region) continue;
                for (a.pointees(l)) |t| if (std.meta.eql(t.root, .{ .resource = r })) return true;
                // It is what a field of the resource points at.
                if (!loan.alias) continue;
                var at = loan.source;
                while (a.info(at).parent) |parent| : (at = parent) {
                    if (has((try a.cell(parent)).own, r)) return true;
                }
            }
        }
        return false;
    }

    /// Reports each loan on the variable `c`, which ends, that something
    /// still uses.
    fn outlived(a: *Analysis, c: Cell) Allocator.Error!void {
        if (a.messages == null) return;
        const own: []const Target = &.{.{ .root = .{ .storage = c }, .path = &.{} }};
        for (a.s.cells.keys(), a.s.cells.values()) |holder, s| {
            if (a.base(holder) == c) continue;
            for (try unite(a.arena, s.loans, s.holds)) |l| {
                if (meeting(a.pointees(l), own, false) == null) continue;
                if (a.conflicts.contains(.{ a.at, l })) continue;
                const later = try a.laterUse(holder) orelse continue;
                try a.conflicts.put(a.arena, .{ a.at, l }, {});
                const maybe = a.loans.items[l].maybe;
                const reported = if (later.leaving and a.info(a.base(holder)).temporary)
                    try a.report("the returned value {s} into '{s}', which ends when '{s}' returns", .{ if (maybe) "may point" else "points", a.info(c).name, a.flow.name })
                else
                    try a.report("'{s}' ends while '{s}' {s} into it", .{ a.info(c).name, a.info(holder).name, if (maybe) "may still point" else "still points" });
                if (!reported) continue;
                a.messages.?.items[a.messages.?.items.len - 1].doubt = maybe;
                try a.noteLoan(a.loans.items[l], holder, later);
            }
        }
    }

    fn assign(a: *Analysis, event: *const Event, to: Cell, from: Cell, origin: ?Cell, leaf: bool) Allocator.Error!void {
        try a.invalidate(try a.storage(to), .{ .harm = .written }, to, null);
        try a.forget(to);
        if (a.behind(to)) {
            if (!leaf) try a.acyclic(from, try a.storage(to), a.info(to).name);
            const loans = try a.stored(event, from, try a.storage(to), try a.ownedField(to));
            return a.replace(to, .{ .loans = loans });
        }
        try a.lost(to, .assignment);
        try a.copy(to, from);
        if (!a.info(to).temporary) for (try a.ownParts(to)) |part| {
            for ((try a.cell(part)).own) |r| {
                const known = &a.resources.items[r];
                if (known.named) continue;
                known.named = true;
                known.name = a.info(part).name;
            }
        };
        const moved = origin orelse return;
        const s = try a.cell(moved);
        if (s.own.len == 0) return;
        for (s.own) |r| {
            const flags = a.resource(r).flags;
            if (a.resources.items[r].param != null or !flags.contains(.live)) return;
        }
        var old = try a.cell(moved);
        old.moved = .{ .at = a.at, .how = .moved, .into = a.info(to).name };
        try a.setCell(moved, old);
    }

    /// Code changes the value of the cell `c`, whose other copies are not
    /// that value any more.
    fn altered(a: *Analysis, c: Cell) Allocator.Error!void {
        const own = (try a.cell(c)).own;
        for (a.s.cells.keys(), a.s.cells.values()) |other, *s| {
            if (other == c or s.moved == null) continue;
            for (own) |r| if (has(s.own, r)) {
                s.* = .{ .spent = s.moved };
                break;
            };
        }
        // Or it is the copy.
        var at = c;
        while (true) {
            var s = try a.cell(at);
            if (s.moved) |moved| {
                s.spent = moved;
                try a.setCell(at, s);
                _ = try a.use(c, null);
                return;
            }
            if (std.mem.eql(u8, a.info(at).part, "*")) return;
            at = a.info(at).parent orelse return;
        }
    }

    /// The cell `c` gets another value, so what was read from it before is no
    /// other name of what it holds.
    fn forget(a: *Analysis, c: Cell) Allocator.Error!void {
        if (!a.borrowing or a.info(c).parent == null) return;
        const place = try a.storage(c);
        for (a.loans.items, 0..) |loan, l| {
            if (!loan.alias or partOf(loan.targets.items, place) == null) continue;
            for (a.s.cells.values()) |*s| {
                s.loans = try without(a.arena, s.loans, @intCast(l));
                s.holds = try without(a.arena, s.holds, @intCast(l));
            }
        }
    }

    /// Code writes `with` to the cell `c`, which a pointer leads to: it is no
    /// longer what the caller gave.
    fn replace(a: *Analysis, c: Cell, with: CellState) Allocator.Error!void {
        try a.reset(c, with);
        if (a.held.get(c)) |r| if (isUsedUp(a.resource(r).flags)) try a.noteChange(try a.storage(c), .{ .inside = true });
        for (try a.partsOf(c)) |part| {
            const r = a.held.get(part) orelse continue;
            const state = a.resource(r);
            if (isUsedUp(state.flags)) {
                try a.setResource(r, .{ .flags = .initOne(.replaced), .spent = state.spent });
            } else if (state.flags.contains(.held) or state.flags.contains(.lent)) try a.setResource(r, .{ .flags = .initOne(.out) });
        }
    }

    /// The loans of the memory `into` that `from` goes into: those
    /// of `from`, and one on each resource that it is and that memory may
    /// now own, for certain if `owned`.
    fn stored(a: *Analysis, event: *const Event, from: Cell, into: []const Target, owned: bool) Allocator.Error!Set {
        var loans: Set = &.{};
        for (try a.ownParts(from)) |part| {
            const s = try a.cell(part);
            loans = try unite(a.arena, try unite(a.arena, loans, s.loans), s.holds);
            for (try unite(a.arena, s.loans, s.holds)) |l| if (!a.loans.items[l].region) for (a.pointees(l)) |t| try a.leads(t, into);
            for (s.own) |r| {
                try a.keep(r, owned);
                if (owned) continue;
                if (a.resources.items[r].param) |p| if (!hasName(a.resources.items[r].path, "*")) try a.record(&a.kept[p], into, .{}, &.{});
                const loan = try a.loanOf(event, false);
                try a.addTarget(loan, .{ .root = .{ .resource = r }, .path = &.{} });
                a.borrowing = true;
                loans = try unite(a.arena, loans, try single(a.arena, loan));
            }
        }
        return loans;
    }

    /// Memory `into` of the caller's gets a value that points at `t`: if that
    /// is the caller's too, the value may own it from now on.
    fn leads(a: *Analysis, t: Target, into: []const Target) Allocator.Error!void {
        if (t.root != .resource) return;
        const p = a.resources.items[t.root.resource].param orelse return;
        for (into) |to| {
            if (to.root != .resource) continue;
            const other = a.resources.items[to.root.resource].param orelse continue;
            if (other != p) a.leading_params |= @as(u64, 1) << @intCast(@min(p, 63));
        }
    }

    /// Reports the store of `from` in the memory `into`, if what `from`
    /// points at leads there: the two would then point at each other.
    fn acyclic(a: *Analysis, from: Cell, into: []const Target, to: []const u8) Allocator.Error!void {
        if (a.messages == null) return;
        // What the library links up itself, it also takes apart.
        for ((try a.cell(from)).loans) |l| if (a.loans.items[l].unchecked) return;
        var reached: std.ArrayList(Target) = .empty;
        try reached.appendSlice(a.arena, try a.content(from));
        const known = try std.mem.concat(a.arena, Cell, &.{ a.s.cells.keys(), a.nested.items });
        const seen = try a.arena.alloc(bool, a.flow.cells.items.len);
        @memset(seen, false);
        // Each round goes through what the last one reached.
        var grew = true;
        while (grew) {
            grew = false;
            for (known) |c| {
                if (seen[c] or try a.toldBy(c) or !meets(try a.storage(c), reached.items)) continue;
                seen[c] = true;
                grew = true;
                try reached.appendSlice(a.arena, try a.content(c));
                for ((try a.cell(c)).holds) |l| try reached.appendSlice(a.arena, a.pointees(l));
            }
        }
        if (!meets(reached.items, into)) return;
        _ = try a.report("'{s}' leads back to '{s}', which it is stored in: zct tracks no parent pointers or cycles, so only a '//@ trusted' function may make them", .{ a.info(from).name, to });
    }

    /// Whether a callee said what `c`, a part of memory that it made, leads
    /// to: code that puts that memory there makes no cycle that this
    /// function shows. Provisional name.
    fn toldBy(a: *Analysis, c: Cell) Allocator.Error!bool {
        for ((try a.cell(c)).loans) |l| if (a.loans.items[l].told) return true;
        return false;
    }

    /// The memory `into`, which the cell `to` is or leads to, keeps `from`.
    fn holdIn(a: *Analysis, event: *const Event, to: Cell, from: Cell, into: []const Target) Allocator.Error!void {
        try a.acyclic(from, into, a.info(to).name);
        const loans = try a.stored(event, from, into, false);
        var s = try a.cell(to);
        s.holds = try unite(a.arena, s.holds, loans);
        try a.setCell(to, s);
    }

    fn isAbsent(a: *Analysis, c: Cell) Allocator.Error!void {
        const s = try a.cell(c);
        if (s.fails) |failed| try a.undo(failed);
        // The parts of a value that is not there are not there either.
        var gone = s.own;
        if (s.weak) gone = &.{};
        for ((try a.partsOf(c))[1..]) |part| {
            const x = a.s.cells.get(part) orelse continue;
            if (!x.weak) gone = try unite(a.arena, gone, x.own);
        }
        // What the call would have handed on is still where it was.
        const handed: Set = if (s.fails) |failed| a.handed.get(failed) orelse &.{} else &.{};
        for (gone) |r| {
            if (a.resources.items[r].param != null and !has(s.own, r) or has(handed, r)) continue;
            var state = a.resource(r);
            state.flags.remove(.live);
            state.flags.remove(.idle);
            state.flags.remove(.held);
            if (state.flags.count() == 0) state.flags.insert(.absent);
            try a.setResource(r, state);
        }
        for ((try a.partsOf(c))[1..]) |part| {
            const r = a.held.get(part) orelse continue;
            if (a.resource(r).flags.eql(.initOne(.held))) try a.setResource(r, .{ .flags = .initOne(.absent) });
        }
        try a.reset(c, .{});
    }

    /// The `deinit` of a library container freed `c`, with what is in it.
    fn freed(a: *Analysis, c: Cell) Allocator.Error!void {
        for (try a.ownParts(c)) |part| for ((try a.cell(part)).own) |r| {
            if (a.resources.items[r].param == null) try a.setResource(r, .{ .flags = .initOne(.gone), .spent = .{ .at = a.at, .how = .deinitialized } });
        };
    }

    /// Whether something that `c` holds is a resource of its own.
    fn partLives(a: *Analysis, c: Cell) Allocator.Error!bool {
        for (try a.ownParts(c)) |part| {
            if (part == c) continue;
            for ((try a.cell(part)).own) |r| if (a.resource(r).flags.contains(.live)) return true;
        }
        return false;
    }

    /// The call `c` adds to the container `x`, which so far was empty if it
    /// is a part of a value that owned nothing. `n` tells it from what else
    /// the event makes.
    fn grow(a: *Analysis, event: *const Event, c: *const Call, x: Cell, n: usize) Allocator.Error!void {
        var of = x;
        while (true) {
            for ((try a.cell(of)).own) |r| {
                if (a.resources.items[r].param != null) continue;
                const parts = a.resource(r).parts;
                if (of == x or parts == null and !a.resource(r).flags.eql(.initOne(.idle))) return;
                // It may hold the allocator that the container uses.
                for (try a.ownParts(of)) |part| {
                    for ((try a.cell(part)).loans) |l| if (a.loans.items[l].region) return;
                }
                var s = try a.cell(x);
                s.own = try a.newResource(event, n, .value, a.info(x).name, .live);
                a.comesFrom(s.own, c.source);
                var state = a.resource(s.own[0]);
                state.woken = c;
                try a.setResource(s.own[0], state);
                if (parts) |known| {
                    var whole = a.resource(r);
                    whole.parts = try unite(a.arena, known, s.own);
                    try a.setResource(r, whole);
                }
                return a.setCell(x, s);
            }
            const parent = a.info(of).parent orelse break;
            if (std.mem.eql(u8, a.info(of).part, "*") and a.info(a.base(x)).param == null) return;
            of = parent;
        }
        const p = a.info(of).param orelse return;
        const path = try a.partPath(x, of);
        for (a.grown.items) |g| if (g.param == p and samePath(g.path, path)) return;
        try a.grown.append(a.arena, .{ .param = p, .path = try copyPath(a.solver.state_arena, path) });
    }

    /// The cell that is `path` of the argument `arg` for the callee.
    fn argumentPart(a: *Analysis, arg: Arg, path: Path) Allocator.Error!?Cell {
        if (path.len > max_depth) return null;
        var c = arg.cell orelse return null;
        var rest = path;
        if (arg.address) {
            if (rest.len == 0 or !std.mem.eql(u8, rest[0], "*")) return null;
            rest = rest[1..];
        }
        for (rest) |part| c = try a.child(c, part, null);
        return c;
    }

    /// A part of a value, and what it holds. Provisional name.
    const Held = struct { path: Path, deinit: ?Key, state: CellState };

    /// The cell that `c` is if it is what a pointer with one target points
    /// at, as `s.*` after `if (x.part) |*s|`, and otherwise `c`. Provisional
    /// name.
    fn pointed(a: *Analysis, c: Cell) Allocator.Error!Cell {
        const pointer = a.info(c).parent orelse return c;
        if (!std.mem.eql(u8, a.info(c).part, "*")) return c;
        const s = try a.cell(pointer);
        if (s.own.len > 0 or s.loans.len != 1) return c;
        const loan = a.loans.items[s.loans[0]];
        if (!loan.exact or loan.maybe or loan.targets.items.len != 1) return c;
        const target = loan.targets.items[0];
        if (target.far or hasName(target.path, "[]") or target.path.len > max_depth) return c;
        var at = switch (target.root) {
            .storage => |x| x,
            .content => |x| try a.child(x, "*", null),
            .resource => |r| if (a.resources.items[r].param != null) try a.child(a.resources.items[r].cell, "*", null) else return c,
        };
        if (at == c) return c;
        for (target.path) |part| at = try a.child(at, part, null);
        return at;
    }

    /// The resource that `part` points at, if it is no resource itself and
    /// points at nothing else. Provisional name.
    fn ledTo(a: *Analysis, part: Cell) Allocator.Error!?u32 {
        const s = try a.cell(part);
        if (s.own.len > 0 or s.loans.len != 1) return null;
        const loan = a.loans.items[s.loans[0]];
        if (loan.maybe or loan.region or loan.handled) return null;
        const targets = a.pointees(s.loans[0]);
        if (targets.len != 1 or targets[0].far or targets[0].path.len > 0 or targets[0].root != .resource) return null;
        const r = targets[0].root.resource;
        return if (a.resources.items[r].param == null) r else null;
    }

    /// A callee ends `part`, which `path` leads to from the argument `arg`:
    /// that is the memory that it points at, or may be some that the argument
    /// leads to.
    fn endReached(a: *Analysis, arg: Arg, part: Cell, path: Path, maybe: bool) Allocator.Error!void {
        // It may end what is in the memory under another name.
        if (path.len == 0) for (try a.partsOf(part)) |x| {
            for ((try a.cell(x)).loans) |l| if (a.loans.items[l].told) for (a.pointees(l)) |t| {
                if (t.root == .resource and t.path.len == 0 and a.resource(t.root.resource).flags.contains(.live)) a.s.doubted = try unite(a.arena, a.s.doubted, try single(a.arena, t.root.resource));
            };
        };
        if (path.len < 2 or (try a.cell(part)).own.len > 0) return;
        if (!maybe) if (try a.ledTo(part)) |r| {
            if (a.resource(r).flags.contains(.live)) try a.setResource(r, .{ .flags = .initOne(.gone), .spent = .{ .at = a.at, .how = .passed } });
            return;
        };
        const s = try a.cell(arg.cell orelse return);
        const own = try a.cell(part);
        for (try unite(a.arena, try unite(a.arena, s.loans, s.holds), own.loans)) |l| if (!a.loans.items[l].region and !a.loans.items[l].handled) for (a.pointees(l)) |t| {
            if (t.root != .resource or a.resources.items[t.root.resource].param != null) continue;
            if (!t.far and has(s.loans, l) and !has(own.loans, l)) continue;
            a.s.doubted = try unite(a.arena, a.s.doubted, try single(a.arena, t.root.resource));
        };
    }

    fn call(a: *Analysis, event: *const Event, c: *const Call) Allocator.Error!void {
        const callee = if (c.callee) |key| a.solver.summaryOf(key) else null;
        var arenas = try a.arenasOf(c.source);
        if (c.owned and c.callee == null and c.args.len > 0) if (c.args[0].cell) |x| {
            const s = try a.cell(if (c.args[0].address) x else a.childIf(x, "*") orelse x);
            if (s.own.len == 0) arenas = try unite(a.arena, arenas, try a.regions(s.loans));
        };
        const arena_only = a.fromArena(c.source) or arenas.len > 0;
        // What the parts of the arguments that the result was held so far.
        const before = try a.arena.alloc(CellState, if (callee) |s| s.owned.len else 0);
        const inner = try a.arena.alloc([]const Held, before.len);
        @memset(inner, &.{});
        if (callee) |s| for (s.owned, before, inner) |known, *state, *held| {
            const was = known.was orelse continue;
            const arg = c.args[was.param];
            const part = (if (was.path.len == 0 and !arg.address) arg.value orelse arg.cell else try a.argumentPart(arg, was.path)) orelse {
                state.* = .{};
                continue;
            };
            state.* = try a.cell(part);
            for (state.own) |x| if (a.resources.items[x].param != null) {
                state.own = try without(a.arena, state.own, x);
            };
            var parts: std.ArrayList(Held) = .empty;
            for ((try a.ownParts(part))[1..]) |x| {
                const own = (try a.cell(x)).own;
                if (own.len == 0 or a.resources.items[own[0]].param != null) continue;
                try parts.append(a.arena, .{ .path = try a.partPath(x, part), .deinit = a.info(x).deinit, .state = try a.cell(x) });
            }
            held.* = parts.items;
            const all = try a.handed.getOrPutValue(a.arena, c, &.{});
            all.value_ptr.* = try unite(a.arena, all.value_ptr.*, state.own);
            for (parts.items) |x| all.value_ptr.* = try unite(a.arena, all.value_ptr.*, x.state.own);
        };
        for (c.args, 0..) |arg, i| {
            const use_: Use = if (callee) |s| s.uses[i] else .{};
            // The value that a `deinit` ends.
            const ended: ?Cell = if (c.ends != i) null else if (arg.cell) |x| try a.pointed(if (c.through) try a.child(x, "*", null) else x) else null;
            if (ended) |x| if (try a.use(x, .deinitialized)) continue;
            var taken = false;
            a.pointer = if (ended != null and arg.cell != null and a.base(ended.?) != a.base(arg.cell.?)) arg.cell else null;
            defer a.pointer = null;
            // Whether a `deinit` also frees the memory that its value is in.
            var whole = false;
            // The parts before what they are parts of.
            var left = use_.ok.len;
            while (left > 0) {
                left -= 1;
                const path = use_.ok[left];
                const part = try a.argumentPart(arg, path) orelse continue;
                if (use_.arena) a.flow.cells.items[part].arena = true;
                try a.endReached(arg, part, path, hasPath(use_.some, path));
                if (c.ends == i and path.len > 1) {
                    // A `deinit` frees its fields, so none may be freed yet.
                    if (try a.use(part, .deinitialized)) continue;
                    for ((try a.cell(part)).own) |r| {
                        if (a.resources.items[r].param == null) try a.setResource(r, .{ .flags = .initOne(.gone), .spent = .{ .at = a.at, .how = .deinitialized } });
                    }
                    try a.spendParts(part, .{ .at = a.at, .how = .deinitialized });
                    continue;
                }
                if (c.ends == i) {
                    if (path.len == 0 and c.through) whole = true;
                    continue;
                }
                try a.takeBy(part, .passed, null, .{ .some = if (hasPath(use_.some, path)) &.{path} else &.{}, .kept = use_.kept });
                taken = true;
            }
            if (taken) continue;
            if (c.ends == i) {
                if (arg.container) a.flow.cells.items[ended orelse continue].library = true;
                a.shallow = arg.container;
                defer a.shallow = false;
                try a.takeBy(ended orelse continue, .deinitialized, if (callee != null) use_.changes else if (arg.known and !arg.container) arg.changes else null, use_);
                if (callee == null) try a.freed(ended.?);
                if (a.pointer) |x| try a.spend(try a.child(x, "*", null), (try a.spentOf(ended.?)) orelse continue);
                if (whole) try a.spend(arg.cell.?, .{ .at = a.at, .how = .passed, .maybe = hasPath(use_.some, &.{}) });
                continue;
            }
            if (arg.takes) if (arg.cell) |x| try a.take(x, .passed);
            for (if (callee == null) arg.changes else use_.changes) |m| {
                // What it leads to needs a name for what that points at.
                if (callee == null and m.inside) _ = try a.argumentPart(arg, try std.mem.concat(a.arena, []const u8, &.{ m.path, &.{"*"}, m.inner }));
                try a.mayChange(arg, m, givesBack(if (callee) |s| s.from else arg.gives, @intCast(i), m));
            }
            for (use_.emptied) |path| {
                const part = try a.argumentPart(arg, path) orelse continue;
                const handed = for (callee.?.owned) |known| {
                    if (known.was) |was| if (was.param == i and samePath(was.path, path)) break true;
                } else false;
                const old = try a.cell(part);
                if (!handed) for (old.own) |r| {
                    if (a.resource(r).flags.contains(.live)) try a.setResource(r, .{ .flags = .initOne(.lent) });
                };
                try a.reset(part, if (handed) .{ .loans = old.loans, .holds = old.holds } else .{});
            }
            if (arg.mutable) if (arg.cell) |x| {
                const pointee = if (arg.address) x else a.childIf(x, "*") orelse x;
                if (arg.address) try a.altered(pointee);
                // What it grew by is a part of the arena.
                if (callee == null and arg.container and !arg.managed and arenas.len > 0) {
                    var s = try a.cell(pointee);
                    s.loans = try unite(a.arena, s.loans, arenas);
                    try a.setCell(pointee, s);
                }
                for ((try a.cell(pointee)).own) |r| {
                    var state = a.resource(r);
                    if (arg.empties or use_.emptied.len > 0 and !for (callee.?.owned) |known| {
                        if (known.was != null) break true;
                    } else false) {
                        if (state.flags.contains(.live)) try a.setResource(r, .{ .flags = .initOne(.idle), .emptied = c });
                        continue;
                    }
                    state.woken = null;
                    const wakes = state.flags.contains(.idle) and !arena_only and (c.source.cells.len > 0 or c.grows and i == 0) and !try a.partLives(pointee);
                    if (callee == null and c.source.cells.len > 0) state.parts = null;
                    if (wakes) {
                        if (!state.flags.contains(.live)) state.woken = c;
                        state.flags.remove(.idle);
                        state.flags.insert(.live);
                        a.resources.items[r].source |= c.source.params;
                        if (c.source.fields.len > 0) a.resources.items[r].fields = c.source.fields;
                    }
                    if (i == 0 and arg.container and a.resources.items[r].empty and !has(a.s.touched, r)) state.woken = c;
                    try a.setResource(r, state);
                }
                if (!arena_only and !arg.empties) {
                    const grown: []const Path = if (callee != null) use_.grown else if (arg.container and !arg.managed and c.source.cells.len > 0) &.{&.{}} else &.{};
                    for (grown, 0..) |path, n| {
                        var part = if (callee == null) pointee else try a.argumentPart(arg, path) orelse continue;
                        if (callee == null) for (0..arg.within) |_| {
                            part = a.info(part).parent orelse break;
                        };
                        try a.altered(part);
                        try a.grow(event, c, part, 1000 + 100 * i + n);
                    }
                }
            };
        }
        for (c.args) |arg| if (arg.cell) |x| try a.touch(x);
        if (c.ends_some) if (c.args[0].cell orelse c.args[0].value) |of| {
            // A pointer stays, and the memory it points at.
            const x = if (c.through) try a.child(of, "*", null) else of;
            // The `deinit` of what has that value ends it for its callers.
            const whole = std.mem.eql(u8, a.flow.name, "deinit");
            for (try a.ownParts(x)) |part| for ((try a.cell(part)).own) |r| {
                const known = a.resources.items[r];
                if (whole and known.param != null and known.path.len > 1) {
                    try a.setResource(r, .{ .flags = .initOne(.gone), .spent = .{ .at = a.at, .how = .deinitialized } });
                } else try a.keep(r, false);
            };
        };
        // What the callee keeps goes where it may write.
        try a.keeping.put(a.arena, c, event);
        for (c.args, 0..) |arg, i| {
            const value = arg.value orelse continue;
            if (callee) |s| {
                for (s.uses[i].kept) |m| {
                    const other = c.args[m.param];
                    const into = if (m.path.len == 0) other.cell else try a.argumentPart(other, m.path);
                    try a.holdIn(event, into orelse continue, value, try a.memoryOf(other, m));
                    // The caller may know whether it did.
                    if (s.uses[i].keeps_some and c.tells) a.loans.items[try a.loanOf(event, false)].maybe = true;
                }
                if (s.uses[i].lost) try a.loseAt(arg, value);
                if (s.uses[i].leads) for (try a.ownParts(value)) |part| for ((try a.cell(part)).own) |r| {
                    if (a.resources.items[r].param) |p| {
                        a.leading_params |= @as(u64, 1) << @intCast(@min(p, 63));
                    } else a.s.doubted = try unite(a.arena, a.s.doubted, try single(a.arena, r));
                };
            } else if (a.solver.loses(c, i)) {
                try a.loseAt(arg, value);
            } else if (arg.kept != 0) for (c.args, 0..) |other, j| {
                const known = try a.keeps.getOrPutValue(a.arena, c, &.{});
                for (try a.ownParts(value)) |part| known.value_ptr.* = try unite(a.arena, known.value_ptr.*, (try a.cell(part)).own);
                if (j < 32 and arg.kept & @as(u32, 1) << @intCast(j) != 0) {
                    try a.holdIn(event, other.cell orelse continue, value, try a.memoryOf(other, .{ .param = 0 }));
                    if (c.tells) a.loans.items[try a.loanOf(event, false)].maybe = true;
                }
            };
        }
        // Who gets a pointer to an item may keep it for good, as what calls
        // back does.
        if (c.gap != null) for (c.args) |arg| if (arg.value) |x| for ((try a.cell(x)).own) |r| {
            if (a.resources.items[r].kind == .item) a.s.doubted = try unite(a.arena, a.s.doubted, try single(a.arena, r));
        };
        if (c.removes) try a.removed(c);
        const to = c.to orelse return;
        if (c.flat) return a.reset(to, .{ .fails = c });
        var result: CellState = .{};
        var idle = c.idle;
        for (c.args) |arg| if (arg.becomes) {
            // What an arena allocates is nothing that this sees.
            idle = !c.empty;
            if (arg.value) |x| for ((try a.cell(x)).own) |r| {
                if (a.resource(r).flags.contains(.live)) idle = false;
                try a.keep(r, false);
            };
        };
        const owned: []const Owned = if (callee) |s| s.owned else if (c.value or c.owned) try a.arena.dupe(Owned, &.{.{ .path = &.{}, .idle = idle }}) else &.{};
        if (owned.len > 0 and owned[0].path.len == 0)
            result = if (owned[0].was != null)
                .{ .own = before[0].own, .weak = before[0].weak, .loans = before[0].loans, .holds = before[0].holds }
            else if (c.owned and arenas.len > 0)
                .{ .loans = arenas }
            else if (owned[0].idle)
                .{ .own = try a.newResource(event, 0, .value, c.text, .idle) }
            else
                try a.madeBy(event, if (c.value) .value else .memory, c.source, c.text)
        else if (callee == null)
            result.loans = if (c.vague and arenas.len > 0) vague: {
                const loan = try a.loanFor(event, true, std.math.maxInt(usize));
                a.loans.items[loan].maybe = true;
                for (arenas) |l| for (a.loans.items[l].targets.items) |t| try a.addTarget(loan, t);
                break :vague try single(a.arena, loan);
            } else arenas;
        if (c.empty) for (result.own) |r| {
            a.resources.items[r].empty = true;
            a.s.touched = try without(a.arena, a.s.touched, r);
        };
        // Without an allocator, it may be only another view of what an
        // argument has.
        if (callee == null and c.value and !c.owned and c.source.cells.len == 0 and !for (c.args) |arg| {
            if (arg.becomes) break true;
        } else c.args.len == 0) {
            for (result.own) |r| a.s.doubted = try unite(a.arena, a.s.doubted, try single(a.arena, r));
        }
        if (owned.len > 0 and owned[0].path.len == 0 and owned[0].maybe) for (result.own) |r| {
            a.s.doubted = try unite(a.arena, a.s.doubted, try single(a.arena, r));
        };
        if (callee) |s| for (s.from, 1..) |m, n| {
            if (m.holder.len == 0) result.loans = try unite(a.arena, result.loans, try a.pointsAt(event, c, m, n));
        };
        var given: usize = 0;
        if (callee == null) for (c.borrows) |i| {
            const loan = try a.loanOf(event, false);
            for (try a.memoryOf(c.args[i], .{ .param = i })) |t| try a.addTarget(loan, t);
            a.borrowing = true;
            result.loans = try unite(a.arena, result.loans, try single(a.arena, loan));
            if (c.args[i].value) |x| result.loans = try unite(a.arena, result.loans, (try a.cell(x)).loans);
        };
        if (c.inside) if (c.args[0].cell orelse c.args[0].value) |x| {
            const loan = try a.loanOf(event, false);
            const container = if (c.args[0].address) x else a.childIf(x, "*") orelse x;
            a.loans.items[loan].iterates = c.iterates;
            a.loans.items[loan].item = true;
            for (try a.content(container)) |t| try a.addTarget(loan, t);
            a.borrowing = true;
            result.loans = try unite(a.arena, result.loans, try single(a.arena, loan));
            for ((try a.cell(container)).loans) |l| {
                if (a.loans.items[l].region) result.loans = try unite(a.arena, result.loans, try single(a.arena, l));
            }
            // It ends with what leads to the container, too.
            if (!c.args[0].address) result.loans = try unite(a.arena, result.loans, (try a.cell(x)).loans);
        };
        if (callee == null and !c.owned) for (c.args, 0..) |arg, i| {
            for (arg.gives) |m| {
                given += 1;
                if (c.inside and i == 0) continue;
                result.loans = try unite(a.arena, result.loans, try a.pointsAt(event, c, m, given));
            }
        };
        result.fails = c;
        try a.reset(to, result);
        if (callee) |s| for (s.from, 1..) |m, n| {
            if (m.holder.len == 0) continue;
            var part = to;
            for (m.holder) |name| part = try a.child(part, name, null);
            const loans = try a.pointsAt(event, c, m, n);
            var state = try a.cell(part);
            state.loans = try unite(a.arena, state.loans, loans);
            try a.setCell(part, state);
        };
        for (owned, 0..) |known, n| {
            if (known.path.len == 0 or arena_only and known.was == null) continue;
            var part = to;
            for (known.path, 1..) |name, i| part = try a.child(part, name, if (i == known.path.len) known.deinit else null);
            var s = try a.cell(part);
            if (known.was != null) {
                s.own = before[n].own;
                s.weak = before[n].weak;
                try a.setCell(part, s);
                for (inner[n]) |held| {
                    var at = part;
                    for (held.path, 1..) |name, i| at = try a.child(at, name, if (i == held.path.len) held.deinit else null);
                    try a.setCell(at, held.state);
                }
                continue;
            }
            s.own = try a.newResource(event, n + 1, if (known.idle) .value else .memory, a.info(part).name, if (known.idle) .idle else .live);
            a.comesFrom(s.own, c.source);
            if (known.maybe) a.s.doubted = try unite(a.arena, a.s.doubted, s.own);
            try a.setCell(part, s);
        }
    }

    /// Whether a callee whose result points at `from` gives back what it
    /// writes to the memory `m` of its parameter `param`, as one that fills a
    /// buffer does.
    fn givesBack(from: []const Memory, param: u32, m: Memory) bool {
        if (m.harm != .shuffled) return false;
        // What an unchecked one fills is beyond what the argument is.
        if (m.inside) return true;
        for (from) |f| {
            if (f.param == param and !f.region and samePath(f.path, m.path)) return true;
        }
        return false;
    }

    /// The loans of the part of the result of the call `c` that points at the
    /// memory `m` of an argument, its loan number `n`.
    fn pointsAt(a: *Analysis, event: *const Event, c: *const Call, m: Memory, n: usize) Allocator.Error!Set {
        const arg = c.args[m.param];
        if (arg.handle) {
            const loans = if (arg.value) |x| (try a.cell(x)).loans else return &.{};
            for (loans) |l| a.loans.items[l].handled = true;
            return loans;
        }
        const loan = try a.loanFor(event, m.region, n);
        a.loans.items[loan].maybe = m.maybe or if (arg.value orelse arg.cell) |x| try a.uncertain(x) else false;
        a.loans.items[loan].unchecked = c.callee == null;
        a.loans.items[loan].told = hasName(m.holder, "*");
        const changes = if (c.callee) |key| a.solver.summaryOf(key).?.uses[m.param].changes else arg.changes;
        a.loans.items[loan].iterates = c.iterates;
        a.loans.items[loan].filled = !arg.partial and for (changes) |change| {
            if (change.harm == .shuffled and (change.inside or samePath(change.path, m.path))) break true;
        } else false;
        for (try a.memoryOf(arg, m)) |t| try a.addTarget(loan, t);
        a.borrowing = true;
        var out = try single(a.arena, loan);
        // What a value is made of may go with it.
        if (c.callee == null and !arg.address and m.path.len == 0 and m.inner.len == 0) if (arg.value) |x| {
            for ((try a.ownParts(x))[1..]) |part| for ((try a.cell(part)).own) |r| {
                const inner = try a.loanFor(event, false, std.math.maxInt(usize) - n);
                a.loans.items[inner].maybe = true;
                try a.addTarget(inner, .{ .root = .{ .resource = r }, .path = &.{} });
                out = try unite(a.arena, out, try single(a.arena, inner));
            };
        };
        const source = if (m.path.len == 0) arg.value else try a.argumentPart(arg, m.path);
        const loans = try a.leading(source orelse return out);
        // What an iterator gives is one of the items.
        for (loans) |l| if (a.loans.items[l].iterates != .no) {
            a.loans.items[loan].item = true;
        };
        if (m.maybe) {
            // What the argument borrows from, this only may.
            for (loans) |l| if (a.loans.items[l].region) {
                const region = try a.loanFor(event, true, n);
                a.loans.items[region].maybe = true;
                for (a.loans.items[l].targets.items) |t| try a.addTarget(region, t);
            } else for (a.pointees(l)) |t| try a.addTarget(loan, t);
            const region = a.loan_of.get(.{ event, true, n }) orelse return out;
            return unite(a.arena, out, try single(a.arena, region));
        }
        // What a value in memory points at is not where that memory is.
        const near = if (m.far or arg.address and m.path.len == 0) &.{} else (try a.cell(source.?)).loans;
        return unite(a.arena, out, try unite(a.arena, near, try a.regions(loans)));
    }

    /// The call `c`, whose result `result` is, kept none of its arguments.
    fn unkeep(a: *Analysis, c: *const Call, result: Cell) Allocator.Error!void {
        const event = a.keeping.get(c) orelse return;
        if (a.loan_of.get(.{ event, false, 0 })) |loan| {
            for (a.s.cells.values()) |*s| s.holds = try without(a.arena, s.holds, loan);
        }
        for (a.keeps.get(c) orelse return) |r| {
            var state = a.resource(r);
            if (state.flags.contains(.lent)) {
                state.flags = if (a.resources.items[r].param == null) state.before else .initOne(.held);
                try a.setResource(r, state);
            }
            for (try a.partsOf(result)) |x| {
                const s = a.s.cells.getPtr(x) orelse continue;
                for (s.loans) |l| for (a.pointees(l)) |t| {
                    if (std.meta.eql(t.root, .{ .resource = r })) s.loans = try without(a.arena, s.loans, l);
                };
            }
        }
    }

    /// The call `c` took what its arguments name out of a container, which
    /// no longer holds what the call that put it there gave.
    fn removed(a: *Analysis, c: *const Call) Allocator.Error!void {
        for (c.args[1..]) |arg| {
            const s = try a.cell(arg.value orelse continue);
            for (a.s.cells.values()) |*x| for (x.holds) |l| {
                const loan = a.loans.items[l];
                const same = for (s.loans) |other| {
                    if (a.loans.items[other].at == loan.at) break true;
                } else for (loan.targets.items) |t| {
                    if (t.root == .resource and has(s.own, t.root.resource)) break true;
                } else false;
                if (same) x.holds = try without(a.arena, x.holds, l);
            };
        }
    }

    /// The call `c` failed: it has not used up what it uses up only where
    /// it succeeds.
    fn undo(a: *Analysis, c: *const Call) Allocator.Error!void {
        const callee = if (c.callee) |key| a.solver.summaryOf(key) else null;
        if (a.keeping.get(c)) |event| if (a.loan_of.get(.{ event, false, 0 })) |loan| {
            for (a.s.cells.values()) |*s| s.holds = try without(a.arena, s.holds, loan);
        };
        for (c.args, 0..) |arg, i| {
            const use_: Use = if (callee) |s| s.uses[i] else .{};
            for (use_.ok) |path| {
                if (!hasPath(use_.err, path)) if (try a.argumentPart(arg, path)) |part| {
                    try a.restore(part, c.at);
                    if (try a.ledTo(part)) |r| if (a.resource(r).spent) |spent| if (spent.at == c.at) try a.setResource(r, .{ .flags = .initOne(.live) });
                };
            }
            if (arg.takes) if (arg.cell) |x| try a.restore(x, c.at);
            if (arg.cell) |x| for ((try a.cell(if (arg.address) x else a.childIf(x, "*") orelse x)).own) |r| {
                if (a.resource(r).woken == c) try a.setResource(r, .{ .flags = .initOne(.idle) });
            };
            for (use_.grown) |path| if (try a.argumentPart(arg, path)) |part| for ((try a.cell(part)).own) |r| {
                if (a.resource(r).woken == c) try a.setResource(r, .{ .flags = .initOne(.idle) });
            };
            var left = use_.err.len;
            while (left > 0) {
                left -= 1;
                const path = use_.err[left];
                if (!hasPath(use_.ok, path)) if (try a.argumentPart(arg, path)) |part| try a.take(part, .passed);
            }
            if (arg.empties or use_.emptied.len > 0) if (arg.cell) |x| for ((try a.cell(if (arg.address) x else a.childIf(x, "*") orelse x)).own) |r| {
                if (a.resource(r).emptied == c) try a.setResource(r, .{ .flags = .initOne(.live) });
            };
            if (!(if (callee != null) use_.kept.len > 0 else arg.kept != 0) and !a.solver.loses(c, i)) continue;
            for (try a.ownParts(arg.value orelse continue)) |part| for ((try a.cell(part)).own) |r| {
                var state = a.resource(r);
                if (!state.flags.contains(.lent)) continue;
                state.flags = if (a.resources.items[r].param == null) state.before else .initOne(.held);
                try a.setResource(r, state);
            };
        }
    }

    fn restore(a: *Analysis, c: Cell, at: usize) Allocator.Error!void {
        var s = try a.cell(c);
        if (s.spent) |spent| if (spent.at == at) {
            s.spent = null;
            try a.setCell(c, s);
        };
        for (s.own) |r| {
            const state = a.resource(r);
            const spent = state.spent orelse continue;
            if (spent.at != at) continue;
            try a.setResource(r, .{ .flags = .initOne(if (a.resources.items[r].param == null) .live else .held) });
        }
    }

    fn leave(a: *Analysis, value: ?Cell, by_value: bool, failure: bool) Allocator.Error!void {
        if (value) |v| if (!try a.use(v, .returned)) {
            // What the memory that it gives to the caller leads to.
            for (try a.partsOf(v)) |part| {
                if (!a.behind(part) or !try a.inOwn(part)) continue;
                const s = try a.cell(part);
                const path = try a.partPath(part, v);
                for (s.own) |r| if (a.resources.items[r].param != null) try a.record(&a.from, &.{.{ .root = .{ .resource = r }, .path = &.{} }}, .{}, path);
                for (try unite(a.arena, s.loans, s.holds)) |l| try a.record(&a.from, a.pointees(l), .{ .region = a.loans.items[l].region, .maybe = a.loans.items[l].maybe }, path);
            }
            for (try a.ownParts(v)) |part| {
                const s = try a.cell(part);
                const path = try a.partPath(part, v);
                var given: Set = &.{};
                for (s.own) |r| {
                    const state = a.resource(r);
                    const gone: ResourceState = .{ .flags = .initOne(.gone), .spent = .{ .at = a.at, .how = .returned } };
                    if (a.resources.items[r].param != null) {
                        if (by_value and part == v and a.resources.items[r].path.len == 0 and state.flags.eql(.initOne(.held))) {
                            // `return self;`: a copy, and what it is a copy of
                            // stays as good.
                            try a.handsOver(part, v, a.resources.items[r]);
                        } else if (by_value and part == v and a.resources.items[r].path.len == 0) {
                            try a.gives(part, v, false, false);
                            try a.setResource(r, gone);
                        } else if (state.flags.contains(.out)) {
                            given = try unite(a.arena, given, try single(a.arena, r));
                            if (try a.releases(a.resources.items[r].cell)) try a.gives(part, v, false, false) else try a.handsOver(part, v, a.resources.items[r]);
                            if (!has(a.emptied.items, r)) try a.emptied.append(a.arena, r);
                        } else {
                            // The result has what the caller gave, and frees it
                            // if it does.
                            if (part != v and state.flags.contains(.held) and !hasName(a.resources.items[r].path, "*") and try a.releases(part)) try a.handsOver(part, v, a.resources.items[r]);
                            try a.record(&a.from, &.{.{ .root = .{ .resource = r }, .path = &.{} }}, .{}, path);
                        }
                        continue;
                    }
                    if (state.flags.contains(.live) or state.flags.contains(.idle)) {
                        // A value with a `deinit` owns its fields.
                        if (part == v or !try a.ownedField(part) and !try a.sharedIn(part, v, r)) try a.gives(part, v, !state.flags.contains(.live), has(a.s.doubted, r));
                        try a.setResource(r, gone);
                    }
                }
                // A slice of all or a part of what this function made.
                for (s.loans) |l| for (a.pointees(l)) |t| {
                    if (a.loans.items[l].region or t.root != .resource or t.far or t.path.len > 0) continue;
                    const r = t.root.resource;
                    if (a.resources.items[r].param != null or a.resources.items[r].kind == .value or !a.resource(r).flags.contains(.live)) continue;
                    try a.gives(part, v, false, has(a.s.doubted, r));
                    try a.setResource(r, .{ .flags = .initOne(.gone), .spent = .{ .at = a.at, .how = .returned } });
                };
                for (try unite(a.arena, s.loans, s.holds)) |l| {
                    var others: std.ArrayList(Target) = .empty;
                    for (a.pointees(l)) |t| if (t.root != .resource or !has(given, t.root.resource)) try others.append(a.arena, t);
                    try a.record(&a.from, others.items, .{ .region = a.loans.items[l].region, .maybe = a.loans.items[l].maybe }, path);
                }
            }
        };
        if (!a.exits) return;
        const list = if (failure) &a.err else &a.ok;
        for (a.resources.items, 0..) |known, i| {
            if (known.param == null) continue;
            const r: u32 = @intCast(i);
            while (list.items.len <= r) try list.append(a.arena, .empty);
            const flags = a.resource(r).flags;
            if (a.resource(r).spent) |spent| if (spent.maybe) {
                a.inherited = try unite(a.arena, a.inherited, try single(a.arena, r));
            };
            list.items[r].setUnion(if (isUsedUp(flags) and try a.isAnother(r)) .initOne(.replaced) else flags);
        }
    }

    /// Whether the last pointer that leads to `c` is memory that this function
    /// made. Provisional name.
    fn inOwn(a: *Analysis, c: Cell) Allocator.Error!bool {
        var at = c;
        while (!std.mem.eql(u8, a.info(at).part, "*")) at = a.info(at).parent orelse return false;
        const own = (try a.cell(a.info(at).parent orelse return false)).own;
        for (own) |r| if (a.resources.items[r].param != null) return false;
        return own.len > 0;
    }

    /// Whether another part of `v`, a value with a `deinit`, holds the
    /// resource `r` that its part `part` is: the `deinit` may free it there.
    fn sharedIn(a: *Analysis, part: Cell, v: Cell, r: u32) Allocator.Error!bool {
        if (a.info(part).deinit == null) return false;
        for (try a.ownParts(v)) |other| {
            if (a.touches(other, part)) continue;
            const s = try a.cell(other);
            for (try unite(a.arena, s.loans, s.holds)) |l| for (a.pointees(l)) |t| {
                if (std.meta.eql(t.root, .{ .resource = r }) and t.path.len == 0) return true;
            };
        }
        return false;
    }

    /// The caller owns the part `part` of the result `v`, or may if `maybe`.
    fn gives(a: *Analysis, part: Cell, v: Cell, idle: bool, maybe: bool) Allocator.Error!void {
        const path = try a.partPath(part, v);
        for (a.owned.items) |*known| if (samePath(known.path, path)) {
            known.maybe = known.maybe and maybe;
            known.idle = known.idle and idle;
            known.was = null;
            return;
        };
        try a.owned.append(a.solver.state_arena, .{ .path = try copyPath(a.solver.state_arena, path), .idle = idle, .maybe = maybe, .deinit = a.info(part).deinit });
    }

    /// The caller owns the part `part` of the result `v` if it owned the
    /// part of a parameter that `known` is.
    fn handsOver(a: *Analysis, part: Cell, v: Cell, known: Resource) Allocator.Error!void {
        const path = try a.partPath(part, v);
        for (a.owned.items) |other| if (samePath(other.path, path)) return;
        const arena = a.solver.state_arena;
        try a.owned.append(arena, .{ .path = try copyPath(arena, path), .idle = false, .deinit = a.info(part).deinit, .was = .{ .param = known.param.?, .path = try copyPath(arena, known.path) } });
    }

    /// Whether the type that the cell `c` is a field of may free the field,
    /// so that the field owns what it points at.
    fn releases(a: *Analysis, c: Cell) Allocator.Error!bool {
        if (try a.ownedField(c)) return true;
        var at = c;
        while (a.info(at).parent) |parent| : (at = parent) {
            const i = a.info(at);
            if (std.mem.eql(u8, i.part, "*")) return false;
            if (i.deinit) |key| if (a.solver.summaryOf(key) == null) return true;
        }
        return false;
    }

    /// The names that lead from `v` to its part `part`.
    fn partPath(a: *Analysis, part: Cell, v: Cell) Allocator.Error!Path {
        var path: std.ArrayList([]const u8) = .empty;
        var at = part;
        while (at != v) : (at = a.info(at).parent.?) try path.insert(a.arena, 0, a.info(at).part);
        return path.items;
    }

    /// Checks what the contract says about the parameters that the result
    /// may point into, or that it need not say it. What an arena made is
    /// left out: it is new.
    fn sources(a: *Analysis) Allocator.Error!void {
        var from: Set = &.{};
        for (a.from.items) |m| if (!m.region and !m.maybe and !hasName(m.holder, "*")) {
            from = try unite(a.arena, from, try single(a.arena, m.param));
        };
        const lines = a.flow.borrows;
        if (lines.len > 0) {
            a.at = lines[0].at;
            for (from) |p| {
                for (lines) |line| {
                    if (line.param == p) break;
                } else _ = try a.report("cannot prove that the result borrows from '{s}': it may point into '{s}'", .{ a.paramName(lines[0].param), a.paramName(p) });
            }
            return;
        }
        if (from.len < 2 or !a.flow.points) return;
        a.at = a.flow.at;
        const first = a.paramName(from[0]);
        const second = a.paramName(from[1]);
        // Callers count both.
        if (try a.report("the result of '{s}' may point into '{s}' or '{s}': say which with '//@ ensures |r| borrows(r, {s})' or '//@ ensures |r| borrows(r, {s})', or both", .{ a.flow.name, first, second, first, second })) a.messages.?.items[a.messages.?.items.len - 1].doubt = true;
    }

    fn paramName(a: *Analysis, param: u32) []const u8 {
        return a.info(a.flow.params[param] orelse return "?").name;
    }

    fn summary(a: *Analysis) Allocator.Error!Summary {
        const arena = a.solver.state_arena;
        const params = a.flow.params.len;
        const ok = try a.arena.alloc(std.ArrayList(Path), params);
        const err = try a.arena.alloc(std.ArrayList(Path), params);
        @memset(ok, .empty);
        @memset(err, .empty);
        const some = try a.arena.alloc(std.ArrayList(Path), params);
        @memset(some, .empty);
        const deinit = std.mem.eql(u8, a.flow.name, "deinit");
        for (a.resources.items, 0..) |known, r| {
            const p = known.param orelse continue;
            for ([_][]const Flags{ a.ok.items, a.err.items }, [_]*std.ArrayList(Path){ &ok[p], &err[p] }) |exits, out| {
                if (r >= exits.len or !isUsedUp(exits[r])) continue;
                try out.append(arena, try copyPath(arena, known.path));
                if (!(exits[r].contains(.held) or exits[r].contains(.replaced) or exits[r].contains(.out))) continue;
                if (!hasPath(some[p].items, known.path)) try some[p].append(arena, try copyPath(arena, known.path));
                if (deinit or has(a.inherited, @intCast(r))) continue;
                a.at = a.flow.at;
                // The code around the call may know what decides it.
                if (!try a.report("'{s}' uses up '{s}' on some paths only, so its caller may not know who owns it", .{ a.flow.name, known.name })) continue;
                a.messages.?.items[a.messages.?.items.len - 1].doubt = true;
            }
        }
        if (a.messages != null) try a.sources();
        const uses = try arena.alloc(Use, params);
        std.mem.sort(Memory, a.changes.items, {}, Memory.less);
        std.mem.sort(Memory, a.from.items, {}, Memory.less);
        for (uses, ok, err, some, a.kept, 0..) |*to, x, y, z, kept, p| {
            const arena_ = for (a.resources.items, 0..) |known, i| {
                if (known.param != null and known.param.? == p and i < a.ok.items.len and isUsedUp(a.ok.items[i]) and a.info(known.cell).arena) break true;
            } else false;
            std.mem.sort(Path, x.items, {}, lessPath);
            std.mem.sort(Path, y.items, {}, lessPath);
            std.mem.sort(Path, z.items, {}, lessPath);
            var changes: std.ArrayList(Memory) = .empty;
            for (a.changes.items) |m| if (m.param == p) try changes.append(arena, m);
            std.mem.sort(Memory, kept.items, {}, Memory.less);
            var emptied: std.ArrayList(Path) = .empty;
            for (a.emptied.items) |part| {
                if (a.resources.items[part].param.? == p) try emptied.append(arena, try copyPath(arena, a.resources.items[part].path));
            }
            std.mem.sort(Path, emptied.items, {}, lessPath);
            var grown: std.ArrayList(Path) = .empty;
            for (a.grown.items) |g| if (g.param == p) try grown.append(arena, g.path);
            std.mem.sort(Path, grown.items, {}, lessPath);
            const keeps_some = kept.items.len > 0 and for (a.resources.items, 0..) |known, i| {
                if (known.param != null and known.param.? == p and known.path.len == 0 and i < a.ok.items.len and a.ok.items[i].contains(.held) and a.ok.items[i].contains(.lent)) break true;
            } else false;
            to.* = .{ .keeps_some = keeps_some, .leads = a.leading_params >> @intCast(@min(p, 63)) & 1 != 0, .arena = arena_, .lost = a.lost_params >> @intCast(@min(p, 63)) & 1 != 0, .ok = x.items, .err = y.items, .some = z.items, .kept = kept.items, .changes = changes.items, .emptied = emptied.items, .grown = grown.items };
        }
        std.mem.sort(Owned, a.owned.items, {}, Owned.less);
        return .{ .uses = uses, .owned = a.owned.items, .from = a.from.items };
    }
};

fn copyPath(arena: Allocator, path: Path) Allocator.Error!Path {
    const out = try arena.dupe([]const u8, path);
    for (out) |*part| part.* = try arena.dupe(u8, part.*);
    return out;
}

fn lessPath(_: void, a: Path, b: Path) bool {
    for (a[0..@min(a.len, b.len)], b[0..@min(a.len, b.len)]) |x, y| switch (std.mem.order(u8, x, y)) {
        .lt => return true,
        .gt => return false,
        .eq => {},
    };
    return a.len < b.len;
}

/// Whether some place is in both `a` and `b`.
fn meets(a: []const Target, b: []const Target) bool {
    return meeting(a, b, false) != null;
}

/// The first of `a` that has a place in common with `b`. What `far` ones
/// are goes only with all that `b` leads to, if `all`.
fn meeting(a: []const Target, b: []const Target, all: bool) ?Target {
    for (a) |t| {
        if (t.far and !all) continue;
        for (b) |u| if (!u.far and std.meta.eql(t.root, u.root) and overlap(t.path, u.path)) return t;
    }
    return null;
}

/// The first of `a` that is a part of one of `b`.
fn partOf(a: []const Target, b: []const Target) ?Target {
    for (a) |t| for (b) |u| {
        if (!t.far and !u.far and std.meta.eql(t.root, u.root) and u.path.len <= t.path.len and samePath(u.path, t.path[0..u.path.len])) return t;
    };
    return null;
}
