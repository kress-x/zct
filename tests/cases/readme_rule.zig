//@ check
//@ invariant |s| s.len <= s.buf.len
const Stack = struct {
    buf: []u8,
    len: usize,

    fn items(self: *const Stack) []const u8 {
        return self.buf[0..self.len];
    }

    fn reset(self: *Stack, buf: []u8) void {
        self.buf = buf;
        self.len = 0;
    }

    fn shrink(self: *Stack, max: usize) void {
        // expect: 19:9: error: cannot prove self.len <= self.buf.len (struct rule)
        if (max >= self.buf.len) return;
        self.buf = self.buf[0..max];
    }
};
