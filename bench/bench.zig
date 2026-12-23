//! Times `zct check` on the benchmark input and fails when it takes the
//! budget or more (design D11). It runs zct's own `cli.run` in this process,
//! built with ReleaseFast, so that it can read the time of each phase.
//! Provisional name.
//!
//! The generated file must check without errors, so that the time is that of
//! checking it; the files in `examples/` may have errors, such as the seeded
//! bugs.
//!
//! usage: bench <budget in milliseconds> <generated file> <paths...>

const std = @import("std");
const Io = std.Io;
const zct = @import("zct");
const timing = zct.timing;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3) {
        std.debug.print("usage: bench <budget in milliseconds> <generated file> <paths...>\n", .{});
        return 2;
    }
    const budget_ms = try std.fmt.parseInt(u64, args[1], 10);
    const generated = args[2];
    var check_args: std.ArrayList([:0]const u8) = .empty;
    try check_args.append(arena, "check");
    try check_args.appendSlice(arena, args[2..]);

    var output: Io.Writer.Allocating = .init(arena);
    timing.start(io);
    const began = Io.Clock.awake.now(io);
    const status = try zct.cli.run(init.gpa, io, Io.Dir.cwd(), check_args.items, &output.writer, &output.writer);
    const total: u64 = @intCast(began.untilNow(io, .awake).nanoseconds);
    timing.stop();

    if (status == .cannot_run) {
        std.debug.print("bench: error: zct could not run:\n{s}", .{output.written()});
        return 1;
    }
    var errors: usize = 0;
    var lines = std.mem.splitScalar(u8, output.written(), '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, generated) or line.len == generated.len or line[generated.len] != ':') continue;
        if (std.mem.indexOf(u8, line, ": error: ") == null) continue;
        if (errors == 0) std.debug.print("bench: error: zct found errors in the generated file:\n", .{});
        errors += 1;
        std.debug.print("{s}\n", .{line});
    }
    if (errors > 0) return 1;

    // zct's summary, the last line it prints, shows what was checked.
    const summary = std.mem.trimEnd(u8, output.written(), "\n");
    std.debug.print("bench: {s}\n", .{summary[if (std.mem.lastIndexOfScalar(u8, summary, '\n')) |i| i + 1 else 0..]});
    std.debug.print("bench: {d}.{d:0>3}s total, budget {d}.{d:0>3}s\n", .{ total / std.time.ns_per_s, total / std.time.ns_per_ms % 1000, budget_ms / 1000, budget_ms % 1000 });
    std.debug.print("bench: the time of all threads together in each phase, and its share of the total:\n", .{});
    for (std.enums.values(timing.Phase)) |phase| {
        const spent = timing.spent.get(phase);
        std.debug.print("  {s:<14} {d:>4}.{d:0>3}ms {d:>3}%\n", .{ label(phase), spent / std.time.ns_per_ms, spent / std.time.ns_per_us % 1000, if (total == 0) 0 else spent * 100 / total });
    }
    if (total >= budget_ms * std.time.ns_per_ms) {
        std.debug.print("bench: error: checking took {d}.{d:0>3}s, at or over the {d}.{d:0>3}s budget\n", .{ total / std.time.ns_per_s, total / std.time.ns_per_ms % 1000, budget_ms / 1000, budget_ms % 1000 });
        return 1;
    }
    return 0;
}

fn label(phase: timing.Phase) []const u8 {
    return switch (phase) {
        .parse => "parsing",
        .translate => "translation",
        .check => "type checking",
        .normalize => "normalization",
        .arith => "arithmetic",
        .flow => "memory flow",
        .ownership => "ownership",
        .other => "other",
    };
}
