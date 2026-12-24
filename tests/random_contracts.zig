//! Calls each function of `std.mem` that src/std_table.zig gives a contract
//! with random slices, and evaluates the contract on the result: a wrong
//! one would let zct accept code that crashes. The slices hold few
//! different items, so that searches find something, and start positions
//! may be past the end. Provisional name.
//!
//! usage: random_contracts <inputs for each function> <seed>

const std = @import("std");
const contracts = @import("contracts");

/// Zig searches longer slices, and needles of more than 4 items in them,
/// with other algorithms.
const max_len = 80;

/// An argument for each parameter name in the table.
fn Input(comptime T: type) type {
    return struct {
        slice: []const T,
        haystack: []const T,
        needle: []const T,
        value: T,
        start_index: usize,
        values_to_strip: []const T,
    };
}

fn fill(comptime T: type, random: std.Random, buffer: []T, items: u8) []const T {
    for (buffer) |*x| x.* = random.uintLessThan(u8, items);
    return buffer;
}

fn check(comptime T: type, comptime name: []const u8, inputs: usize, random: std.Random) !usize {
    var kept: usize = 0;
    for (0..inputs) |i| {
        const items = random.intRangeAtMost(u8, 1, 4);
        var buffers: [3][max_len]T = undefined;
        const long = random.uintLessThan(u8, 4) == 0;
        const slice = fill(T, random, buffers[0][0..random.uintAtMost(usize, if (long) max_len else 6)], items);
        // Half of the needles are a part of the slice.
        const len = random.uintAtMost(usize, if (long) 12 else 3);
        const from = random.uintAtMost(usize, slice.len);
        const needle = switch (random.uintLessThan(u8, 4)) {
            0 => slice[from..@min(from + len, slice.len)],
            1 => if (random.boolean()) slice[0..@min(len, slice.len)] else slice[slice.len - @min(len, slice.len) ..],
            else => fill(T, random, buffers[1][0..len], items),
        };
        const in: Input(T) = .{
            .slice = slice,
            .haystack = slice,
            .needle = needle,
            .value = random.uintLessThan(u8, items),
            .start_index = switch (random.uintLessThan(u8, 4)) {
                0 => 0,
                else => random.uintAtMost(usize, slice.len + 3),
            },
            .values_to_strip = fill(T, random, buffers[2][0..random.uintAtMost(usize, 2)], items),
        };
        switch (@field(contracts.functions, name)(T, in)) {
            .silent => {},
            .kept => kept += 1,
            .broken => {
                std.debug.print("std.mem.{s} breaks its contract in src/std_table.zig on input {d}: {any}\n", .{ name, i, in });
                return error.Broken;
            },
        }
    }
    return kept;
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const inputs = try std.fmt.parseInt(usize, args[1], 10);
    var prng: std.Random.DefaultPrng = .init(try std.fmt.parseInt(u64, args[2], 10));
    var broken = false;
    var count: usize = 0;
    inline for (comptime std.meta.declarations(contracts.functions)) |name| {
        var kept: usize = 0;
        inline for (.{ u8, u32 }) |T| {
            if (check(T, name, inputs / 2, prng.random())) |n| kept += n else |_| broken = true;
        }
        count += 1;
        // Too few results would test nothing.
        if (kept < inputs / 10 and !broken) {
            std.debug.print("std.mem.{s} found something in only {d} of {d} inputs\n", .{ name, kept, inputs });
            broken = true;
        }
    }
    if (count == 0) {
        std.debug.print("the table has no contracts to test\n", .{});
        broken = true;
    }
    return @intFromBool(broken);
}
