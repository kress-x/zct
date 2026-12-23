//! The time a run spends in each phase, for `zig build bench` (design
//! D11). Provisional name.
//!
//! Timing is off until `start`; then each change of phase reads the clock
//! once, and entering the phase that is already running costs a comparison.
//! A phase's time excludes the phases it calls: time in the normalizer
//! while the checker runs counts as normalization. Each thread keeps its own
//! time, and `spent` is that of all threads together, which may be more than
//! the time that passed.

const std = @import("std");
const Io = std.Io;

pub const Phase = enum {
    /// Reading files, printing messages and whatever no other phase covers.
    other,
    /// `std.zig.Ast.parse` and reading the annotations.
    parse,
    /// Translating Zig into core terms, and explaining unproven claims.
    translate,
    /// The core type checker, `check.zig`.
    check,
    /// The normalizer, `normalize.zig`.
    normalize,
    /// The arithmetic procedure, `arith.zig`.
    arith,
    /// What each function does with memory, `flow.zig`.
    flow,
    /// The ownership checks on that, `ownership.zig`.
    ownership,
};

/// The nanoseconds that all threads spent in each phase since `start`, once
/// they have left with `part` or `stop`.
pub var spent: std.EnumArray(Phase, u64) = .initFill(0);

/// Changes only while no other thread works.
var io: ?Io = null;

threadlocal var own: std.EnumArray(Phase, u64) = .initFill(0);
threadlocal var current: Phase = .other;
threadlocal var since: Io.Timestamp = .zero;

/// Starts timing, with no time spent yet, and this thread in it.
pub fn start(clock_io: Io) void {
    io = clock_io;
    spent = .initFill(0);
    join();
}

/// Stops timing, counting the time of this thread.
pub fn stop() void {
    part();
    io = null;
}

/// Starts the time of a thread besides the one that called `start`.
pub fn join() void {
    const clock_io = io orelse return;
    own = .initFill(0);
    current = .other;
    since = Io.Clock.awake.now(clock_io);
}

/// Counts the time of this thread, which has no more work.
pub fn part() void {
    if (io == null) return;
    switchTo(.other);
    for (std.enums.values(Phase)) |phase| _ = @atomicRmw(u64, spent.getPtr(phase), .Add, own.get(phase), .monotonic);
}

/// Enters `phase`, returning the phase to pass to `leave` when it ends:
/// `const outer = timing.enter(.arith); defer timing.leave(outer);`.
pub fn enter(phase: Phase) Phase {
    const outer = current;
    if (io != null and phase != outer) switchTo(phase);
    return outer;
}

/// Returns to `outer`, the phase that `enter` returned.
pub fn leave(outer: Phase) void {
    if (io != null and outer != current) switchTo(outer);
}

fn switchTo(phase: Phase) void {
    const now = Io.Clock.awake.now(io.?);
    own.getPtr(current).* += @intCast(since.durationTo(now).nanoseconds);
    since = now;
    current = phase;
}

test "time goes to the phase that runs, and not to the phase that called it" {
    const testing = std.testing;
    start(testing.io);
    const outer = enter(.check);
    const inner = enter(.normalize);
    try testing.expectEqual(Phase.check, inner);
    try testing.expectEqual(Phase.normalize, enter(.normalize));
    leave(.normalize);
    leave(inner);
    try testing.expectEqual(Phase.check, current);
    leave(outer);
    stop();
    try testing.expectEqual(Phase.other, current);
    try testing.expectEqual(0, spent.get(.arith));
    // Off after `stop`: entering a phase changes nothing.
    _ = enter(.arith);
    try testing.expectEqual(Phase.other, current);
}
