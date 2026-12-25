//! Functions that zct does not check, for `ended_borrows.zig`. It works out
//! what they do from their source.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn sum(bytes: []u8) usize {
    var n: usize = 0;
    for (bytes) |b| n +%= b;
    return n;
}

pub fn release(gpa: Allocator, list: *std.ArrayList(u32)) void {
    const all = list.items;
    gpa.free(all);
}

pub fn zero(bytes: []u8) void {
    for (bytes) |*b| b.* = 0;
}

/// Reads `T` and keeps nothing of `reader` in it.
pub fn readStruct(reader: *std.Io.Reader, comptime T: type) std.Io.Reader.Error!T {
    var result: [1]T = undefined;
    try reader.readSliceEndian(T, &result, .little);
    return result[0];
}

/// Writes `value` and keeps nothing of it.
pub fn write(writer: *std.Io.Writer, comptime T: type, value: T) std.Io.Writer.Error!void {
    try writer.writeStruct(value, .little);
}

pub const Names = struct {
    first: []u8,

    /// Keeps `name`, which it must own.
    pub fn set(names: *Names, name: []u8) void {
        names.first = name;
    }
};

pub const Row = struct {
    cells: [4]u32 = @splat(0),

    pub fn all(row: *const Row) []const u32 {
        return &row.cells;
    }
};

pub fn makeRow() Row {
    return .{};
}
