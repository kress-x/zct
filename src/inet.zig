//! The interaction-combinator evaluator that `zig build compare` compares
//! with the checker's normalizer (design D12). The checker does not use it.

pub const net = @import("inet/net.zig");
pub const lambda = @import("inet/lambda.zig");
pub const terms = @import("inet/terms.zig");
pub const record = @import("inet/record.zig");
