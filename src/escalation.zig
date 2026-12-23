//! Work that starts on one thread and goes on with all of them if it takes
//! long (escalation spec). Provisional name.
//!
//! The items go from the longest to the shortest, as far as one can tell
//! before. The first thread begins with the shortest and reads the clock
//! between them, so that a long one cannot keep it from calling the others.
//! Once `time` has passed and two or more items wait, it calls them, and all
//! take the longest that is left. Time decides only which thread does an
//! item, never what comes of it.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const timing = @import("timing.zig");

/// How long a run may take before it uses more than one thread: many times
/// what starting them costs, and too short for a person to notice.
/// Provisional name.
pub const time: Io.Duration = .fromMilliseconds(10);

pub const Escalation = struct {
    io: Io,
    /// The most threads that may work at once, with the first one.
    jobs: usize,
    /// When the first thread may call the others.
    due: Io.Timestamp,

    pub fn init(io: Io, jobs: usize, after: Io.Duration) Escalation {
        return .{ .io = io, .jobs = jobs, .due = Io.Clock.awake.now(io).addDuration(after) };
    }

    /// Calls `context.work(thread, i)` once for each `i` below `count`, in
    /// any order, where `thread` is below both `jobs` and `count`, and no two
    /// calls at once have the same one. Item 0 should take the longest and
    /// the last one the shortest. Once a call fails, no other starts.
    pub fn run(e: Escalation, context: anytype, count: usize) Allocator.Error!void {
        const Work = Shared(@TypeOf(context));
        var shared: Work = .{ .context = context, .count = count };
        while (shared.count > 0) {
            if (e.jobs > 1 and shared.count > 1 and Io.Clock.awake.now(e.io).nanoseconds >= e.due.nanoseconds) break;
            shared.count -= 1;
            try context.work(0, shared.count);
        }
        var others: Io.Group = .init;
        // Without a thread for it, the others do the work.
        for (1..@max(1, @min(e.jobs, shared.count))) |thread| others.concurrent(e.io, Work.help, .{ &shared, thread }) catch break;
        while (shared.step(0)) {}
        const outer = timing.enter(.other);
        defer timing.leave(outer);
        others.await(e.io) catch e.io.recancel();
        if (shared.failed.load(.monotonic)) return error.OutOfMemory;
    }
};

fn Shared(Context: type) type {
    return struct {
        context: Context,
        count: usize,
        /// The first item that no thread has taken.
        next: std.atomic.Value(usize) = .init(0),
        failed: std.atomic.Value(bool) = .init(false),

        fn help(shared: *@This(), thread: usize) void {
            timing.join();
            defer timing.part();
            while (shared.step(thread)) {}
        }

        /// Does the next item. False if there is none.
        fn step(shared: *@This(), thread: usize) bool {
            if (shared.failed.load(.monotonic)) return false;
            const i = shared.next.fetchAdd(1, .monotonic);
            if (i >= shared.count) return false;
            shared.context.work(thread, i) catch |err| switch (err) {
                error.OutOfMemory => {
                    shared.failed.store(true, .monotonic);
                    return false;
                },
            };
            return true;
        }
    };
}

const testing = std.testing;

/// `testing.io`, but it counts the threads that a group asks for, and gives
/// only the first `allowed`.
const Counted = struct {
    vtable: Io.VTable,

    var asked: usize = 0;
    var allowed: usize = 0;

    fn init(limit: usize) Counted {
        asked = 0;
        allowed = limit;
        var c: Counted = .{ .vtable = testing.io.vtable.* };
        c.vtable.groupConcurrent = groupConcurrent;
        return c;
    }

    fn io(c: *const Counted) Io {
        return .{ .userdata = testing.io.userdata, .vtable = &c.vtable };
    }

    fn groupConcurrent(userdata: ?*anyopaque, group: *Io.Group, context: []const u8, alignment: std.mem.Alignment, start: *const fn (*const anyopaque) void) Io.ConcurrentError!void {
        asked += 1;
        if (asked > allowed) return error.ConcurrencyUnavailable;
        return testing.io.vtable.groupConcurrent(userdata, group, context, alignment, start);
    }
};

/// Counts how often each item is done, and fails at one of them if asked.
const Tally = struct {
    jobs: usize,
    done: []std.atomic.Value(u32),
    fails: ?usize = null,

    pub fn work(t: *Tally, thread: usize, i: usize) Allocator.Error!void {
        std.debug.assert(thread < t.jobs and thread < t.done.len);
        if (t.fails == i) return error.OutOfMemory;
        _ = t.done[i].fetchAdd(1, .monotonic);
    }
};

/// Expects that `jobs` threads, called after `after`, do each of `count`
/// items once, that `asked` threads are asked for, and that this is so too
/// when the system gives none.
fn expectThreads(asked: usize, jobs: usize, after: Io.Duration, count: usize) !void {
    for ([_]usize{ std.math.maxInt(usize), 0 }) |allowed| {
        const counted: Counted = .init(allowed);
        const done = try testing.allocator.alloc(std.atomic.Value(u32), count);
        defer testing.allocator.free(done);
        @memset(done, .init(0));
        var tally: Tally = .{ .jobs = jobs, .done = done };
        try Escalation.init(counted.io(), jobs, after).run(&tally, count);
        for (done) |*n| try testing.expectEqual(1, n.load(.monotonic));
        try testing.expectEqual(@min(asked, if (allowed == 0) 1 else asked), Counted.asked);
    }
}

test "each item is done once, and other threads are asked for only when the time has come and two items wait" {
    const later: Io.Duration = .fromSeconds(3600);
    try expectThreads(0, 8, later, 100);
    try expectThreads(7, 8, .zero, 100);
    try expectThreads(0, 1, .zero, 100);
    try expectThreads(2, 8, .zero, 3);
    try expectThreads(0, 8, .zero, 1);
    try expectThreads(0, 8, .zero, 0);
}

test "running out of memory on any thread ends the run with that error" {
    for ([_]Io.Duration{ .zero, .fromSeconds(3600) }) |after| {
        var done: [50]std.atomic.Value(u32) = @splat(.init(0));
        var tally: Tally = .{ .jobs = 4, .done = &done, .fails = 20 };
        try testing.expectError(error.OutOfMemory, Escalation.init(testing.io, 4, after).run(&tally, done.len));
        try testing.expectEqual(0, done[20].load(.monotonic));
    }
}
