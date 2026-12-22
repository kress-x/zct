const std = @import("std");
const cli = @import("cli.zig");

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [4096]u8 = undefined;
    // Streaming, not positional: a positional writer starts at offset 0 and
    // overwrites what a redirected stderr file already holds.
    var stderr = std.Io.File.Writer.initStreaming(.stderr(), init.io, &stderr_buffer);
    // A program can be started with no arguments, not even its own name.
    const own = if (args.len > 0) args[1..] else args;
    const status = try cli.run(init.gpa, init.io, std.Io.Dir.cwd(), own, &stderr.interface);
    try stderr.interface.flush();
    return @backingInt(status);
}

test {
    _ = cli;
    _ = @import("files.zig");
    _ = @import("source.zig");
    _ = @import("annotations.zig");
    _ = @import("translate.zig");
    _ = @import("explain.zig");
    _ = @import("timing.zig");
}
