//! Writes the contracts that src/std_table.zig gives the functions of
//! `std.mem` as Zig code that calls the real function and evaluates them,
//! for tests/random_contracts.zig. It reads the table's lines, so that the
//! test cannot drift from what zct assumes. Provisional name.
//!
//! usage: write_contracts <std_table.zig> <output>

const std = @import("std");

const header =
    \\//! Written by tests/write_contracts.zig.
    \\const std = @import("std");
    \\
    \\/// Whether the result spoke of anything, such as an index, and kept the
    \\/// contract.
    \\pub const Outcome = enum { silent, kept, broken };
    \\
    \\fn borrows(part: anytype, whole: @TypeOf(part)) bool {
    \\    return @intFromPtr(part.ptr) >= @intFromPtr(whole.ptr) and @intFromPtr(part.ptr + part.len) <= @intFromPtr(whole.ptr + whole.len);
    \\}
    \\
    \\pub const functions = struct {
    \\
;

const function =
    \\    pub fn {[name]s}(comptime T: type, in: anytype) Outcome {{
    \\        const {[capture]s} = std.mem.{[name]s}(T{[args]s}){[payload]s};
    \\{[params]s}        if (!({[condition]s})) return .broken;
    \\        return if (@TypeOf({[capture]s}) == bool and !{[capture]s}) .silent else .kept;
    \\    }}
    \\
;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const cwd = std.Io.Dir.cwd();
    const table = try cwd.readFileAlloc(init.io, args[1], arena, .unlimited);
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll(header);

    // The functions declared directly in `mem`, each on one line after its
    // `ensures` lines.
    const start = std.mem.find(u8, table, "\npub const mem = struct {\n").?;
    const members = table[start..std.mem.findPos(u8, table, start, "\n    pub const Allocator").?];
    var capture: []const u8 = "";
    var condition: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, members, '\n');
    while (lines.next()) |line| {
        if (std.mem.cutPrefix(u8, line, "    //@ ensures |")) |text| {
            const name, const claim = std.mem.cutScalar(u8, text, '|').?;
            if (condition.items.len > 0) {
                std.debug.assert(std.mem.eql(u8, name, capture));
                try condition.appendSlice(arena, " and ");
            }
            capture = name;
            try condition.print(arena, "({s})", .{std.mem.trim(u8, claim, " ")});
        } else if (std.mem.cutPrefix(u8, line, "    pub fn ")) |text| {
            if (condition.items.len == 0) continue;
            const name, const rest = std.mem.cutScalar(u8, text, '(').?;
            const list, const result = std.mem.cut(u8, rest, ") ").?;
            var given: std.ArrayList(u8) = .empty;
            var params: std.ArrayList(u8) = .empty;
            var it = std.mem.splitSequence(u8, list, ", ");
            while (it.next()) |param| {
                const param_name = param[0..std.mem.findScalar(u8, param, ':').?];
                if (std.mem.eql(u8, param_name, "comptime T")) continue;
                try given.print(arena, ", in.{s}", .{param_name});
                if (std.mem.find(u8, condition.items, param_name) != null) try params.print(arena, "        const {0s} = in.{0s};\n", .{param_name});
            }
            try w.print(function, .{
                .name = name,
                .capture = capture,
                .args = given.items,
                .payload = if (result[0] == '?') " orelse return .silent" else "",
                .params = params.items,
                .condition = condition.items,
            });
            condition.clearRetainingCapacity();
        }
    }
    try w.writeAll("};\n");
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = out.written() });
}
