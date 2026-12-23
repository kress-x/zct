//! Runs the functions of `tests/cases/struct_rules_broken.zig`, one for each
//! number: each must trap. From the root of the repository:
//!   zig build-exe -femit-bin=/tmp/run --dep broken \
//!     -Mroot=openspec/changes/add-struct-rules/evidence/run_broken.zig \
//!     -Mbroken=tests/cases/struct_rules_broken.zig
//!   for i in $(seq 0 26); do /tmp/run $i 2>&1 | grep -m1 -E 'panic|ran'; done
const std = @import("std");
const b = @import("broken");

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.next();
    const i = try std.fmt.parseInt(u8, args.next().?, 10);
    var buf: [4]u8 = "abcd".*;
    var s: b.Stack = .init(buf[0..3]);
    s.push('x') catch unreachable; // len is now 2 of 3
    switch (i) {
        0 => _ = b.constant(),
        1 => {
            s.push('y') catch unreachable;
            _ = s.items();
        },
        2 => {
            s.reset(&.{});
            _ = s.items();
        },
        3 => {
            s.grow(.failing) catch {};
            _ = s.items();
        },
        4 => _ = s.resetLate(&.{}),
        5 => s.resetLater(&.{}),
        6, 7 => {
            var p: b.Parser = .{ .stack = s, .last = 1 };
            _ = if (i == 6) p.clear() else p.clearByCall();
        },
        8 => _ = b.literal(),
        9 => {
            var xs = [_]b.Stack{s};
            _ = b.inElements(&xs);
        },
        10 => {
            s.len = 3;
            _ = b.onePath(&s, false);
        },
        11 => _ = b.inLoop(&s, 5),
        12 => _ = b.undefinedFirst(&buf),
        13 => _ = b.twoPointers(&s, &s),
        14 => _ = b.runs(&s, &s),
        15 => _ = b.deferred(&s),
        16 => _ = b.inGlobal(),
        17 => _ = b.byPointer(&s),
        18 => _ = b.both(&s),
        19, 20 => {
            var other: b.Link = .{ .next = undefined, .low = 0, .high = 0 };
            var l: b.Link = .{ .next = undefined, .low = 0, .high = 5 };
            l.next = &l;
            other.next = &other;
            _ = if (i == 19) b.relinked(&l, &other) else b.inPointers(@as(*const [1]*b.Link, &l.next), &other);
        },
        21 => _ = b.usedInAssignment(&buf),
        22 => {
            var l: b.Link = .{ .next = undefined, .low = 0, .high = 5 };
            _ = b.byTwoPointers(&l);
        },
        23 => _ = b.alwaysFails(&s),
        24, 25 => {
            var r: b.Range = .{ .first = 0, .last = 5 };
            _ = if (i == 24) b.moved(&r, 6) else b.byTrusted(&r);
        },
        else => {},
    }
    std.debug.print("{d} ran\n", .{i});
}
