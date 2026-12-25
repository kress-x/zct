# Bugs planted in real code, 2026-12-25

`plant.py` takes one `defer` or `errdefer` that frees something in the six projects, breaks it, and runs zct on the whole project. The kinds: it frees nothing (leak), it frees nothing on an error (leak on error), it frees twice, and it frees at once (used after free). 30 of each kind, in functions that zct reads in full. `planted.txt` has each one and its outcome.

I fixed what the first batch (A, seed 20261225) showed, so only the first run of the second (B, seed 20261226) was blind. It named 79 of 120.

| Final build | Named as an error | As a doubt | Missed | of them no bug | Named, of the real ones |
|---|---|---|---|---|---|
| A | 69 | 3 | 48 | 19 | 72 of 101, 71% |
| B | 71 | 7 | 42 | 13 | 78 of 107, 73% |

By kind, of both batches, no-bugs included: used after free 47 of 60, freed twice 50 of 60, leak 29 of 60, leak on error 24 of 60.

A planted "bug" is none where the allocator is an arena's, or where nothing after the `errdefer` can fail.

- No bug in A: `props_uucode.zig:59`, `gif.zig:695`, `list_themes.zig:215`, `shadertoy.zig:56`, `router.zig:215`, `sentry_envelope.zig:98`, `references.zig:69` and `RepeatableStringMap.zig:45` (arenas); `synthetic/cli/Osc.zig:32`, websocket.zig `server.zig:544` and `:1184`, `gtk/class/surface.zig:4355`, `Terminal.zig:139`, `png/reader.zig:174`, `jpeg.zig:208`, `DocumentStore.zig:1487`, `sliding_window.zig:131`, `handshake.zig:244`, `page.zig:1555` (nothing can fail).
- No bug in B: `server.zig:1409`, `crash_report.zig:64`, `httpz.zig:604`, `response.zig:444`, `generic.zig:540`, `Server.zig:757`, `farbfeld.zig:52`, `Exec.zig:55`, `GhosttyBench.zig:15`, `sliding_window.zig:131`, `diff.zig:131`, `PageList.zig:380`, `config_gen.zig:795`.

## Why zct missed the other 58

| Cause | A | B |
|---|---|---|
| The value comes from, or goes to, code zct has no source or contract for: a dependency, a C binding, a function pointer, `std.testing.allocator` | 16 | 20 |
| Memory behind the items of a container (plan `own-items`) | 2 | 4 |
| `InternPool.zig`, which Zig 0.17.1 cannot parse | 3 | 2 |
| A callee that zct reads only in part (plan `read-more-zig`) | 2 | 1 |
| The project's own allocator or a method called `destroy` | 2 | 1 |
| The struct that a generic function returns | 1 | 1 |
| ⚠️ Not worked out | 3 | 0 |

- A, code without source: `tmux/control.zig:422` and `:478`, `web_canvas.zig:63`, `:540` and `:547`, `01_basic.zig:26`, `zls/src/main.zig:355`, `search/Thread.zig:100`, `kitty_graphics.zig:672`, `StringMap.zig:61`, `custom_loop.zig:136`, `application.zig:1490`, `file_load.zig:28`, and with `std.testing.allocator` `fixture.zig:202` and `snapshot/kitty.zig:2056` and `:2088`.
- A, the others: items `termio/Thread.zig:348`, `SharedGridSet.zig:125`; `InternPool.zig:1919`, `:2716`, `:3613`; read in part `Glossary.zig:339`, `DocumentStore.zig:722`; own allocator `PageList.zig:2928`, `:6722`; generic `httpz.zig:281`; not worked out `Uri.zig:459`, `DocumentStore.zig:611`, `Screen.zig:3123`.
- B, code without source: `window.zig:402`, `DiagnosticsCollection.zig:278`, `print_ast.zig:864`, libvaxis `vaxis.zig:23`, `DocumentStore.zig:1290`, `httpz.zig:1533` twice, zig-vt-stream `main.zig:7`, `config_gen.zig:176`, `termio/Thread.zig:110`, zig-formatter `main.zig:12`, `harness.zig:210`, `control.zig:254` and `:294`, `kitty_graphics.zig:642`, `coretext.zig:2804`, `application.zig:538`, `fixture.zig:158`, `kitty.zig:2235`, `stream_terminal.zig:1791`.
- B, the others: items `termio/Thread.zig:327`, `vxfw/App.zig:244`, `DocumentStore.zig:784` and `:838`; `InternPool.zig:3613` twice; read in part `snapshot/kitty.zig:2337`; own `destroy` `opengl/Program.zig:37`; generic `httpz.zig:281`.

`stream_terminal.zig:1791` was named at the first run and is not any more. The slice goes to a callback through a small method. zct took the method to only read it, and now knows that the callback may keep it.
