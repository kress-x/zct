//! A sample project that checks its code with zct (design D10): `zig build
//! check` runs `zct check --expect-digest laws.digest src`, and the install
//! step depends on it, so plain `zig build` fails too when zct finds an error.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zct = b.dependency("zct", .{});
    const check = b.addRunArtifact(zct.artifact("zct"));
    check.addArgs(&.{ "check", "--expect-digest" });
    check.addFileArg(b.path("laws.digest"));
    check.addDirectoryArg(b.path("src"));
    const check_step = b.step("check", "Prove //@ annotations");
    check_step.dependOn(&check.step);

    const exe = b.addExecutable(.{
        .name = "consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    // Installing waits for the check, so a program zct rejects is never
    // installed.
    const install = b.addInstallArtifact(exe, .{});
    install.step.dependOn(check_step);
    b.getInstallStep().dependOn(&install.step);
}
