//! The zct command line.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const files = @import("files.zig");
const source = @import("source.zig");
const annotations = @import("annotations.zig");
const translate = @import("translate.zig");
const ownership = @import("ownership.zig");
const timing = @import("timing.zig");
const escalation = @import("escalation.zig");
const digest = @import("digest.zig");
const suggest = @import("suggest.zig");
const record = @import("inet/record.zig");
const build_options = @import("build_options");

/// The process exit status.
pub const Status = enum(u8) {
    /// zct reported no error.
    ok = 0,
    /// zct reported at least one error in the checked code.
    errors = 1,
    /// zct could not run, such as for a bad argument or an unreadable path.
    cannot_run = 2,
};

const usage =
    \\usage: zct check [--borrows error|warning] [--doubts count|note|error] [--expect-digest <file>] [--jobs <n>] [--module <name>=<path>]... [--zig-lib-dir <path>] <paths...>
    \\       zct suggest [--borrows error|warning] [--jobs <n>] [--module <name>=<path>]... [--zig-lib-dir <path>] <paths...>
    \\       zct laws [--module <name>=<path>]... <paths...>
    \\
;

/// A named import passed as `--module <name>=<path>`. Provisional name.
const Module = struct { name: []const u8, path: []const u8 };

/// A file zct reads in a run: one it was given, a module, or one that a
/// relative `@import` names. Provisional name.
const Loaded = struct {
    /// The path as given, or as resolved from the importing file's.
    path: []const u8,
    text: [:0]const u8,
    /// The path that the laws digest gives the file, which does not depend
    /// on where the project is. Provisional name.
    label: []const u8,
    tree: std.zig.Ast = undefined,
    /// The file's index among the units of the run, if it parses.
    unit: ?u32 = null,
    /// Each `@import` of the file, with the loaded file it names, if zct
    /// has it.
    imports: std.ArrayList(struct { name: []const u8, file: ?u32 }) = .empty,
    messages: std.ArrayList(source.Message) = .empty,
};

/// What zct is asked to do: check the code, suggest preconditions for what
/// it cannot prove, or print what the laws digest covers.
const Command = enum { check, suggest, laws };

/// Runs zct with `args`, the arguments after the program name, resolving
/// paths against `cwd`. What `zct laws` is asked for goes to `stdout`, and
/// every message to `stderr`. `gpa` must be safe to use from several threads.
pub fn run(gpa: Allocator, io: Io, cwd: Io.Dir, args: []const [:0]const u8, stdout: *Io.Writer, stderr: *Io.Writer) (Io.Writer.Error || Allocator.Error)!Status {
    return runAfter(gpa, io, cwd, args, stdout, stderr, escalation.time);
}

/// `run`, which uses more than one thread once checking has taken `alone`.
/// Provisional name.
pub fn runAfter(gpa: Allocator, io: Io, cwd: Io.Dir, args: []const [:0]const u8, stdout: *Io.Writer, stderr: *Io.Writer, alone: Io.Duration) (Io.Writer.Error || Allocator.Error)!Status {
    const command = std.meta.stringToEnum(Command, if (args.len > 0) args[0] else "") orelse {
        try stderr.writeAll(usage);
        return .cannot_run;
    };
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var paths: std.ArrayList([]const u8) = .empty;
    var modules: std.ArrayList(Module) = .empty;
    // The library of the Zig that built zct, which is the project's own
    // where its build builds zct.
    var zig_lib_dir: []const u8 = build_options.zig_lib_dir;
    var digest_path: ?[]const u8 = null;
    var borrows: ownership.Level = .@"error";
    var doubts: ownership.Doubts = .count;
    var jobs: ?usize = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg: []const u8 = args[i];
        if (std.mem.eql(u8, arg, "--zig-lib-dir")) {
            i += 1;
            if (i == args.len) {
                try stderr.writeAll("zct: error: '--zig-lib-dir' needs <path>\n" ++ usage);
                return .cannot_run;
            }
            zig_lib_dir = args[i];
            continue;
        }
        if (command == .check and std.mem.eql(u8, arg, "--expect-digest")) {
            i += 1;
            if (i == args.len) {
                try stderr.writeAll("zct: error: '--expect-digest' needs <file>\n" ++ usage);
                return .cannot_run;
            }
            digest_path = args[i];
            continue;
        }
        if (command != .laws and std.mem.eql(u8, arg, "--borrows")) {
            i += 1;
            borrows = std.meta.stringToEnum(ownership.Level, if (i < args.len) args[i] else "") orelse {
                try stderr.writeAll("zct: error: '--borrows' takes 'error' or 'warning'\n" ++ usage);
                return .cannot_run;
            };
            continue;
        }
        if (command == .check and std.mem.eql(u8, arg, "--doubts")) {
            i += 1;
            doubts = std.meta.stringToEnum(ownership.Doubts, if (i < args.len) args[i] else "") orelse {
                try stderr.writeAll("zct: error: '--doubts' takes 'count', 'note' or 'error'\n" ++ usage);
                return .cannot_run;
            };
            continue;
        }
        if (command != .laws and std.mem.eql(u8, arg, "--jobs")) {
            i += 1;
            jobs = std.fmt.parseInt(usize, if (i < args.len) args[i] else "", 10) catch 0;
            if (jobs == 0) {
                try stderr.writeAll("zct: error: '--jobs' takes a whole number of at least 1\n" ++ usage);
                return .cannot_run;
            }
            continue;
        }
        const value = if (std.mem.eql(u8, arg, "--module")) value: {
            i += 1;
            if (i == args.len) {
                try stderr.writeAll("zct: error: '--module' needs <name>=<path>\n" ++ usage);
                return .cannot_run;
            }
            break :value args[i];
        } else if (std.mem.startsWith(u8, arg, "--module=")) arg["--module=".len..] else {
            if (std.mem.startsWith(u8, arg, "-")) {
                try stderr.print("zct: error: unknown option '{s}'\n" ++ usage, .{arg});
                return .cannot_run;
            }
            try paths.append(arena, arg);
            continue;
        };
        const equals = std.mem.indexOfScalar(u8, value, '=') orelse 0;
        if (equals == 0 or equals == value.len - 1) {
            try stderr.print("zct: error: bad module '{s}', expected <name>=<path>\n" ++ usage, .{value});
            return .cannot_run;
        }
        try modules.append(arena, .{ .name = value[0..equals], .path = value[equals + 1 ..] });
    }
    if (paths.items.len == 0) {
        try stderr.writeAll(usage);
        return .cannot_run;
    }
    const expected: ?digest.Hex = if (digest_path) |path| expected: {
        const text = cwd.readFileAlloc(io, path, arena, .unlimited) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ path, err });
                return .cannot_run;
            },
        };
        break :expected digest.parse(text) orelse {
            try stderr.print("zct: error: '{s}' holds no laws digest: expected the last line that 'zct laws' prints\n", .{path});
            return .cannot_run;
        };
    } else null;
    var failed_path: []const u8 = "";
    const found = files.collect(arena, io, cwd, paths.items, &failed_path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ failed_path, err });
            return .cannot_run;
        },
    };
    var loader: Loader = .{ .arena = arena, .io = io, .cwd = cwd };
    loader.root = commonRoot(arena, io, cwd, paths.items) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try stderr.print("zct: error: cannot find the folder of '{s}': {t}\n", .{ paths.items[0], err });
            return .cannot_run;
        },
    };
    for (found) |path| _ = loader.load(path, std.fs.path.basename(path)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ path, err });
            return .cannot_run;
        },
    };
    var named: std.StringArrayHashMapUnmanaged(u32) = .empty;
    for (modules.items) |module| {
        const entry = try named.getOrPut(arena, module.name);
        if (entry.found_existing) {
            try stderr.print("zct: error: module '{s}' given twice\n", .{module.name});
            return .cannot_run;
        }
        entry.value_ptr.* = loader.load(module.path, try std.fmt.allocPrint(arena, "module {s}/{s}", .{ module.name, std.fs.path.basename(module.path) })) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ module.path, err });
                return .cannot_run;
            },
        };
    }
    var status: Status = .ok;
    // Parsing a file may load the files it imports, after it.
    var units: translate.Units = .{ .arena = arena, .io = io };
    var unit_files: std.ArrayList(u32) = .empty;
    var file: u32 = 0;
    while (file < loader.loaded.items.len) : (file += 1) {
        const outer = timing.enter(.parse);
        defer timing.leave(outer);
        const loaded = &loader.loaded.items[file];
        loaded.tree = try std.zig.Ast.parse(arena, loaded.text, .{});
        if (loaded.tree.errors.len > 0) {
            try source.appendParseError(arena, loaded.tree, 0, loaded.text.len, &loaded.messages);
            continue;
        }
        const blocks = try annotations.scan(arena, loaded.tree, &loaded.messages);
        loaded.unit = @intCast(units.list.items.len);
        try units.list.append(arena, .{ .tree = loaded.tree, .blocks = blocks, .containers = try translate.containersOf(arena, loaded.tree), .operators = try translate.operatorsOf(arena, loaded.tree), .rules = try translate.rulesIn(arena, loaded.tree, blocks, loaded.unit.?) });
        try unit_files.append(arena, file);
        const tree = loaded.tree;
        for (0..tree.tokens.len -| 3) |t_| {
            const token: std.zig.Ast.TokenIndex = @intCast(t_);
            if (tree.tokenTag(token) != .builtin or !std.mem.eql(u8, tree.tokenSlice(token), "@import")) continue;
            // The file parsed, so `(` follows.
            if (tree.tokenTag(token + 2) != .string_literal or tree.tokenTag(token + 3) != .r_paren) continue;
            const name = translate.importString(tree.tokenSlice(token + 2));
            const imported: ?u32 = if (std.mem.endsWith(u8, name, ".zig")) imported: {
                const importer = loader.loaded.items[file];
                const path = try std.fs.path.resolve(arena, &.{ std.fs.path.dirname(importer.path) orelse ".", name });
                const label = try std.fs.path.resolve(arena, &.{ std.fs.path.dirname(importer.label) orelse ".", name });
                break :imported loader.load(path, label) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => {
                        const text = try std.fmt.allocPrint(arena, "cannot read imported file '{s}': {t}", .{ path, err });
                        try loader.loaded.items[file].messages.append(arena, .{ .kind = .@"error", .offset = tree.tokenStart(token + 2), .text = text });
                        break :imported null;
                    },
                };
            } else named.get(name);
            try loader.loaded.items[file].imports.append(arena, .{ .name = name, .file = imported });
        }
    }
    var std_files: StdFiles = .{ .arena = arena, .io = io, .cwd = cwd, .path = try std.fs.path.join(arena, &.{ zig_lib_dir, "std" }) };
    units.library = .{ .context = &std_files, .read = StdFiles.read };
    // An import of a file that does not parse resolves to nothing.
    for (loader.loaded.items) |loaded| {
        const unit = loaded.unit orelse continue;
        const imports = try arena.alloc(translate.Import, loaded.imports.items.len);
        for (loaded.imports.items, imports) |import, *to| {
            to.* = .{ .name = import.name, .unit = if (import.file) |f| loader.loaded.items[f].unit else null };
        }
        units.list.items[unit].imports = imports;
    }
    var broken = false;
    var covered: std.ArrayList(digest.File) = .empty;
    for (loader.loaded.items) |loaded| {
        if (loaded.unit) |unit| try covered.append(arena, .{ .path = loaded.label, .unit = unit });
        for (loaded.messages.items) |message| {
            if (message.kind == .@"error") broken = true;
        }
    }
    var text: std.ArrayList(u8) = .empty;
    const computed = try digest.compute(gpa, arena, &units, covered.items, &text);
    if (command != .check) {
        // The digest of files with an error could leave out part of a law,
        // and zct suggests nothing for a file that does not parse.
        if (broken) {
            for (loader.loaded.items) |loaded| {
                try source.sortByLocation(arena, loaded.messages.items);
                for (loaded.messages.items) |message| try source.write(stderr, loaded.path, loaded.text, message);
            }
            if (command == .laws) return .errors;
        }
    }
    if (command == .laws) {
        try stdout.print("{s}{s}" ++ digest.label ++ "{s}\n", .{ text.items, if (text.items.len > 0) "\n" else "", computed });
        return .ok;
    }
    var checked: u32 = 0;
    var laws: u32 = 0;
    var trusted: u32 = 0;
    var unchecked_calls: u32 = 0;
    var calls_from_unchecked: u32 = 0;
    var unchecked_operations: u32 = 0;
    var rule_writers: u32 = 0;
    // The summary notes of every file, such as each trusted function,
    // printed after all other messages, each once: two files may name the
    // same unchecked function of a third.
    const Note = struct { file: u32, message: source.Message };
    var notes: std.ArrayList(Note) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    const checked_files = try arena.alloc(translate.Checked, unit_files.items.len);
    for (unit_files.items, checked_files, 0..) |index, *to, unit| to.* = .{ .unit = @intCast(unit), .messages = loader.loaded.items[index].messages };
    // The recorder of the normalizer's terms has one state for all threads.
    const threads = if (record.enabled) 1 else jobs orelse std.Thread.getCpuCount() catch 1;
    const workers: escalation.Escalation = .init(io, threads, alone);
    {
        const outer = timing.enter(.translate);
        defer timing.leave(outer);
        try translate.checkFiles(gpa, arena, &units, checked_files, workers);
    }
    for (unit_files.items, checked_files) |own, file_| {
        loader.loaded.items[own].messages = file_.messages;
        const summary = file_.summary;
        checked += summary.checked;
        laws += summary.laws;
        trusted += summary.trusted;
        unchecked_calls += summary.unchecked_calls;
        calls_from_unchecked += summary.calls_from_unchecked;
        unchecked_operations += summary.unchecked_operations;
        rule_writers += summary.rule_writers;
        for (summary.notes.items) |message| {
            const in: u32 = if (message.unit) |u| unit_files.items[u] else own;
            const key = try std.fmt.allocPrint(arena, "{d}:{d}:{s}", .{ in, message.offset, message.text });
            if ((try seen.getOrPut(arena, key)).found_existing) continue;
            try notes.append(arena, .{ .file = in, .message = message });
        }
    }
    // What a function does with what it is given shows only in the whole run.
    const analyzed = try arena.alloc(ownership.File, unit_files.items.len);
    for (unit_files.items, units.list.items[0..analyzed.len], analyzed) |index, unit, *to| {
        to.* = .{ .tree = unit.tree, .blocks = unit.blocks, .messages = &loader.loaded.items[index].messages };
    }
    const rest = try ownership.solve(gpa, arena, units.flows.items, analyzed, borrows, doubts);
    if (command == .suggest) {
        const suggested = try suggest.suggest(gpa, arena, &units, checked_files, workers);
        var errors: usize = 0;
        for (loader.loaded.items) |loaded| for (loaded.messages.items) |message| {
            errors += @intFromBool(message.kind == .@"error");
        };
        for (suggested.messages, unit_files.items) |list, own| {
            try source.sortByLocation(arena, list.items);
            for (list.items) |message| {
                const in = loader.loaded.items[if (message.unit) |u| unit_files.items[u] else own];
                try source.write(stderr, in.path, in.text, message);
            }
        }
        const left = errors - suggested.removed;
        try stderr.print("zct: {d} suggestion{s}, {d} error{s} without one\n", .{ suggested.count, if (suggested.count == 1) "" else "s", left, if (left == 1) "" else "s" });
        return .ok;
    }
    for (loader.loaded.items) |loaded| {
        try source.sortByLocation(arena, loaded.messages.items);
        for (loaded.messages.items) |message| {
            const in = if (message.unit) |u| loader.loaded.items[unit_files.items[u]] else loaded;
            try source.write(stderr, in.path, in.text, message);
            if (message.kind == .@"error") status = .errors;
        }
    }
    var gaps: u32 = 0;
    for (try ownership.gaps(arena, units.flows.items)) |message| {
        const in = unit_files.items[message.unit.?];
        gaps += 1;
        try notes.append(arena, .{ .file = in, .message = message });
    }
    for (rest.notes) |message| try notes.append(arena, .{ .file = unit_files.items[message.unit.?], .message = message });
    for (notes.items) |note| {
        const in = loader.loaded.items[note.file];
        try source.write(stderr, in.path, in.text, note.message);
    }
    if (expected) |stored| if (!broken and !std.mem.eql(u8, &stored, &computed)) {
        status = .errors;
        try stderr.print("zct: error: the laws or contracts changed: '{s}' holds {s}, and the code has {s}\n", .{ digest_path.?, stored, computed });
        try stderr.print("zct: note: if a person meant the change, review what 'zct laws' prints and save its last line in '{s}'\n", .{digest_path.?});
    };
    try stderr.print("zct: {d} function{s} checked, {d} law{s} proven, {d} trusted, {d} unchecked call{s}, {d} call{s} from unchecked code", .{
        checked,
        if (checked == 1) "" else "s",
        laws,
        if (laws == 1) "" else "s",
        trusted,
        unchecked_calls,
        if (unchecked_calls == 1) "" else "s",
        calls_from_unchecked,
        if (calls_from_unchecked == 1) "" else "s",
    });
    if (unchecked_operations > 0) try stderr.print(", {d} unchecked operation{s}", .{ unchecked_operations, if (unchecked_operations == 1) "" else "s" });
    if (rule_writers > 0) try stderr.print(", {d} unchecked rule writer{s}", .{ rule_writers, if (rule_writers == 1) "" else "s" });
    if (rest.conflicts > 0) try stderr.print(", {d} ignored borrow conflict{s}", .{ rest.conflicts, if (rest.conflicts == 1) "" else "s" });
    if (rest.doubts > 0) try stderr.print(", {d} doubt{s}{s}", .{ rest.doubts, if (rest.doubts == 1) "" else "s", if (doubts == .count) " (list with --doubts note)" else "" });
    try stderr.print(", {d} ownership gap{s}, " ++ digest.label ++ "{s}\n", .{ gaps, if (gaps == 1) "" else "s", computed[0..8] });
    return status;
}

/// The real path of the closest folder that holds all of `paths`, where a
/// folder given holds itself.
fn commonRoot(arena: Allocator, io: Io, cwd: Io.Dir, paths: []const []const u8) (Io.Dir.RealPathFileAllocError || Io.Dir.StatFileError)![]const u8 {
    var root: ?[]const u8 = null;
    for (paths) |path| {
        const real = try cwd.realPathFileAlloc(io, path, arena);
        var folder: []const u8 = real;
        if ((try cwd.statFile(io, path, .{})).kind != .directory) folder = std.fs.path.dirname(real) orelse real;
        const so_far = root orelse {
            root = folder;
            continue;
        };
        var common = so_far;
        while (within(common, folder) == null) common = std.fs.path.dirname(common) orelse break;
        root = common;
    }
    return root.?;
}

/// The path of `path` from `folder`, if it is in it. Both are absolute.
fn within(folder: []const u8, path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, path, folder)) return null;
    const rest = path[folder.len..];
    if (rest.len == 0 or std.fs.path.isSep(folder[folder.len - 1])) return rest;
    return if (std.fs.path.isSep(rest[0])) rest[1..] else null;
}

/// Reads each file of a run once, however many paths name it.
/// Provisional name.
const Loader = struct {
    arena: Allocator,
    io: Io,
    cwd: Io.Dir,
    /// The real path of the folder that holds every path given.
    root: []const u8 = "",
    loaded: std.ArrayList(Loaded) = .empty,
    /// The index of each loaded file, by its real path.
    by_real_path: std.StringHashMapUnmanaged(u32) = .empty,

    /// The index of the file at `path`, read now if it is new. Outside the
    /// folder `root` the laws digest calls it `label`.
    fn load(l: *Loader, path: []const u8, label: []const u8) (Io.Dir.RealPathFileAllocError || Io.Dir.ReadFileAllocError)!u32 {
        const real = try l.cwd.realPathFileAlloc(l.io, path, l.arena);
        const entry = try l.by_real_path.getOrPut(l.arena, real);
        if (entry.found_existing) return entry.value_ptr.*;
        errdefer _ = l.by_real_path.remove(real);
        const text = try l.cwd.readFileAllocOptions(l.io, path, l.arena, .unlimited, .of(u8), 0);
        entry.value_ptr.* = @intCast(l.loaded.items.len);
        try l.loaded.append(l.arena, .{ .path = path, .text = text, .label = within(l.root, real) orelse label });
        return entry.value_ptr.*;
    }
};

/// The source of the standard library, in the directory `path`.
/// Provisional name.
const StdFiles = struct {
    arena: Allocator,
    io: Io,
    cwd: Io.Dir,
    path: []const u8,

    fn read(context: *anyopaque, path: []const u8) Allocator.Error!?[:0]const u8 {
        const self: *StdFiles = @ptrCast(@alignCast(context));
        const whole = try std.fs.path.join(self.arena, &.{ self.path, path });
        return self.cwd.readFileAllocOptions(self.io, whole, self.arena, .unlimited, .of(u8), 0) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => null,
        };
    }
};

const testing = std.testing;

/// Runs zct with `args` in a directory holding `src/sub/a.zig`, empty,
/// `bad.zig`, which does not parse, `trust.zig`, with a checked and a
/// trusted function, and `once.zig`, whose checked function calls an
/// unchecked one. Expects `expected`, and a stderr that is `stderr_part`
/// when `whole` and holds it otherwise.
fn expectRun(expected: Status, args: []const [:0]const u8, whole: bool, stderr_part: []const u8) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "src/sub");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "src/sub/a.zig", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.zig", .data = "const a = ;\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "trust.zig", .data = "//@ check\nfn f(a: u8) u8 {\n    return a + 1;\n}\n//@ trusted\nfn g() void {}\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "once.zig", .data = "fn h(a: u8) u8 {\n    return a;\n}\n//@ check\nfn f(a: u8) u8 {\n    return h(a);\n}\n" });
    var stdout: Io.Writer.Allocating = .init(testing.allocator);
    defer stdout.deinit();
    var stderr: Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();

    const status = try run(testing.allocator, testing.io, tmp.dir, args, &stdout.writer, &stderr.writer);

    try testing.expectEqual(expected, status);
    if (whole) {
        try testing.expectEqualStrings(stderr_part, comparable(&stderr, stderr_part));
    } else if (std.mem.indexOf(u8, stderr.written(), stderr_part) == null) {
        std.debug.print("stderr lacks '{s}':\n{s}\n", .{ stderr_part, stderr.written() });
        return error.TestExpectedStderr;
    }
}

/// `stderr` as a test that expects `expected` compares it: without the laws
/// digest that ends the summary, unless the test expects one.
fn comparable(stderr: *Io.Writer.Allocating, expected: []const u8) []const u8 {
    const digested = ", " ++ digest.label;
    if (std.mem.indexOf(u8, expected, digested) == null) {
        if (std.mem.lastIndexOf(u8, stderr.written(), digested)) |i| {
            stderr.shrinkRetainingCapacity(i);
            stderr.writer.writeByte('\n') catch unreachable;
        }
    }
    return stderr.written();
}

test "check on a directory exits 0 and prints only the summary" {
    try expectRun(.ok, &.{ "check", "src" }, true, "zct: 0 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps, laws digest af1349b9\n");
}

test "check on a file that does not parse exits 1 with the parse error" {
    try expectRun(.errors, &.{ "check", "src", "bad.zig" }, false, "bad.zig:1:11: error: expected expression, found ';'\n");
}

test "trust notes follow the other messages of every file, and the summary ends the output" {
    try expectRun(.errors, &.{ "check", "trust.zig", "bad.zig" }, true,
        \\bad.zig:1:11: error: expected expression, found ';'
        \\trust.zig:3:14: error: cannot prove a + 1 <= 255 (u8 overflow)
        \\trust.zig:3:14: note: known facts: a >= 0, a <= 255
        \\trust.zig:3:14: note: the facts allow a = 255
        \\trust.zig:3:14: note: to fix: assert a bound at the start of the function, or use '+%'
        \\trust.zig:6:1: note: 'g' is trusted: zct does not check its body
        \\zct: 1 function checked, 0 laws proven, 1 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "the summary counts a single unchecked call in the singular" {
    try expectRun(.ok, &.{ "check", "once.zig" }, true,
        \\once.zig:1:1: note: 'h' is unchecked: zct assumes only its signature where checked code calls it
        \\zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "check on a missing path exits 2 and names the path" {
    try expectRun(.cannot_run, &.{ "check", "src", "missing.zig" }, false, "'missing.zig'");
}

test "bad arguments exit 2 with the usage" {
    try expectRun(.cannot_run, &.{}, true, usage);
    try expectRun(.cannot_run, &.{"check"}, true, usage);
    try expectRun(.cannot_run, &.{ "chek", "src" }, true, usage);
    try expectRun(.cannot_run, &.{ "check", "--frobnicate", "src" }, false, "'--frobnicate'");
}

/// Runs zct with `args` in a directory holding `sources`, each a path and
/// its contents, and expects `expected` and a stderr that is `stderr_whole`.
fn expectFiles(sources: []const [2][]const u8, expected: Status, args: []const [:0]const u8, stderr_whole: []const u8) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSources(tmp.dir, sources);
    var stdout: Io.Writer.Allocating = .init(testing.allocator);
    defer stdout.deinit();
    var stderr: Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();

    const status = try run(testing.allocator, testing.io, tmp.dir, args, &stdout.writer, &stderr.writer);

    try testing.expectEqualStrings(stderr_whole, comparable(&stderr, stderr_whole));
    try testing.expectEqual(expected, status);
}

/// What zct prints before the summary for `sources`, checked in their order.
fn messagesOf(arena: Allocator, sources: []const [2][:0]const u8) ![]const u8 {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var args: std.ArrayList([:0]const u8) = .empty;
    try args.append(arena, "check");
    for (sources) |s| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = s[0], .data = s[1] });
        try args.append(arena, s[0]);
    }
    var stdout: Io.Writer.Allocating = .init(arena);
    var stderr: Io.Writer.Allocating = .init(arena);
    _ = try run(testing.allocator, testing.io, tmp.dir, args.items, &stdout.writer, &stderr.writer);
    return stderr.written()[0..std.mem.lastIndexOf(u8, stderr.written(), "zct: ").?];
}

fn repeated(arena: Allocator, text: []const u8, n: usize) ![]const u8 {
    const out = try arena.alloc([]const u8, n);
    @memset(out, text);
    return std.mem.concat(arena, u8, out);
}

test "a function's messages are the same alone and after larger functions and files" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const small =
        \\//@ check
        \\fn get(xs: []const u8, i: usize) u8 {
        \\    return xs[i];
        \\}
        \\//@ check
        \\fn next(n: u32) u32 {
        \\    if (n > 7) return n;
        \\    return n + 1;
        \\}
        \\//@ check
        \\fn sum(a: u8, b: u8) u8 {
        \\    if (a > 100) return 0;
        \\    return a + b;
        \\}
        \\
    ;
    // These have no error.
    const large = try std.mem.concatWithSentinel(arena.allocator(), u8, &.{
        "//@ check\nfn large(xs: []u8, n: u32) u32 {\n    var x = n;\n",
        try repeated(arena.allocator(), "    if (x < xs.len) xs[x] = 1;\n    x = x / 3 +% n;\n", 20),
        "    return x;\n}\n//@ check\nfn other(n: u8) u32 {\n    var x: u32 = n;\n",
        try repeated(arena.allocator(), "    x = @min(x + 1, 300);\n", 20),
        "    return x;\n}\n",
    }, 0);
    const above = try repeated(arena.allocator(), "\n", std.mem.count(u8, large, "\n"));

    const alone = try messagesOf(arena.allocator(), &.{.{ "small.zig", small }});
    try testing.expectEqual(2, std.mem.count(u8, alone, ": error: "));
    try testing.expectEqualStrings(alone, try messagesOf(arena.allocator(), &.{ .{ "large.zig", large }, .{ "small.zig", small } }));
    const lower = try messagesOf(arena.allocator(), &.{.{ "small.zig", try std.mem.concatWithSentinel(arena.allocator(), u8, &.{ above, small }, 0) }});
    try testing.expectEqualStrings(lower, try messagesOf(arena.allocator(), &.{.{ "small.zig", try std.mem.concatWithSentinel(arena.allocator(), u8, &.{ large, small }, 0) }}));
}

/// A file with a checked function whose precondition is `a < 10`, and an
/// unchecked one.
const util_zig: [2][]const u8 = .{
    "lib/util.zig",
    \\const std = @import("std");
    \\const assert = std.debug.assert;
    \\
    \\//@ check
    \\pub fn small(a: u8) u8 {
    \\    assert(a < 10);
    \\    return a + 1;
    \\}
    \\
    \\pub fn loose(a: u8) u8 {
    \\    return a;
    \\}
    \\
};

test "functions that ask for more instances than there may be get the error at the same call on any number of threads" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `first` makes 20 instances of `same`, and `second` 20 others, of which
    // 12 fit. `third` calls only instances that both made.
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, "//@ check\nfn same(comptime T: type, x: T) T {\n    return x;\n}\n");
    for ([_][3]usize{ .{ 1, 21, 1 }, .{ 21, 41, 2 }, .{ 11, 33, 3 } }) |range| {
        try text.print(a, "//@ check\nfn f{d}() void {{\n", .{range[2]});
        for (range[0]..range[1]) |bits| try text.print(a, "    _ = same(u{d}, 0);\n", .{bits});
        try text.appendSlice(a, "}\n");
    }
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zig", .data = text.items });
    for ([_][:0]const u8{ "1", "2", "8" }) |jobs| {
        var stdout: Io.Writer.Allocating = .init(a);
        var stderr: Io.Writer.Allocating = .init(a);
        const status = try runAfter(testing.allocator, testing.io, tmp.dir, &.{ "check", "--jobs", jobs, "a.zig" }, &stdout.writer, &stderr.writer, .zero);
        try testing.expectEqual(.errors, status);
        const found = stderr.written();
        try testing.expect(std.mem.startsWith(u8, found, "a.zig:42:9: error: unsupported construct: call of 'same', which would make more than 32 instances of it\n"));
        try testing.expectEqual(1, std.mem.count(u8, found, ": error: "));
        try testing.expect(std.mem.indexOf(u8, found, "zct: 4 functions checked,") != null);
    }
}

test "an unread default of another file's struct is reported where the struct is used" {
    try expectFiles(&.{
        .{ "src/size.zig", "// A long line, so that no place in the other file is as far in as the default is here.\npub const Size = struct { width: u8, scale: f32 = 1 };\n" },
        .{
            "src/main.zig",
            \\const Size = @import("size.zig").Size;
            \\
            \\//@ check
            \\fn f() u8 {
            \\    const s: Size = .{ .width = 2 };
            \\    return s.width;
            \\}
            \\
        },
    }, .errors, &.{ "check", "src/main.zig" },
        \\src/main.zig:5:5: error: unsupported construct: 'comptime_int' where 'f32' is expected
        \\zct: 1 function checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "zct says when it leaves statements of a long function with unread code out" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { usize, bool }{ .{ 10, false }, .{ 200, true } }) |case| {
        const branches, const cut = case;
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, "//@ check\nfn f(xs: []const u8, n: u8, stop: bool) u8 {\n    var x = xs[0];\n    if (stop) {} else asm volatile (\"\");\n");
        for (0..branches) |i| {
            try text.print(a, "    if (n == {d}) {{\n", .{i});
            for (0..20) |_| try text.appendSlice(a, "        x +%= 1;\n");
            try text.appendSlice(a, "        return x;\n    }\n");
        }
        try text.appendSlice(a, "    return xs[1];\n}\n");
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zig", .data = text.items });
        var stdout: Io.Writer.Allocating = .init(a);
        var stderr: Io.Writer.Allocating = .init(a);
        try testing.expectEqual(.errors, try run(testing.allocator, testing.io, tmp.dir, &.{ "check", "a.zig" }, &stdout.writer, &stderr.writer));
        const found = stderr.written();
        try testing.expectEqual(1, std.mem.count(u8, found, "a.zig:3:15: error: cannot prove 0 < xs.len (index out of bounds)\n"));
        try testing.expectEqual(1, std.mem.count(u8, found, "a.zig:4:23: error: unsupported construct: 'asm'\n"));
        try testing.expectEqual(@intFromBool(cut), std.mem.count(u8, found, "a.zig:2:1: note: zct checked only the first 2000 statements of 'f', counted on each path\n"));
        try testing.expectEqual(@intFromBool(!cut), std.mem.count(u8, found, "error: cannot prove 1 < xs.len (index out of bounds)\n"));
    }
}

test "'--jobs' takes a whole number of at least 1" {
    for ([_][]const [:0]const u8{ &.{ "check", "--jobs", "0", "src" }, &.{ "check", "--jobs", "two", "src" }, &.{ "check", "--jobs", "-1", "src" }, &.{ "check", "src", "--jobs" } }) |args| {
        try expectRun(.cannot_run, args, true, "zct: error: '--jobs' takes a whole number of at least 1\n" ++ usage);
    }
    try expectRun(.ok, &.{ "check", "--jobs", "3", "src" }, false, "zct: 0 functions checked");
}

test "a call through a named module is checked against the callee's precondition" {
    try expectFiles(&.{
        util_zig,
        .{
            "src/main.zig",
            \\const util = @import("util");
            \\
            \\//@ check
            \\fn f() u8 {
            \\    return util.small(20);
            \\}
            \\
        },
    }, .errors, &.{ "check", "--module", "util=lib/util.zig", "src" },
        \\src/main.zig:5:12: error: cannot prove 20 < 10 (precondition)
        \\src/main.zig:5:12: note: no known facts share a variable with the claim
        \\lib/util.zig:6:5: note: precondition of 'small' declared here
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "a relative import resolves from the importing file, each file is read once, and each note is printed once" {
    const main_zig =
        \\const util = @import("../lib/util.zig");
        \\
        \\//@ check
        \\fn f(a: u8) u8 {
        \\    return util.small(3) +% util.loose(a);
        \\}
        \\
    ;
    try expectFiles(&.{ util_zig, .{ "src/a.zig", main_zig }, .{ "src/b.zig", main_zig } }, .ok, &.{ "check", "--module=util=lib/util.zig", "src", "lib" },
        \\lib/util.zig:10:5: note: 'loose' is unchecked: zct assumes only its signature where checked code calls it
        \\zct: 3 functions checked, 0 laws proven, 0 trusted, 2 unchecked calls, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "a call from unchecked code to a checked function with a precondition is a warning, which leaves the exit status 0" {
    try expectFiles(&.{
        .{
            "lib/util.zig",
            \\const std = @import("std");
            \\const assert = std.debug.assert;
            \\
            \\//@ check
            \\pub fn small(a: u8) u8 {
            \\    assert(a < 10);
            \\    return a + 1;
            \\}
            \\
            \\/// Unchecked, so its assert is no precondition zct relies on.
            \\pub fn raw(a: u8) u8 {
            \\    assert(a < 10);
            \\    return a;
            \\}
            \\
        },
        .{
            "src/main.zig",
            \\const util = @import("util");
            \\
            \\fn f(a: u8) u8 {
            \\    return util.small(a) +% util.raw(a);
            \\}
            \\
            \\test "f" {
            \\    _ = util.small(3);
            \\}
            \\
        },
    }, .ok, &.{ "check", "--module", "util=lib/util.zig", "src" },
        \\src/main.zig:4:12: warning: call of 'util.small' from unchecked code: zct does not check its precondition here
        \\zct: 1 function checked, 0 laws proven, 0 trusted, 0 unchecked calls, 1 call from unchecked code, 0 ownership gaps
        \\
    );
}

test "one overflow error and two warnings exit with status 1, each message in the order of its location" {
    try expectFiles(&.{
        util_zig,
        .{
            "src/main.zig",
            \\const util = @import("../lib/util.zig");
            \\
            \\fn h(a: u8) u8 {
            \\    return util.small(a) +% util.small(a +% 1);
            \\}
            \\
            \\//@ check
            \\fn g(a: u8) u8 {
            \\    return a + 1;
            \\}
            \\
        },
    }, .errors, &.{ "check", "src" },
        \\src/main.zig:4:12: warning: call of 'util.small' from unchecked code: zct does not check its precondition here
        \\src/main.zig:4:29: warning: call of 'util.small' from unchecked code: zct does not check its precondition here
        \\src/main.zig:9:14: error: cannot prove a + 1 <= 255 (u8 overflow)
        \\src/main.zig:9:14: note: known facts: a >= 0, a <= 255
        \\src/main.zig:9:14: note: the facts allow a = 255
        \\src/main.zig:9:14: note: to fix: assert a bound at the start of the function, or use '+%'
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 2 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "an import zct cannot read is an error at each import of it, and calls through it are unchecked" {
    try expectFiles(&.{
        .{ "lib/dir.zig/empty.zig", "" },
        .{
            "src/main.zig",
            \\const gone = @import("gone.zig");
            \\const dir = @import("../lib/dir.zig");
            \\const again = @import("../lib/dir.zig");
            \\
            \\//@ check
            \\fn f() void {
            \\    gone.run();
            \\}
            \\
        },
    }, .errors, &.{ "check", "src" },
        \\src/main.zig:1:22: error: cannot read imported file 'src/gone.zig': FileNotFound
        \\src/main.zig:2:21: error: cannot read imported file 'lib/dir.zig': IsDir
        \\src/main.zig:3:23: error: cannot read imported file 'lib/dir.zig': IsDir
        \\src/main.zig:7:5: note: 'gone.run' is unchecked: zct cannot resolve @import("gone.zig"), so it assumes only its result's type where checked code calls it
        \\zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "facts about a call of another file's function name it by its import" {
    try expectFiles(&.{
        .{
            "lib/util.zig",
            \\const std = @import("std");
            \\const assert = std.debug.assert;
            \\
            \\//@ check
            \\//@ ensures |r| r > a
            \\pub fn bump(a: u8) u8 {
            \\    assert(a < 10);
            \\    return a + 1;
            \\}
            \\
        },
        .{
            "src/main.zig",
            \\const std = @import("std");
            \\const assert = std.debug.assert;
            \\const util = @import("../lib/util.zig");
            \\
            \\//@ check
            \\fn g(a: u8) u8 {
            \\    assert(a < 10);
            \\    return util.bump(a) + 250;
            \\}
            \\
        },
    }, .errors, &.{ "check", "src" },
        \\src/main.zig:8:25: error: cannot prove util.bump(a) + 250 <= 255 (u8 overflow)
        \\src/main.zig:8:25: note: known facts: a >= 0, a <= 255, a < 10, util.bump(a) >= 0, util.bump(a) <= 255, a < util.bump(a)
        \\src/main.zig:8:25: note: the facts allow util.bump(a) = 6, a = 0
        \\src/main.zig:8:25: note: to fix: assert a bound at the start of the function, or use '+%'
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "a struct of another file is read there, and a call of a generic function of one is unchecked" {
    try expectFiles(&.{
        .{
            "lib/types.zig",
            \\pub const Pair = struct { a: u8, b: u8 };
            \\
            \\pub fn same(comptime T: type, x: T) T {
            \\    return x;
            \\}
            \\
        },
        .{
            "src/main.zig",
            \\const types = @import("../lib/types.zig");
            \\
            \\//@ check
            \\fn f(p: types.Pair) u8 {
            \\    return p.a;
            \\}
            \\
            \\//@ check
            \\fn g(x: u8) u8 {
            \\    return types.same(u8, x);
            \\}
            \\
        },
    }, .ok, &.{ "check", "src" },
        \\lib/types.zig:3:5: note: 'same' is unchecked: zct assumes only its signature where checked code calls it
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 0 ownership gaps
        \\
    );
}

test "a bad or unreadable module exits 2" {
    try expectRun(.cannot_run, &.{ "check", "--module", "util", "src" }, true, "zct: error: bad module 'util', expected <name>=<path>\n" ++ usage);
    try expectRun(.cannot_run, &.{ "check", "--module==x", "src" }, true, "zct: error: bad module '=x', expected <name>=<path>\n" ++ usage);
    try expectRun(.cannot_run, &.{ "check", "--module", "util=", "src" }, true, "zct: error: bad module 'util=', expected <name>=<path>\n" ++ usage);
    try expectRun(.cannot_run, &.{ "check", "src", "--module" }, true, "zct: error: '--module' needs <name>=<path>\n" ++ usage);
    try expectRun(.cannot_run, &.{ "check", "--module", "util=missing.zig", "src" }, false, "zct: error: cannot read 'missing.zig'");
    try expectRun(.cannot_run, &.{ "check", "--module", "a=trust.zig", "--module", "a=once.zig", "src" }, true, "zct: error: module 'a' given twice\n");
}

test "without the library's source, a result of an unlisted std function is opaque" {
    const sources: []const [2][]const u8 = &.{.{
        "a.zig",
        \\const std = @import("std");
        \\//@ check
        \\fn f(xs: []const u8) usize {
        \\    const n = std.mem.count(u8, xs, "a");
        \\    return n / 2;
        \\}
        \\
    }};
    const note = "a.zig:4:15: note: 'std.mem.count' is unchecked: zct has no contract for it, so it assumes only its result's type where checked code calls it\n";
    const summary = "zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 0 ownership gaps\n";
    try expectFiles(sources, .ok, &.{ "check", "a.zig" }, note ++ summary);
    try expectFiles(sources, .ok, &.{ "check", "--zig-lib-dir", "nowhere", "a.zig" }, note ++
        "a.zig:5:14: note: '@TypeOf(std.mem.count(u8, xs, \"a\"))' is a type zct cannot read, so it assumes that operations on its values do not trap\n" ++
        "a.zig:4:15: note: 'std.mem.count' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments\n" ++
        "zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 1 unchecked operation, 1 ownership gap\n");
    try expectFiles(sources, .cannot_run, &.{ "check", "a.zig", "--zig-lib-dir" }, "zct: error: '--zig-lib-dir' needs <path>\n" ++ usage);
}

/// The digest line that zct prints for `args` in a directory holding
/// `sources`: the last one of `zct laws`. Allocated from the testing
/// allocator, with what comes before it checked to be `covered`, if that is
/// not null.
fn lawsOf(sources: []const [2][]const u8, args: []const [:0]const u8, covered: ?[]const u8) !digest.Hex {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSources(tmp.dir, sources);
    var stdout: Io.Writer.Allocating = .init(testing.allocator);
    defer stdout.deinit();
    var stderr: Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();

    const status = try run(testing.allocator, testing.io, tmp.dir, args, &stdout.writer, &stderr.writer);

    try testing.expectEqualStrings("", stderr.written());
    try testing.expectEqual(.ok, status);
    const line = std.mem.lastIndexOf(u8, stdout.written(), digest.label).?;
    if (covered) |text| try testing.expectEqualStrings(text, stdout.written()[0..line]);
    return digest.parse(stdout.written()[line..]).?;
}

fn writeSources(dir: Io.Dir, sources: []const [2][]const u8) !void {
    for (sources) |s| {
        if (std.fs.path.dirname(s[0])) |parent| try dir.createDirPath(testing.io, parent);
        try dir.writeFile(testing.io, .{ .sub_path = s[0], .data = s[1] });
    }
}

const ruled_zig =
    \\/// Two rules.
    \\//@ invariant |s| s.len <= s.buf.len
    \\//@ invariant |s| s.len < max
    \\pub const Stack = struct {
    \\    buf: []u8,
    \\    len: usize,
    \\
    \\    //@ invariant |p| p.at > 0
    \\    const Place = struct { at: u8 };
    \\
    \\    //@ check
    \\    fn fill(self: *Stack) void {
    \\        //@ invariant self.len >= 0
    \\        while (false) {}
    \\    }
    \\};
    \\const max = 9;
    \\
;

test "zct laws prints the rule of each struct, and the digest changes with it" {
    const before = try lawsOf(&.{.{ "a.zig", ruled_zig }}, &.{ "laws", "a.zig" },
        \\// a.zig
        \\
        \\//@ invariant |s| s.len <= s.buf.len
        \\//@ invariant |s| s.len < max
        \\pub const Stack = struct
        \\
        \\// in Stack
        \\//@ invariant |p| p.at > 0
        \\const Place = struct
        \\
        \\// in Stack
        \\//@ check
        \\fn fill
        \\
        \\
    );
    const Case = struct { old: []const u8, new: []const u8, changes: bool };
    for ([_]Case{
        .{ .old = "s.len <= s.buf.len", .new = "s.len < s.buf.len", .changes = true },
        .{ .old = "//@ invariant |s| s.len < max\n", .new = "", .changes = true },
        .{ .old = "p.at > 0", .new = "p.at > 1", .changes = true },
        .{ .old = "const Place =", .new = "const Spot =", .changes = true },
        // A loop's, layout, and the fields.
        .{ .old = "self.len >= 0", .new = "self.len > 0", .changes = false },
        .{ .old = "//@ invariant |p| p.at > 0", .new = "//@  invariant |p|  p.at>0", .changes = false },
        .{ .old = "    len: usize,\n", .new = "    len: usize,\n    seen: u8,\n", .changes = false },
    }) |case| {
        errdefer std.debug.print("for '{s}' instead of '{s}'\n", .{ case.new, case.old });
        try testing.expectEqual(1, std.mem.count(u8, ruled_zig, case.old));
        const changed = try std.mem.replaceOwned(u8, testing.allocator, ruled_zig, case.old, case.new);
        defer testing.allocator.free(changed);
        const after = try lawsOf(&.{.{ "a.zig", changed }}, &.{ "laws", "a.zig" }, null);
        try testing.expectEqual(case.changes, !std.mem.eql(u8, &before, &after));
    }
}

/// A file with something of each kind that the digest covers or leaves out.
const covered_zig =
    \\//@ check
    \\const std = @import("std");
    \\const assert = std.debug.assert;
    \\
    \\/// Adds one.
    \\//@ ensures |r| r > a
    \\pub fn bump(a: u8) u8 {
    \\    assert(a < 10); // Not too big.
    \\    //@ assert(a < 11);
    \\    const b = a + 1;
    \\    assert(b > 0);
    \\    return b;
    \\}
    \\
    \\//@ ensures |r| r == 0
    \\fn hidden(a: u8) u8 {
    \\    assert(a == 0);
    \\    return a;
    \\}
    \\
    \\//@ spec
    \\fn isSmall(a: u8) bool {
    \\    return a < 10;
    \\}
    \\
    \\const List = struct {
    \\    //@ trusted
    \\    fn raw(
    \\        a: u8,
    \\        b: u8,
    \\    ) u8 {
    \\        assert(a < b);
    \\        return b - a;
    \\    }
    \\};
    \\
    \\//@ law
    \\fn bumpGrows(a: u8, b: u8) void {
    \\    assert(isSmall(a));
    \\    assert(b < a);
    \\    // One step.
    \\    //@ assert(b < 10);
    \\    assert(bump(a) > b);
    \\}
    \\
    \\//@ lemma
    \\fn helper(a: u8) void {
    \\    assert(a < 10);
    \\    assert(a < 20);
    \\}
    \\
;

/// A function with a borrow conflict, and one that frees what is borrowed.
const conflict_zig =
    \\const std = @import("std");
    \\
    \\//@ check
    \\fn f(gpa: std.mem.Allocator, list: *std.ArrayList(u8)) !usize {
    \\    const old = list.items;
    \\    try list.append(gpa, 1);
    \\    return if (old.len == 0) 0 else old[0];
    \\}
    \\
;
const freed_zig =
    \\const std = @import("std");
    \\
    \\//@ check
    \\fn f(gpa: std.mem.Allocator) !u8 {
    \\    const buf = try gpa.alloc(u8, 4);
    \\    const part = buf[0..2];
    \\    gpa.free(buf);
    \\    return part[0];
    \\}
    \\
;

test "a borrow conflict is an error unless '--borrows warning' makes it a warning, and a free stays an error" {
    const summary = "zct: 1 function checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps\n";
    const notes = "a.zig:5:17: note: borrowed here\na.zig:7:37: note: 'old' is used later here\n" ++ summary;
    const failed = "a.zig:6:9: error: 'list' changes while 'old' still borrows from it\n" ++ notes;
    const sources: []const [2][]const u8 = &.{.{ "a.zig", conflict_zig }};
    try expectFiles(sources, .errors, &.{ "check", "a.zig" }, failed);
    try expectFiles(sources, .errors, &.{ "check", "--borrows", "error", "a.zig" }, failed);
    try expectFiles(sources, .ok, &.{ "check", "--borrows", "warning", "a.zig" }, "a.zig:6:9: warning: 'list' changes while 'old' still borrows from it\n" ++ notes);
    try expectFiles(&.{.{ "a.zig", freed_zig }}, .errors, &.{ "check", "--borrows", "warning", "a.zig" },
        \\a.zig:7:5: error: 'buf' is freed while 'part' still borrows from it
        \\a.zig:6:18: note: borrowed here
        \\a.zig:8:12: note: 'part' is used later here
        \\
    ++ summary);
}

test "a level of '--borrows' that zct does not know exits 2 and names those it does" {
    const failed = "zct: error: '--borrows' takes 'error' or 'warning'\n" ++ usage;
    try expectRun(.cannot_run, &.{ "check", "--borrows", "off", "src" }, true, failed);
    try expectRun(.cannot_run, &.{ "check", "src", "--borrows" }, true, failed);
    try expectRun(.cannot_run, &.{ "laws", "--borrows", "warning", "src" }, false, "'--borrows'");
}

/// A function with a doubt and nothing else.
const doubt_zig =
    \\//@ check
    \\fn f(line: []u8) usize {
    \\    const part = line[0..];
    \\    @memset(line, 0);
    \\    return if (part.len == 0) 0 else part[0];
    \\}
    \\
;

test "a doubt only counts unless '--doubts' makes it a note or an error" {
    const counts = "zct: 1 function checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 1 doubt";
    const gaps = ", 0 ownership gaps\n";
    const text = "'line' may change while 'part' still borrows from it\n" ++
        "a.zig:3:18: note: borrowed here\na.zig:5:38: note: 'part' is used later here\n" ++ counts ++ gaps;
    const sources: []const [2][]const u8 = &.{.{ "a.zig", doubt_zig }};
    const counted = counts ++ " (list with --doubts note)" ++ gaps;
    try expectFiles(sources, .ok, &.{ "check", "a.zig" }, counted);
    try expectFiles(sources, .ok, &.{ "check", "--doubts", "count", "a.zig" }, counted);
    try expectFiles(sources, .ok, &.{ "check", "--doubts", "note", "a.zig" }, "a.zig:4:5: note: " ++ text);
    try expectFiles(sources, .errors, &.{ "check", "--doubts", "error", "--borrows", "warning", "a.zig" }, "a.zig:4:5: error: " ++ text);
}

test "a level of '--doubts' that zct does not know exits 2 and names those it does" {
    const failed = "zct: error: '--doubts' takes 'count', 'note' or 'error'\n" ++ usage;
    try expectRun(.cannot_run, &.{ "check", "--doubts", "off", "src" }, true, failed);
    try expectRun(.cannot_run, &.{ "check", "src", "--doubts" }, true, failed);
}

/// `ignore` comments in a method, before a loop and at the end of a block.
const ignored_zig =
    \\const List = struct {
    \\    fn grow(self: *List) void {
    \\        //@ ignore borrow "add() keeps the names"
    \\        self.add(1, 2);
    \\        self.done();
    \\    }
    \\};
    \\
    \\fn loop(list: *List) void {
    \\    //@ ignore borrow "more() only reads"
    \\    while (list.more()) {
    \\        list.add(3, 4);
    \\    }
    \\    //@ ignore borrow "the end"
    \\}
    \\
;

test "zct laws prints each ignore comment with the code it covers, and the digest changes with both" {
    const before = try lawsOf(&.{.{ "a.zig", ignored_zig }}, &.{ "laws", "a.zig" },
        \\// a.zig
        \\
        \\// in List.grow
        \\//@ ignore borrow "add() keeps the names"
        \\self.add(1, 2)
        \\
        \\// in loop
        \\//@ ignore borrow "more() only reads"
        \\while (list.more())
        \\
        \\// in loop
        \\//@ ignore borrow "the end"
        \\
        \\
    );
    const Case = struct { old: []const u8, new: []const u8, changes: bool };
    for ([_]Case{
        .{ .old = "        self.done();\n", .new = "        //@ ignore borrow \"done() too\"\n        self.done();\n", .changes = true },
        .{ .old = "        //@ ignore borrow \"add() keeps the names\"\n", .new = "", .changes = true },
        .{ .old = "keeps the names", .new = "keeps most names", .changes = true },
        .{ .old = "self.add(1, 2);", .new = "self.add(1, 3);", .changes = true },
        .{ .old = "list.more()", .new = "list.most()", .changes = true },
        .{ .old = "fn grow", .new = "fn widen", .changes = true },
        // The code it does not cover, and layout.
        .{ .old = "self.done();", .new = "self.finish();", .changes = false },
        .{ .old = "list.add(3, 4);", .new = "list.add(3, 5);", .changes = false },
        .{ .old = "        //@ ignore borrow \"add", .new = "    //@   ignore  borrow   \"add", .changes = false },
        .{ .old = "self.add(1, 2);", .new = "self.add(\n            1,\n            2,\n        );", .changes = false },
    }) |case| {
        errdefer std.debug.print("for '{s}' instead of '{s}'\n", .{ case.new, case.old });
        try testing.expectEqual(1, std.mem.count(u8, ignored_zig, case.old));
        const changed = try std.mem.replaceOwned(u8, testing.allocator, ignored_zig, case.old, case.new);
        defer testing.allocator.free(changed);
        const after = try lawsOf(&.{.{ "a.zig", changed }}, &.{ "laws", "a.zig" }, null);
        try testing.expectEqual(case.changes, !std.mem.eql(u8, &before, &after));
    }
}

test "zct laws prints each check, law, spec function, public contract and trusted function, and nothing else" {
    _ = try lawsOf(&.{ .{ "src/a.zig", covered_zig }, .{ "src/b.zig", "fn f() void {}\n" } }, &.{ "laws", "src" },
        \\// a.zig
        \\
        \\//@ check
        \\
        \\//@ ensures |r| r > a
        \\pub fn bump(a: u8) u8 {
        \\    assert(a < 10);
        \\    //@ assert(a < 11);
        \\}
        \\
        \\//@ spec
        \\fn isSmall(a: u8) bool {
        \\    return a < 10;
        \\}
        \\
        \\// in List
        \\//@ trusted
        \\fn raw(
        \\    a: u8,
        \\    b: u8,
        \\) u8 {
        \\    assert(a < b);
        \\}
        \\
        \\//@ law
        \\fn bumpGrows(a: u8, b: u8) void {
        \\    assert(isSmall(a));
        \\    assert(b < a);
        \\    // claims:
        \\    assert(bump(a) > b);
        \\}
        \\
        \\
    );
}

test "the laws digest changes with what states intent, and with nothing else" {
    const Case = struct { old: []const u8, new: []const u8, changes: bool };
    const before = try lawsOf(&.{.{ "a.zig", covered_zig }}, &.{ "laws", "a.zig" }, null);
    for ([_]Case{
        // A public contract.
        .{ .old = "    assert(a < 10); // Not too big.\n", .new = "", .changes = true },
        .{ .old = "    //@ assert(a < 11);\n", .new = "", .changes = true },
        .{ .old = "//@ ensures |r| r > a\n", .new = "", .changes = true },
        .{ .old = "pub fn bump(a: u8)", .new = "pub fn bump(a: u16)", .changes = true },
        // Which functions are checked, and which are trusted.
        .{ .old = "//@ check\n", .new = "", .changes = true },
        .{ .old = "//@ ensures |r| r == 0\n", .new = "//@ trusted\n//@ ensures |r| r == 0\n", .changes = true },
        .{ .old = "    //@ trusted\n", .new = "", .changes = true },
        .{ .old = "const List =", .new = "const Other =", .changes = true },
        // Laws and spec functions.
        .{ .old = "return a < 10;", .new = "return a < 11;", .changes = true },
        .{ .old = "assert(bump(a) > b);", .new = "assert(bump(a) >= b);", .changes = true },
        .{ .old = "    assert(b < a);\n    // One step.", .new = "    assert(b < a);\n    assert(b > 5);\n    // One step.", .changes = true },
        .{ .old = "//@ law\n", .new = "//@ lemma\n", .changes = true },
        // A step that turns a hypothesis into a claim.
        .{ .old = "    assert(b < a);\n    // One step.", .new = "    //@ assert(isSmall(a));\n    assert(b < a);\n    // One step.", .changes = true },
        // Proof steps, bodies, comments, and what is private.
        .{ .old = "    //@ assert(b < 10);\n", .new = "    //@ assert(b < 10);\n    //@ assert(b < 11);\n", .changes = false },
        .{ .old = "    const b = a + 1;\n    assert(b > 0);\n    return b;", .new = "    return a + 1;", .changes = false },
        .{ .old = "/// Adds one.\n", .new = "/// Adds 1.\n// More.\n", .changes = false },
        .{ .old = " // Not too big.", .new = "\n", .changes = false },
        .{ .old = "    assert(a == 0);\n", .new = "", .changes = false },
        .{ .old = "    assert(a < 20);\n", .new = "", .changes = false },
        // The commas that `zig fmt` breaks lines by, and other layout.
        .{ .old = "raw(\n        a: u8,\n        b: u8,\n    ) u8 {", .new = "raw(a: u8, b: u8) u8\n{", .changes = false },
    }) |case| {
        errdefer std.debug.print("for '{s}' instead of '{s}'\n", .{ case.new, case.old });
        try testing.expectEqual(1, std.mem.count(u8, covered_zig, case.old));
        const changed = try std.mem.replaceOwned(u8, testing.allocator, covered_zig, case.old, case.new);
        defer testing.allocator.free(changed);
        const after = try lawsOf(&.{.{ "a.zig", changed }}, &.{ "laws", "a.zig" }, null);
        try testing.expectEqual(case.changes, !std.mem.eql(u8, &before, &after));
    }
}

test "the laws digest depends neither on the order of the paths nor on where the project is" {
    const other = "//@ check\npub fn f() void {}\n";
    const main = "const util = @import(\"../lib/util.zig\");\n";
    const before = try lawsOf(&.{ .{ "src/a.zig", covered_zig }, .{ "src/sub/b.zig", other } }, &.{ "laws", "src/a.zig", "src/sub" }, null);
    try testing.expectEqual(before, try lawsOf(&.{ .{ "src/a.zig", covered_zig }, .{ "src/sub/b.zig", other } }, &.{ "laws", "src/sub", "src/a.zig" }, null));
    try testing.expectEqual(before, try lawsOf(&.{ .{ "x/y/a.zig", covered_zig }, .{ "x/y/sub/b.zig", other } }, &.{ "laws", "x/y" }, null));
    // A file outside the paths has the path that its importer gives it, and
    // a module that of its name.
    try testing.expectEqual(
        try lawsOf(&.{ .{ "src/main.zig", main }, util_zig }, &.{ "laws", "src" },
            \\// ../lib/util.zig
            \\
            \\//@ check
            \\pub fn small(a: u8) u8 {
            \\    assert(a < 10);
            \\}
            \\
            \\
        ),
        try lawsOf(&.{ .{ "p/src/main.zig", main }, .{ "p/lib/util.zig", util_zig[1] } }, &.{ "laws", "p/src" }, null),
    );
    _ = try lawsOf(&.{ .{ "src/main.zig", "" }, util_zig }, &.{ "laws", "--module", "util=lib/util.zig", "src" },
        \\// module util/util.zig
        \\
        \\//@ check
        \\pub fn small(a: u8) u8 {
        \\    assert(a < 10);
        \\}
        \\
        \\
    );
}

test "zct laws on a file with an error prints the error and no digest" {
    try expectRun(.errors, &.{ "laws", "bad.zig" }, true, "bad.zig:1:11: error: expected expression, found ';'\n");
    try expectRun(.cannot_run, &.{ "laws", "--expect-digest", "x", "bad.zig" }, false, "'--expect-digest'");
}

test "check fails when the laws digest is not the expected one, and passes when it is" {
    const law = "const std = @import(\"std\");\n//@ law\nfn atLeastZero(x: u8) void {\n    std.debug.assert(x >= 0);\n}\n";
    const hex = try lawsOf(&.{.{ "a.zig", law }}, &.{ "laws", "a.zig" }, null);
    const line: []const u8 = &("laws digest ".* ++ hex ++ "\n".*);
    const summary = "zct: 0 functions checked, 1 law proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps, laws digest ";
    const args: []const [:0]const u8 = &.{ "check", "--expect-digest", "laws.digest", "a.zig" };
    const passed = try std.mem.concat(testing.allocator, u8, &.{ summary, hex[0..8], "\n" });
    defer testing.allocator.free(passed);
    try expectFiles(&.{ .{ "a.zig", law }, .{ "laws.digest", line } }, .ok, args, passed);
    try expectFiles(&.{ .{ "a.zig", law }, .{ "laws.digest", &hex } }, .ok, args, passed);

    const zeros: digest.Hex = @splat('0');
    const failed = try std.mem.concat(testing.allocator, u8, &.{
        "zct: error: the laws or contracts changed: 'laws.digest' holds ",                                                    &zeros, ", and the code has ", &hex,
        "\nzct: note: if a person meant the change, review what 'zct laws' prints and save its last line in 'laws.digest'\n", passed,
    });
    defer testing.allocator.free(failed);
    try expectFiles(&.{ .{ "a.zig", law }, .{ "laws.digest", &zeros } }, .errors, args, failed);

    try expectFiles(&.{ .{ "a.zig", law }, .{ "laws.digest", hex[1..] } }, .cannot_run, args, "zct: error: 'laws.digest' holds no laws digest: expected the last line that 'zct laws' prints\n");
    try expectFiles(&.{.{ "a.zig", law }}, .cannot_run, args, "zct: error: cannot read 'laws.digest': FileNotFound\n");
    try expectFiles(&.{.{ "a.zig", law }}, .cannot_run, &.{ "check", "a.zig", "--expect-digest" }, "zct: error: '--expect-digest' needs <file>\n" ++ usage);
}

const suggesting_zig: [2][]const u8 = .{
    "a.zig",
    \\//@ check
    \\const std = @import("std");
    \\const assert = std.debug.assert;
    \\
    \\fn get(xs: []const u8, i: usize) u8 {
    \\    return xs[i];
    \\}
    \\fn add(a: u8, b: u8) u8 {
    \\    return a + b;
    \\}
    \\fn last(line: []const u8) u8 {
    \\    const n = line.len;
    \\    return line[n - 1];
    \\}
    \\fn callers(a: []const u8, b: []const u8) u8 {
    \\    if (a.len > 3) return last(a) +% get(a, 3);
    \\    return last(b) +% get("abc", 9);
    \\}
    \\fn head(xs: []const u8, n: usize) []const u8 {
    \\    assert(n > 0);
    \\    // More than the length is an error.
    \\    return xs[0..n];
    \\}
    \\fn before(xs: []const u8, i: usize) u8 {
    \\    if (i == 0) return 0;
    \\    if (xs.len > 8) return 1;
    \\    return xs[i - 1];
    \\}
    \\
};

test "suggest prints, for each claim, the condition that proves it, what it removes and the calls that then fail" {
    try expectFiles(&.{suggesting_zig}, .ok, &.{ "suggest", "a.zig" },
        \\a.zig:6:5: suggestion: assert(i < xs.len);
        \\a.zig:6:14: note: it removes the error 'cannot prove i < xs.len (index out of bounds)'
        \\a.zig:17:23: note: but this call would then fail: cannot prove 9 < "abc".len (precondition)
        \\a.zig:9:5: suggestion: assert(a <= 255 - b);
        \\a.zig:9:14: note: it removes the error 'cannot prove a + b <= 255 (u8 overflow)'
        \\a.zig:12:5: suggestion: assert(line.len > 0);
        \\a.zig:13:19: note: it removes the error 'cannot prove n - 1 >= 0 (usize overflow)'
        \\a.zig:17:12: note: but this call would then fail: cannot prove b.len > 0 (precondition)
        \\a.zig:22:5: suggestion: assert(n <= xs.len);
        \\a.zig:22:14: note: it removes the error 'cannot prove n <= xs.len (index out of bounds)'
        \\a.zig:25:5: suggestion: assert(i == 0 or xs.len > 8 or i <= xs.len);
        \\a.zig:27:14: note: it removes the error 'cannot prove i - 1 < xs.len (index out of bounds)'
        \\zct: 5 suggestions, 0 errors without one
        \\
    );
}

test "suggest prints the same on any number of threads" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSources(tmp.dir, &.{suggesting_zig});
    var first: ?[]const u8 = null;
    for ([_][:0]const u8{ "1", "2", "8" }) |jobs| {
        var stdout: Io.Writer.Allocating = .init(arena.allocator());
        var stderr: Io.Writer.Allocating = .init(arena.allocator());
        const status = try runAfter(testing.allocator, testing.io, tmp.dir, &.{ "suggest", "--jobs", jobs, "a.zig" }, &stdout.writer, &stderr.writer, .zero);
        try testing.expectEqual(.ok, status);
        if (first) |text| try testing.expectEqualStrings(text, stderr.written()) else first = stderr.written();
    }
}

test "suggest is silent where a condition is false for every input, fails elsewhere in the function, names a later value or asks more than the code needs" {
    try expectFiles(&.{.{
        "b.zig",
        \\//@ check
        \\const std = @import("std");
        \\const assert = std.debug.assert;
        \\
        \\/// Wrong for every input that gets there.
        \\fn wrong(xs: []const u8, i: usize) u8 {
        \\    if (i >= xs.len) return xs[i];
        \\    return 0;
        \\}
        \\fn small(n: u8) void {
        \\    if (n < 3) assert(n > 5);
        \\}
        \\fn impossible() void {
        \\    unreachable;
        \\}
        \\/// A condition on `n` fails at the call.
        \\fn up(n: u8) u8 {
        \\    if (n == 200) return 1;
        \\    return up(n + 1);
        \\}
        \\/// `i` exists only later.
        \\fn sum(xs: []const u8, m: usize) u8 {
        \\    var i: usize = 0;
        \\    var s: u8 = 0;
        \\    while (i < m) : (i += 1) s +%= xs[i];
        \\    return s;
        \\}
        \\/// `xs[0]` is needed only where a call says so.
        \\fn first(xs: []const u8) u8 {
        \\    if (std.mem.startsWith(u8, xs, "a")) return 0;
        \\    return xs[0];
        \\}
        \\/// What it needs is at odds with what it asserts.
        \\fn clash(xs: []const u8) u8 {
        \\    assert(xs.len < 3);
        \\    return xs[5];
        \\}
        \\
    }}, .ok, &.{ "suggest", "b.zig" }, "zct: 0 suggestions, 7 errors without one\n");
}

test "suggest with nothing to suggest prints only its last line" {
    try expectRun(.ok, &.{ "suggest", "src" }, true, "zct: 0 suggestions, 0 errors without one\n");
}

test "suggest names a call in another file, and tells where a file does not parse" {
    try expectFiles(&.{
        .{
            "a.zig",
            \\//@ check
            \\const std = @import("std");
            \\pub fn last(xs: []const u8) u8 {
            \\    return xs[xs.len - 1];
            \\}
            \\
        },
        .{
            "b.zig",
            \\//@ check
            \\const a = @import("a.zig");
            \\fn f(xs: []const u8) u8 {
            \\    return a.last(xs);
            \\}
            \\
        },
        .{ "c.zig", "const c = ;\n" },
    }, .ok, &.{ "suggest", "a.zig", "b.zig", "c.zig" },
        \\c.zig:1:11: error: expected expression, found ';'
        \\a.zig:4:5: suggestion: std.debug.assert(xs.len > 0);
        \\a.zig:4:22: note: it removes the error 'cannot prove xs.len - 1 >= 0 (usize overflow)'
        \\b.zig:4:12: note: but this call would then fail: cannot prove xs.len > 0 (precondition)
        \\zct: 1 suggestion, 1 error without one
        \\
    );
}

test "suggest tells that a call may fail with an error before it needs the condition" {
    try expectFiles(&.{.{
        "a.zig",
        \\const assert = @import("std").debug.assert;
        \\//@ check
        \\fn get(xs: []const u8, i: usize) !u8 {
        \\    try ready();
        \\    return xs[i];
        \\}
        \\fn ready() !void {}
        \\
    }}, .ok, &.{ "suggest", "a.zig" },
        \\a.zig:4:5: suggestion: assert(i < xs.len);
        \\a.zig:5:14: note: it removes the error 'cannot prove i < xs.len (index out of bounds)'
        \\a.zig:5:14: note: a call that returns an error before this does not need it
        \\zct: 1 suggestion, 0 errors without one
        \\
    );
}

test "suggest takes no digest" {
    try expectRun(.cannot_run, &.{ "suggest", "--expect-digest", "laws.txt", "src" }, true, "zct: error: unknown option '--expect-digest'\n" ++ usage);
}
