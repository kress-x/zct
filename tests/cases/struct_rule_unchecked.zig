//! Code that zct does not check is assumed to keep the rule of a struct:
//! a note names each function that assigns a field that the rule names.

//@ invariant |s| s.len <= s.buf.len
pub const Stack = struct {
    buf: []u8,
    len: usize,
    hits: u32 = 0,

    fn grow(self: *Stack) void {
        self.len += 5;
    }

    fn hit(self: *Stack) void {
        self.hits += 1;
    }

    //@ check
    pub fn items(self: *const Stack) []u8 {
        return self.buf[0..self.len];
    }

    //@ trusted
    fn set(self: *Stack, len: usize) void {
        self.len = len;
    }

    // Calls of unchecked and trusted code keep the rule.
    //@ check
    pub fn grown(self: *Stack) []u8 {
        self.grow();
        self.set(1);
        return self.buf[0..self.len];
    }
};

const Two = struct {
    a: Stack,
    b: *Stack,

    fn swap(self: *Two) void {
        const old = self.a;
        self.a = self.b.*;
        self.b.* = old;
    }

    fn clear(self: *Two) void {
        self.a.hits, self.b.len = .{ 0, 0 };
    }
};

fn reset(buf: []u8) Stack {
    var s: Stack = undefined;
    s.buf = buf;
    s.len = 0;
    return s;
}

// expect: 10:5: note: 'grow' is unchecked and assigns 'self.len': zct assumes that it keeps the rule of 'Stack'
// expect: 10:5: note: 'grow' is unchecked: zct assumes only its signature where checked code calls it
// expect: 24:5: note: 'set' is trusted: zct does not check its body
// expect: 47:5: note: 'clear' is unchecked and assigns 'self.b.len': zct assumes that it keeps the rule of 'Stack'
// expect: 52:1: note: 'reset' is unchecked and assigns 's.buf': zct assumes that it keeps the rule of 'Stack'
// expect: 31:9: note: 'self.grow' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: 32:9: note: 'self.set' is an ownership gap: zct does not see what it frees or keeps, so it assumes that it only borrows its arguments
// expect: zct: 2 functions checked, 0 laws proven, 1 trusted, 1 unchecked call, 0 calls from unchecked code, 3 unchecked rule writers, 2 ownership gaps
