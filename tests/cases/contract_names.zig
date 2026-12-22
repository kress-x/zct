//! A contract means what it says where it stands: a name in it is one that
//! its own container declares or a type parameter of its own function, not
//! one of the same name around a caller (contracts spec, "Preconditions").

//@ check

const std = @import("std");
const assert = std.debug.assert;

const Large = struct {
    const max: u32 = 100;

    fn call(x: u32) u32 {
        // expect: 19:16: error: cannot prove x < max (precondition)
        // expect: 19:16: note: known facts: x >= 0, x <= 4294967295, x < 100
        // expect: 19:16: note: the facts allow x = 10
        // expect: 27:9: note: precondition of 'take' declared here
        assert(x < max);
        return Small.take(x);
    }
};

const Small = struct {
    const max: u32 = 10;

    fn take(x: u32) u32 {
        assert(x < max);
        return x;
    }

    fn call() u32 {
        return Large.call(max * 9);
    }
};

fn fits(comptime T: type, x: u64) u64 {
    assert(x <= std.math.maxInt(T));
    return x;
}

fn narrower(comptime T: type, x: u64) u64 {
    // expect: 48:12: error: cannot prove x <= std.math.maxInt(T) (precondition)
    // expect: 48:12: note: known facts: x >= 0, x <= 18446744073709551615, x <= 65535
    // expect: 48:12: note: the facts allow x = 256
    // expect: 37:5: note: precondition of 'fits' declared here
    // expect: 57:12: note: when 'narrower' is called here with T = u16
    assert(x <= std.math.maxInt(T));
    return fits(u8, x);
}

fn wider(comptime T: type, x: u64) u64 {
    assert(x <= std.math.maxInt(T));
    return fits(u32, x);
}

fn instances() u64 {
    return narrower(u16, 2) / 2 + wider(u16, 2) / 2;
}

test "the checked functions run as plain Zig" {
    try std.testing.expectEqual(3, Large.call(3));
    try std.testing.expectEqual(9, Small.take(9));
    try std.testing.expectEqual(2, instances());
    _ = &Small.call;
}
