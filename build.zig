const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // zct reads the standard library's source to know its types.
    const options = b.addOptions();
    options.addOptionPathUntracked("zig_lib_dir", .zig_lib);
    const build_options: std.Build.Module.Import = .{ .name = "build_options", .module = options.createModule() };

    const exe = b.addExecutable(.{
        .name = "zct",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{build_options},
        }),
    });
    b.installArtifact(exe);

    const run_exe = b.addRunArtifact(exe);
    run_exe.addPassthruArgs();
    b.step("run", "Run zct with the arguments after --").dependOn(&run_exe.step);

    const test_step = b.step("test", "Run the unit tests and every Zig file under tests/, examples/ and bench/");
    const unit_tests = b.addTest(.{ .root_module = exe.root_module });
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);

    // Each case in tests/cases/ must make zct print what its comments expect,
    // and so must each file in examples/bugs/: a buggy file its error at the
    // seeded line, and its fixed twin nothing.
    const run_cases = b.addExecutable(.{
        .name = "run_cases",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/run_cases.zig"),
            .target = b.graph.host,
        }),
    });
    for ([_][]const u8{ "tests/cases", "examples/bugs" }) |cases| {
        const run = b.addRunArtifact(run_cases);
        run.addArtifactArg(exe);
        run.addDirectoryArg(b.path(cases));
        test_step.dependOn(&run.step);
    }

    // Test files reach the library as `@import("zct")`; a file outside src/
    // cannot import it by path.
    const lib = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{build_options},
    });
    // tests/readme.zig checks that the README shows its example case as it
    // is; a file outside tests/ can only be embedded as a module.
    const readme = b.createModule(.{ .root_source_file = b.path("README.md") });

    // `zig build bench` regenerates bench/generated.zig, then times zct,
    // built with ReleaseFast, checking it together with examples/.
    const budget_ms = b.option(u64, "budget-ms", "The time `zig build bench` may take, in milliseconds (default 1000)") orelse 1000;
    const generate = b.addExecutable(.{
        .name = "generate",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/generate.zig"),
            .target = b.graph.host,
        }),
    });
    const run_generate = b.addRunArtifact(generate);
    const update_generated = b.addUpdateSourceFiles();
    update_generated.addCopyFileToSource(run_generate.addOutputFileArg("generated.zig"), "bench/generated.zig");
    const bench = b.addExecutable(.{
        .name = "bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/bench.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "zct", .module = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = target,
                .optimize = .ReleaseFast,
                .imports = &.{build_options},
            }) }},
        }),
    });
    const run_bench = b.addRunArtifact(bench);
    run_bench.has_side_effects = true;
    run_bench.step.dependOn(&update_generated.step);
    run_bench.addArg(b.fmt("{d}", .{budget_ms}));
    run_bench.addFileArg(b.path("bench/generated.zig"));
    b.step("bench", "Time zct on the generated benchmark file and examples/, failing at the budget").dependOn(&run_bench.step);

    // Each file is its own test root, as `zig test <file>` would compile it,
    // and each file in examples/ is also benchmark input. probes/ stays out:
    // some probes fail on purpose. So do the folders Zig writes, such as
    // examples/consumer/.zig-cache. Zig caches what build() configures, so
    // each directory read is declared, or a new file goes unseen.
    for ([_][]const u8{ "tests", "examples", "bench" }) |dir_name| {
        var dir = b.root.openDir(b.graph.io, dir_name, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => {
                b.dependOnDirectoryContents(b.path("."));
                continue;
            },
            else => std.process.fatal("cannot open {s}/: {t}", .{ dir_name, err }),
        };
        b.dependOnDirectoryContents(b.path(dir_name));
        defer dir.close(b.graph.io);
        var walker = dir.walkSelectively(b.allocator) catch @panic("OOM");
        defer walker.deinit();
        while (walker.next(b.graph.io) catch |err| std.process.fatal("cannot read {s}/: {t}", .{ dir_name, err })) |entry| {
            const path = b.pathJoin(&.{ dir_name, entry.path });
            if (entry.kind == .directory) {
                if (isZigOutput(entry.basename)) continue;
                b.dependOnDirectoryContents(b.path(path));
                walker.enter(b.graph.io, entry) catch |err| std.process.fatal("cannot open {s}/: {t}", .{ path, err });
                continue;
            }
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;
            const file_test = b.addTest(.{
                .name = std.fs.path.stem(b.dupe(entry.basename)),
                .root_module = b.createModule(.{
                    .root_source_file = b.path(path),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{
                        .{ .name = "zct", .module = lib },
                        .{ .name = "readme", .module = readme },
                    },
                }),
            });
            test_step.dependOn(&b.addRunArtifact(file_test).step);
            if (std.mem.eql(u8, dir_name, "examples")) run_bench.addFileArg(b.path(path));
        }
    }
}

/// The folders Zig writes next to a build.zig, such as a sample project's.
fn isZigOutput(name: []const u8) bool {
    for ([_][]const u8{ ".zig-cache", "zig-out", "zig-pkg" }) |output| {
        if (std.mem.eql(u8, name, output)) return true;
    }
    return false;
}
