//! The standard library functions whose contracts zct knows (zig-subset
//! spec, "Standard library contracts"; design D5), declared as they would
//! be in a `trusted` wrapper: each takes its `//@ ensures` lines, and the
//! containers give each its path under `std`. zct reads this file; Zig never
//! compiles it, since a function here has no body. Provisional name.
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
    //@ ensures |i| i < slice.len
    pub fn indexOfScalar(comptime T: type, slice: []const T, value: T) ?usize;
};
