# Probes

Experiments behind the design in `openspec/changes/add-zct-v1/`, run with Zig 0.17.1 on 2026-12-21. They are evidence, not tests: two of them fail on purpose, so `zig build test` leaves this folder out.

| File | Run | Result | Shows |
|------|-----|--------|-------|
| `zig_like.zig` | `zig test zig_like.zig` | passes | The approved `//@` syntax compiles unchanged, and laws run as tests. `zig fmt --check` keeps it as is. |
| `probe_ast.zig` | `zig test probe_ast.zig` | passes | `std.zig.Ast.parse(gpa, src, .{})` exposes doc comments per declaration; comptime can tokenize its own source; `@typeInfo` of a function has no body or parameter names. |
| `dangling.zig` | `zig test dangling.zig` | panics on purpose | A pointer to `items[0]` of a `std.ArrayList(u32)` dangles after 1000 appends. The testing allocator reports "write after free" only because a 16-byte allocation forces the buffer to move. |
| `body_doc.zig` | `zig test body_doc.zig` | fails to compile on purpose | `///` is rejected inside a function body ("expected statement, found 'a document comment'"), which is why every annotation uses `//@`. |
