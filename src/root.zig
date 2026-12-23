//! The zct library, for the tests in `tests/` and the benchmark in `bench/`.

pub const core = @import("core.zig");
pub const normalize = @import("normalize.zig");
pub const check = @import("check.zig");
pub const syntax = @import("syntax.zig");
pub const arith = @import("arith.zig");
pub const cli = @import("cli.zig");
pub const timing = @import("timing.zig");
pub const source = @import("source.zig");
pub const annotations = @import("annotations.zig");
pub const totality = @import("totality.zig");
pub const inet = @import("inet.zig");
