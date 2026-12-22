//! The zct command line.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const files = @import("files.zig");
const source = @import("source.zig");
const annotations = @import("annotations.zig");
const translate = @import("translate.zig");
const timing = @import("timing.zig");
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

const usage = "usage: zct check [--module <name>=<path>]... [--zig-lib-dir <path>] <paths...>\n";

/// A named import passed as `--module <name>=<path>`. Provisional name.
const Module = struct { name: []const u8, path: []const u8 };

/// A file zct reads in a run: one it was given, a module, or one that a
/// relative `@import` names. Provisional name.
const Loaded = struct {
    /// The path as given, or as resolved from the importing file's.
    path: []const u8,
    text: [:0]const u8,
    tree: std.zig.Ast = undefined,
    /// The file's index among the units of the run, if it parses.
    unit: ?u32 = null,
    /// Each `@import` of the file, with the loaded file it names, if zct
    /// has it.
    imports: std.ArrayList(struct { name: []const u8, file: ?u32 }) = .empty,
    messages: std.ArrayList(source.Message) = .empty,
};

/// Runs zct with `args`, the arguments after the program name, resolving
/// paths against `cwd`.
pub fn run(gpa: Allocator, io: Io, cwd: Io.Dir, args: []const [:0]const u8, stderr: *Io.Writer) (Io.Writer.Error || Allocator.Error)!Status {
    if (args.len < 1 or !std.mem.eql(u8, args[0], "check")) {
        try stderr.writeAll(usage);
        return .cannot_run;
    }
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var paths: std.ArrayList([]const u8) = .empty;
    var modules: std.ArrayList(Module) = .empty;
    // The library of the Zig that built zct, which is the project's own
    // where its build builds zct.
    var zig_lib_dir: []const u8 = build_options.zig_lib_dir;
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
    var failed_path: []const u8 = "";
    const found = files.collect(arena, io, cwd, paths.items, &failed_path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ failed_path, err });
            return .cannot_run;
        },
    };
    var loader: Loader = .{ .arena = arena, .io = io, .cwd = cwd };
    for (found) |path| _ = loader.load(path) catch |err| switch (err) {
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
        entry.value_ptr.* = loader.load(module.path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try stderr.print("zct: error: cannot read '{s}': {t}\n", .{ module.path, err });
                return .cannot_run;
            },
        };
    }
    var status: Status = .ok;
    // Parsing a file may load the files it imports, after it.
    var units: translate.Units = .{ .arena = arena };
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
        try units.list.append(arena, .{ .tree = loaded.tree, .blocks = blocks, .containers = try translate.containersOf(arena, loaded.tree) });
        try unit_files.append(arena, file);
        const tree = loaded.tree;
        for (0..tree.tokens.len -| 3) |t_| {
            const token: std.zig.Ast.TokenIndex = @intCast(t_);
            if (tree.tokenTag(token) != .builtin or !std.mem.eql(u8, tree.tokenSlice(token), "@import")) continue;
            // The file parsed, so `(` follows.
            if (tree.tokenTag(token + 2) != .string_literal or tree.tokenTag(token + 3) != .r_paren) continue;
            const name = translate.importString(tree.tokenSlice(token + 2));
            const imported: ?u32 = if (std.mem.endsWith(u8, name, ".zig")) imported: {
                const path = try std.fs.path.resolve(arena, &.{ std.fs.path.dirname(loader.loaded.items[file].path) orelse ".", name });
                break :imported loader.load(path) catch |err| switch (err) {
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
    var checked: u32 = 0;
    var laws: u32 = 0;
    var trusted: u32 = 0;
    var unchecked_calls: u32 = 0;
    var calls_from_unchecked: u32 = 0;
    var unchecked_operations: u32 = 0;
    // The summary notes of every file, such as each trusted function,
    // printed after all other messages, each once: two files may name the
    // same unchecked function of a third.
    const Note = struct { file: u32, message: source.Message };
    var notes: std.ArrayList(Note) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (loader.loaded.items, 0..) |*loaded, own| {
        const unit = loaded.unit orelse continue;
        var summary: translate.Summary = .{};
        const outer = timing.enter(.translate);
        try translate.checkFile(gpa, arena, &units, unit, &loaded.messages, &summary);
        timing.leave(outer);
        checked += summary.checked;
        laws += summary.laws;
        trusted += summary.trusted;
        unchecked_calls += summary.unchecked_calls;
        calls_from_unchecked += summary.calls_from_unchecked;
        unchecked_operations += summary.unchecked_operations;
        for (summary.notes.items) |message| {
            const in: u32 = if (message.unit) |u| unit_files.items[u] else @intCast(own);
            const key = try std.fmt.allocPrint(arena, "{d}:{d}:{s}", .{ in, message.offset, message.text });
            if ((try seen.getOrPut(arena, key)).found_existing) continue;
            try notes.append(arena, .{ .file = in, .message = message });
        }
    }
    for (loader.loaded.items) |loaded| {
        try source.sortByLocation(arena, loaded.messages.items);
        for (loaded.messages.items) |message| {
            const in = if (message.unit) |u| loader.loaded.items[unit_files.items[u]] else loaded;
            try source.write(stderr, in.path, in.text, message);
            if (message.kind == .@"error") status = .errors;
        }
    }
    for (notes.items) |note| {
        const in = loader.loaded.items[note.file];
        try source.write(stderr, in.path, in.text, note.message);
    }
    // The other counts of the diagnostics spec's summary come with the
    // tasks that add what they count.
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
    try stderr.writeAll("\n");
    return status;
}

/// Reads each file of a run once, however many paths name it.
/// Provisional name.
const Loader = struct {
    arena: Allocator,
    io: Io,
    cwd: Io.Dir,
    loaded: std.ArrayList(Loaded) = .empty,
    /// The index of each loaded file, by its real path.
    by_real_path: std.StringHashMapUnmanaged(u32) = .empty,

    /// The index of the file at `path`, read now if it is new.
    fn load(l: *Loader, path: []const u8) (Io.Dir.RealPathFileAllocError || Io.Dir.ReadFileAllocError)!u32 {
        const real = try l.cwd.realPathFileAlloc(l.io, path, l.arena);
        const entry = try l.by_real_path.getOrPut(l.arena, real);
        if (entry.found_existing) return entry.value_ptr.*;
        errdefer _ = l.by_real_path.remove(real);
        const text = try l.cwd.readFileAllocOptions(l.io, path, l.arena, .unlimited, .of(u8), 0);
        entry.value_ptr.* = @intCast(l.loaded.items.len);
        try l.loaded.append(l.arena, .{ .path = path, .text = text });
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
    var stderr: Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();

    const status = try run(testing.allocator, testing.io, tmp.dir, args, &stderr.writer);

    try testing.expectEqual(expected, status);
    if (whole) {
        try testing.expectEqualStrings(stderr_part, stderr.written());
    } else if (std.mem.indexOf(u8, stderr.written(), stderr_part) == null) {
        std.debug.print("stderr lacks '{s}':\n{s}\n", .{ stderr_part, stderr.written() });
        return error.TestExpectedStderr;
    }
}

test "check on a directory exits 0 and prints only the summary" {
    try expectRun(.ok, &.{ "check", "src" }, true, "zct: 0 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code\n");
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
        \\zct: 1 function checked, 0 laws proven, 1 trusted, 0 unchecked calls, 0 calls from unchecked code
        \\
    );
}

test "the summary counts a single unchecked call in the singular" {
    try expectRun(.ok, &.{ "check", "once.zig" }, true,
        \\once.zig:1:1: note: 'h' is unchecked: zct assumes only its signature where checked code calls it
        \\zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code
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
    for (sources) |s| {
        if (std.fs.path.dirname(s[0])) |parent| try tmp.dir.createDirPath(testing.io, parent);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = s[0], .data = s[1] });
    }
    var stderr: Io.Writer.Allocating = .init(testing.allocator);
    defer stderr.deinit();

    const status = try run(testing.allocator, testing.io, tmp.dir, args, &stderr.writer);

    try testing.expectEqualStrings(stderr_whole, stderr.written());
    try testing.expectEqual(expected, status);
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
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code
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
        \\zct: 3 functions checked, 0 laws proven, 0 trusted, 2 unchecked calls, 0 calls from unchecked code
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
        \\zct: 1 function checked, 0 laws proven, 0 trusted, 0 unchecked calls, 1 call from unchecked code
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
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 2 calls from unchecked code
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
        \\zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code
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
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code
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
        \\zct: 2 functions checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code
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
    const summary = "zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code\n";
    try expectFiles(sources, .ok, &.{ "check", "a.zig" }, note ++ summary);
    try expectFiles(sources, .ok, &.{ "check", "--zig-lib-dir", "nowhere", "a.zig" }, note ++
        "a.zig:5:14: note: '@TypeOf(std.mem.count(u8, xs, \"a\"))' is a type zct cannot read, so it assumes that operations on its values do not trap\n" ++
        "zct: 1 function checked, 0 laws proven, 0 trusted, 1 unchecked call, 0 calls from unchecked code, 1 unchecked operation\n");
    try expectFiles(sources, .cannot_run, &.{ "check", "a.zig", "--zig-lib-dir" }, "zct: error: '--zig-lib-dir' needs <path>\n" ++ usage);
}
