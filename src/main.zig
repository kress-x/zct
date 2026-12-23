const std = @import("std");
const builtin = @import("builtin");
const cli = @import("cli.zig");

pub fn main(init: std.process.Init) !u8 {
    // Where Zig would take the C allocator, as on macOS: that one keeps what
    // each thread frees, which is most of what a long run needs.
    const gpa = if (builtin.link_libc and init.gpa.vtable == std.heap.c_allocator.vtable) std.heap.smp_allocator else init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [4096]u8 = undefined;
    // Streaming, not positional: a positional writer starts at offset 0 and
    // overwrites what a redirected stderr file already holds.
    var stderr = std.Io.File.Writer.initStreaming(.stderr(), init.io, &stderr_buffer);
    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.Writer.initStreaming(.stdout(), init.io, &stdout_buffer);
    // A program can be started with no arguments, not even its own name.
    const own = if (args.len > 0) args[1..] else args;
    const status = try cli.run(gpa, init.io, std.Io.Dir.cwd(), own, &stdout.interface, &stderr.interface);
    try stdout.interface.flush();
    try stderr.interface.flush();
    return @backingInt(status);
}

test {
    _ = cli;
    _ = @import("files.zig");
    _ = @import("source.zig");
    _ = @import("annotations.zig");
    _ = @import("translate.zig");
    _ = @import("flow.zig");
    _ = @import("ownership.zig");
    _ = @import("explain.zig");
    _ = @import("timing.zig");
    _ = @import("escalation.zig");
    _ = @import("digest.zig");
    _ = @import("suggest.zig");
}
