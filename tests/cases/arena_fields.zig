// options: --doubts note
//@ check
//! The allocator that a value keeps in a field: what the checked code puts
//! there says whether it is an arena's. Ownership spec, "Arenas behind
//! parameters".
const std = @import("std");
const Allocator = std.mem.Allocator;

/// Scenario "Allocator in a field": each value gets an arena, so that frees
/// what its methods make.
const Always = struct {
    alloc: Allocator,
    n: usize,

    fn init(alloc: Allocator, n: usize) Always {
        return .{ .alloc = alloc, .n = n };
    }

    fn pair(self: *Always) !usize {
        const a = try self.alloc.alloc(u8, self.n);
        const b = try self.alloc.alloc(u8, self.n);
        return if (a.len == b.len) 1 else 0;
    }
};

/// Scenario "Field that one value fills otherwise".
const Once = struct {
    alloc: Allocator,

    fn one(self: *Once) !usize {
        // expect: 35:9: error: leak: 'a' is not freed before this return
        // expect: 34:23: note: 'a' is allocated here
        // expect: 86:34: note: 'alloc' gets a general-purpose allocator here
        const a = try self.alloc.alloc(u8, 1);
        return if (a.len == 0) 0 else 1;
    }
};

/// Scenario "Field that zct cannot tell".
const Unclear = struct {
    alloc: Allocator,

    fn one(self: *Unclear) !usize {
        // expect: 48:9: note: possible leak: 'a' is not freed before this return
        // expect: 47:23: note: 'a' is allocated here
        // expect: 87:40: note: zct cannot tell whether 'alloc' gets an arena's allocator here
        const a = try self.alloc.alloc(u8, 1);
        return if (a.len == 0) 0 else 1;
    }
};

/// What an assignment puts there counts too.
const Later = struct {
    alloc: Allocator,

    fn use(self: *Later, alloc: Allocator) void {
        self.alloc = alloc;
    }

    fn one(self: *Later) !usize {
        // expect: 65:9: error: leak: 'a' is not freed before this return
        // expect: 64:23: note: 'a' is allocated here
        // expect: 57:9: note: 'alloc' gets a general-purpose allocator here
        const a = try self.alloc.alloc(u8, 1);
        return if (a.len == 0) 0 else 1;
    }
};

fn arenas(child: Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(child);
    defer arena.deinit();
    const alloc = arena.allocator();
    var x: Always = .init(alloc, 2);
    var y: Always = .{ .alloc = alloc, .n = 1 };
    var once: Once = .{ .alloc = alloc };
    var unclear: Unclear = .{ .alloc = alloc };
    var later: Later = .{ .alloc = alloc };
    _ = try x.pair();
    _ = try y.pair();
    _ = try once.one();
    _ = try unclear.one();
    _ = try later.one();
}

fn otherwise(gpa: Allocator, any: Allocator) void {
    var once: Once = .{ .alloc = gpa };
    var unclear: Unclear = .{ .alloc = any };
    var later: Later = .{ .alloc = any };
    later.use(gpa);
    _ = .{ &once, &unclear };
}

test "allocators in fields" {
    try arenas(std.testing.allocator);
    otherwise(std.testing.allocator, std.testing.allocator);
}
