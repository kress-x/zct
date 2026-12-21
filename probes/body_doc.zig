fn f(n: u32) u32 {
    /// inv: n > 0
    const m = n + 1;
    return m;
}
test { _ = f(1); }
