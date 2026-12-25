//! The standard library functions and types whose contracts zct knows
//! (zig-subset spec, "Standard library contracts"; design D5), declared as
//! they would be in a `trusted` wrapper: each function takes its
//! `//@ ensures` lines, and the containers give each its path under `std`.
//! zct reads this file; Zig never compiles it, since a function here has no
//! body. Provisional name.
//!
//! A type here names another by its path from the top of this file, such as
//! `mem.Allocator`, or by a type parameter. A struct declares only the
//! fields that code may read; zct makes nothing of its constants but their
//! types. Signatures follow Zig 0.17.1's. A function that traps for some
//! arguments is here only if a contract says which: zct reads the types of
//! any other in the library's own source, and counts a call of one as
//! unchecked.
//!
//! zct evaluates `maxInt` and `minInt` itself, since Zig knows their value
//! at compile time. `std.debug.assert` is not here: zct checks it as the
//! statement that states a claim. The builtins `@min` and `@max` are not
//! functions of `std` and are translated where expressions are.

pub const math = struct {
    pub fn maxInt(comptime T: type) comptime_int;
    pub fn minInt(comptime T: type) comptime_int;
};

pub const mem = struct {
    pub fn eql(comptime T: type, a: []const T, b: []const T) bool;
    //@ ensures |r| !r or needle.len <= haystack.len
    pub fn startsWith(comptime T: type, haystack: []const T, needle: []const T) bool;
    //@ ensures |r| !r or needle.len <= haystack.len
    pub fn endsWith(comptime T: type, haystack: []const T, needle: []const T) bool;
    //@ ensures |i| i < slice.len
    pub fn findScalar(comptime T: type, slice: []const T, value: T) ?usize;
    //@ ensures |i| start_index <= i and i < slice.len
    pub fn findScalarPos(comptime T: type, slice: []const T, start_index: usize, value: T) ?usize;
    //@ ensures |i| i < slice.len
    pub fn findScalarLast(comptime T: type, slice: []const T, value: T) ?usize;
    //@ ensures |i| i + needle.len <= haystack.len
    pub fn find(comptime T: type, haystack: []const T, needle: []const T) ?usize;
    // It finds an empty needle at any `start_index`, also past the end.
    //@ ensures |i| start_index <= i and (needle.len == 0 or i + needle.len <= haystack.len)
    pub fn findPos(comptime T: type, haystack: []const T, start_index: usize, needle: []const T) ?usize;
    //@ ensures |r| r.len <= slice.len
    //@ ensures |r| borrows(r, slice)
    pub fn trim(comptime T: type, slice: []const T, values_to_strip: []const T) []const T;
    //@ ensures |r| r.len <= slice.len
    //@ ensures |r| borrows(r, slice)
    pub fn trimStart(comptime T: type, slice: []const T, values_to_strip: []const T) []const T;
    //@ ensures |r| r.len <= slice.len
    //@ ensures |r| borrows(r, slice)
    pub fn trimEnd(comptime T: type, slice: []const T, values_to_strip: []const T) []const T;

    // Older names that Zig keeps for some of them.
    //@ ensures |i| i < slice.len
    pub fn indexOfScalar(comptime T: type, slice: []const T, value: T) ?usize;
    //@ ensures |i| start_index <= i and i < slice.len
    pub fn indexOfScalarPos(comptime T: type, slice: []const T, start_index: usize, value: T) ?usize;
    //@ ensures |i| i < slice.len
    pub fn lastIndexOfScalar(comptime T: type, slice: []const T, value: T) ?usize;
    //@ ensures |i| i + needle.len <= haystack.len
    pub fn indexOf(comptime T: type, haystack: []const T, needle: []const T) ?usize;
    //@ ensures |i| start_index <= i and (needle.len == 0 or i + needle.len <= haystack.len)
    pub fn indexOfPos(comptime T: type, haystack: []const T, start_index: usize, needle: []const T) ?usize;

    pub const Allocator = struct {
        pub const Error = error{OutOfMemory};

        //@ ensures |r| r.len == n
        pub fn alloc(self: mem.Allocator, comptime T: type, n: usize) mem.Allocator.Error![]T;
        pub fn free(self: mem.Allocator, memory: anytype) void;
        pub fn create(self: mem.Allocator, comptime T: type) mem.Allocator.Error!*T;
        pub fn destroy(self: mem.Allocator, ptr: anytype) void;
        //@ ensures |r| r.len == m.len
        pub fn dupe(self: mem.Allocator, comptime T: type, m: []const T) mem.Allocator.Error![]T;
        //@ ensures |r| r.len == new_n
        pub fn realloc(self: mem.Allocator, old_mem: anytype, new_n: usize) mem.Allocator.Error!@TypeOf(old_mem);
        pub fn resize(self: mem.Allocator, allocation: anytype, new_len: usize) bool;
    };
};

pub const heap = struct {
    pub const ArenaAllocator = struct {
        child_allocator: mem.Allocator,

        pub fn init(child_allocator: mem.Allocator) heap.ArenaAllocator;
        pub fn allocator(arena: *heap.ArenaAllocator) mem.Allocator;
        pub fn deinit(arena: heap.ArenaAllocator) void;
    };
};

pub fn ArrayList(comptime T: type) type {
    return struct {
        items: []T,
        capacity: usize,

        pub const empty: ArrayList(T) = .{ .items = &.{}, .capacity = 0 };

        pub fn append(self: *ArrayList(T), gpa: mem.Allocator, item: T) mem.Allocator.Error!void;
        pub fn appendSlice(self: *ArrayList(T), gpa: mem.Allocator, items: []const T) mem.Allocator.Error!void;
        pub fn appendNTimes(self: *ArrayList(T), gpa: mem.Allocator, value: T, n: usize) mem.Allocator.Error!void;
        pub fn addOne(self: *ArrayList(T), gpa: mem.Allocator) mem.Allocator.Error!*T;
        pub fn pop(self: *ArrayList(T)) ?T;
        pub fn last(self: ArrayList(T)) ?T;
        pub fn ensureTotalCapacity(self: *ArrayList(T), gpa: mem.Allocator, new_capacity: usize) mem.Allocator.Error!void;
        pub fn ensureUnusedCapacity(self: *ArrayList(T), gpa: mem.Allocator, additional_count: usize) mem.Allocator.Error!void;
        pub fn clearRetainingCapacity(self: *ArrayList(T)) void;
        pub fn clearAndFree(self: *ArrayList(T), gpa: mem.Allocator) void;
        pub fn toOwnedSlice(self: *ArrayList(T), gpa: mem.Allocator) mem.Allocator.Error![]T;
        pub fn deinit(self: *ArrayList(T), gpa: mem.Allocator) void;
    };
}
