const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // zct reads the standard library's source to know its types.
    const options = b.addOptions();
    options.addOptionPathUntracked("zig_lib_dir", .zig_lib);
    options.addOption(?[]const u8, "record_dir", null);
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
    // seeded line, and its fixed twin nothing. So must each in
    // examples/borrows/.
    const run_cases = b.addExecutable(.{
        .name = "run_cases",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/run_cases.zig"),
            .target = b.graph.host,
        }),
    });
    for ([_][]const u8{ "tests/cases", "examples/bugs", "examples/borrows" }) |cases| {
        const run = b.addRunArtifact(run_cases);
        run.addArtifactArg(exe);
        run.addDirectoryArg(b.path(cases));
        test_step.dependOn(&run.step);
    }

    // zct prints the same with one thread and with several.
    const same_output = b.addRunArtifact(b.addExecutable(.{
        .name = "same_output",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/same_output.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "zct", .module = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = target,
                .optimize = .ReleaseSafe,
                .imports = &.{build_options},
            }) }},
        }),
    }));
    for ([_][]const u8{ "tests/cases", "examples", "src" }) |files| same_output.addDirectoryArg(b.path(files));
    test_step.dependOn(&same_output.step);

    // No goal about products that zct proves is false for small numbers.
    const random_products = b.addRunArtifact(b.addExecutable(.{
        .name = "random_products",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/random_products.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "zct", .module = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = target,
                .optimize = .ReleaseSafe,
                .imports = &.{build_options},
            }) }},
        }),
    }));
    random_products.addArgs(&.{ "100000", "1" });
    test_step.dependOn(&random_products.step);

    // Zig's own functions keep the contracts that zct's table gives them.
    // The first program writes the contracts as Zig code for the second.
    const write_contracts = b.addRunArtifact(b.addExecutable(.{
        .name = "write_contracts",
        .root_module = b.createModule(.{ .root_source_file = b.path("tests/write_contracts.zig"), .target = target }),
    }));
    write_contracts.addFileArg(b.path("src/std_table.zig"));
    const random_contracts = b.addRunArtifact(b.addExecutable(.{
        .name = "random_contracts",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/random_contracts.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "contracts", .module = b.createModule(.{
                .root_source_file = write_contracts.addOutputFileArg("contracts.zig"),
                .target = target,
                .optimize = .ReleaseSafe,
            }) }},
        }),
    }));
    random_contracts.addArgs(&.{ "100000", "1" });
    test_step.dependOn(&random_contracts.step);

    // `zig build compare` runs the tests and the benchmark again with a zct
    // that records what its normalizer gets, normalizes that with both
    // evaluators, and writes docs/comparison.md.
    const limit_ms = b.option(u64, "limit-ms", "The time `zig build compare` gives an evaluator for a term, in milliseconds (default 100)") orelse 100;
    // Absolute, since the case runner starts zct in the folder of the cases.
    const recordings = b.pathJoin(&.{ absoluteRoot(b), ".zig-cache", "zct-terms" });
    const recorded_tests: Recording = .create(b, target, b.pathJoin(&.{ recordings, "tests" }));
    const recorded_bench: Recording = .create(b, target, b.pathJoin(&.{ recordings, "bench" }));
    const compare = b.addExecutable(.{
        .name = "compare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/compare.zig"),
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
    const clean = b.addRunArtifact(compare);
    clean.addArgs(&.{ "clean", recordings });
    clean.has_side_effects = true;
    const run_compare = b.addRunArtifact(compare);
    run_compare.addArgs(&.{ "run", "zig-out/comparison.tsv", b.fmt("{d}", .{limit_ms}), recorded_tests.folder, recorded_bench.folder });
    run_compare.has_side_effects = true;
    const report = b.addRunArtifact(compare);
    report.addArgs(&.{ "report", "zig-out/comparison.tsv", "docs/comparison.md" });
    report.has_side_effects = true;
    report.step.dependOn(&run_compare.step);
    b.step("compare", "Compare the normalizer with the interaction-net evaluator, and write docs/comparison.md").dependOn(&report.step);
    const record: RecordStep = .{ .clean = &clean.step, .compare = &run_compare.step };
    for ([_][]const u8{ "tests/cases", "examples/bugs", "examples/borrows" }) |cases| {
        const run = b.addRunArtifact(run_cases);
        run.addArtifactArg(recorded_tests.exe);
        run.addDirectoryArg(b.path(cases));
        record.add(run);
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
    const record_bench = b.addRunArtifact(b.addExecutable(.{
        .name = "bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/bench.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "zct", .module = recorded_bench.lib }},
        }),
    }));
    // Recording takes longer than checking.
    record_bench.addArg("60000");
    record_bench.addFileArg(b.path("bench/generated.zig"));
    record_bench.step.dependOn(&update_generated.step);
    record.add(record_bench);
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
                    // A case declares C functions; macOS always has them.
                    .link_libc = if (std.mem.eql(u8, entry.basename, "extern_functions.zig")) true else null,
                    .imports = &.{
                        .{ .name = "zct", .module = lib },
                        .{ .name = "readme", .module = readme },
                    },
                }),
            });
            test_step.dependOn(&b.addRunArtifact(file_test).step);
            if (std.mem.eql(u8, dir_name, "examples")) {
                run_bench.addFileArg(b.path(path));
                record_bench.addFileArg(b.path(path));
            }
            // The cases record when zct checks them, and tests/inet/ holds
            // tests of the other evaluator.
            if (std.mem.eql(u8, dir_name, "tests") and
                !std.mem.startsWith(u8, entry.path, "cases") and !std.mem.startsWith(u8, entry.path, "inet"))
            {
                record.add(b.addRunArtifact(b.addTest(.{
                    .name = std.fs.path.stem(b.dupe(entry.basename)),
                    .root_module = b.createModule(.{
                        .root_source_file = b.path(path),
                        .target = target,
                        .optimize = .ReleaseSafe,
                        .imports = &.{
                            .{ .name = "zct", .module = recorded_tests.lib },
                            .{ .name = "readme", .module = readme },
                        },
                    }),
                })));
            }
        }
    }
}

fn absoluteRoot(b: *std.Build) []const u8 {
    const io = b.graph.io;
    var dir = b.root.openDir(io, ".", .{}) catch |err| std.process.fatal("cannot open the project: {t}", .{err});
    defer dir.close(io);
    return dir.realPathFileAlloc(io, ".", b.allocator) catch |err| std.process.fatal("cannot find the project's path: {t}", .{err});
}

/// zct built to record the terms its normalizer gets.
const Recording = struct {
    folder: []const u8,
    exe: *std.Build.Step.Compile,
    lib: *std.Build.Module,

    fn create(b: *std.Build, target: std.Build.ResolvedTarget, folder: []const u8) Recording {
        const options = b.addOptions();
        options.addOptionPathUntracked("zig_lib_dir", .zig_lib);
        options.addOption(?[]const u8, "record_dir", folder);
        const build_options: std.Build.Module.Import = .{ .name = "build_options", .module = options.createModule() };
        return .{
            .folder = folder,
            .exe = b.addExecutable(.{
                .name = "zct",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("src/main.zig"),
                    .target = target,
                    .optimize = .ReleaseSafe,
                    .imports = &.{build_options},
                }),
            }),
            .lib = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = target,
                .optimize = .ReleaseSafe,
                .imports = &.{build_options},
            }),
        };
    }
};

/// Puts a run that records after the old recordings are gone and before the
/// comparison reads the new ones.
const RecordStep = struct {
    clean: *std.Build.Step,
    compare: *std.Build.Step,

    fn add(r: RecordStep, run: *std.Build.Step.Run) void {
        run.has_side_effects = true;
        run.step.dependOn(r.clean);
        r.compare.dependOn(&run.step);
    }
};

/// The folders Zig writes next to a build.zig, such as a sample project's.
fn isZigOutput(name: []const u8) bool {
    for ([_][]const u8{ ".zig-cache", "zig-out", "zig-pkg" }) |output| {
        if (std.mem.eql(u8, name, output)) return true;
    }
    return false;
}
