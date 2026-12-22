const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "zct",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(exe);

    const run_exe = b.addRunArtifact(exe);
    run_exe.addPassthruArgs();
    b.step("run", "Run zct with the arguments after --").dependOn(&run_exe.step);

    const test_step = b.step("test", "Run the unit tests and every Zig file under tests/ and examples/");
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
    });

    // Each file is its own test root, as `zig test <file>` would compile it.
    // probes/ stays out: some probes fail on purpose. Zig caches what build()
    // configures, so each directory read is declared, or a new file goes unseen.
    for ([_][]const u8{ "tests", "examples" }) |dir_name| {
        var dir = b.root.openDir(b.graph.io, dir_name, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => {
                b.dependOnDirectoryContents(b.path("."));
                continue;
            },
            else => std.process.fatal("cannot open {s}/: {t}", .{ dir_name, err }),
        };
        b.dependOnDirectoryContents(b.path(dir_name));
        defer dir.close(b.graph.io);
        var walker = dir.walk(b.allocator) catch @panic("OOM");
        defer walker.deinit();
        while (walker.next(b.graph.io) catch |err| std.process.fatal("cannot read {s}/: {t}", .{ dir_name, err })) |entry| {
            if (entry.kind == .directory) b.dependOnDirectoryContents(b.path(b.pathJoin(&.{ dir_name, entry.path })));
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;
            const file_test = b.addTest(.{
                .name = std.fs.path.stem(b.dupe(entry.basename)),
                .root_module = b.createModule(.{
                    .root_source_file = b.path(b.pathJoin(&.{ dir_name, entry.path })),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "zct", .module = lib }},
                }),
            });
            test_step.dependOn(&b.addRunArtifact(file_test).step);
        }
    }
}
