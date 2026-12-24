# Prototype of keeping a function's other errors, 2026-12-24

`prototype.patch` applies to `b2dc7f7`. It has no tests. `real-projects/` holds the trial that led to this change.

Two versions were tried on the six projects and on the 32 past bugs that zct had missed:

- **Stop** (`go_on = false`): the path ends at the construct zct cannot read. The errors before it, and those of other paths, are reported.
- **Go on** (`go_on = true`): the construct is a value zct knows nothing of, and the path goes on.

| | Today | Stop | Go on |
|---|---|---|---|
| Past bugs found, of 50 | 18 | 22 | 23 |
| http.zig, with its tests and examples | 0.29 s, 91 MB | 1.25 s, 207 MB | 1.16 s, 220 MB |
| websocket.zig, the same | 0.15 s, 55 MB | 0.11 s, 67 MB | 0.39 s, 385 MB |
| libvaxis, the same | 1.52 s, 1,350 MB | 2.94 s, 2,530 MB | 2.48 s, 2,575 MB |
| zigimg, the same | 0.18 s, 141 MB | 0.35 s, 352 MB | 39.81 s, 825 MB |
| zls | 0.28 s, 185 MB | 0.35 s, 350 MB | 1.16 s, 1,298 MB |
| ghostty | 1.24 s, 556 MB | 3.98 s, 3,730 MB | not run after the last fix |

One run each, so the times are rough.

- Stop finds websocket.zig `5afb9a3`, libvaxis `35252a3`, zigimg `a3793d8` and zls `2d56313`: three overflows and an index, each judged by reading the fix. Go on adds ghostty `966318548`, an index. The replays are in `replay_stop.txt` and `replay_go_on.txt`.
- Stop adds 2,409 errors to the six projects: 1,413 claims it cannot prove, 432 constructs it cannot read on other paths, and 564 about ownership.
- The ownership errors looked at are mostly false. In zigimg, one `if` that fails gets a leak for the fields of every variant of a union. None of the four bugs is about ownership.

## Mistakes on the way

- The trial's notes suggested that giving up on functions explains 19 of the 32 misses. Mostly it does not: with the functions read to their end, 14 of the 19 are still missed.
- The first version crashed on four of the six projects, since it kept the state of a statement that had ended half-way.

## Ownership errors before and after the two fixes

All files of the six projects, compared with the commit before. Each error that went was read.

- A value in an allocation: 10 went, none came. http.zig `t.zig:148` and `worker.zig:1946`; libvaxis `InternalScreen.zig:171` and `:189`; ghostty `OpenURI.zig:260` and `Screen.zig:204`, `:741`, `:1672`, `:2881`, `:2920`. All were false: each deinitializes the value and then destroys the allocation.
- An error named through its set: 7 went and 2 came, all in zigimg. 3 were false: `farbfeld.zig:88`, `jpeg/huffman.zig:64`, `tiff.zig:360`, each with an `errdefer`. The other 4 are about `encoder` in `gif.zig`, which nothing deinitializes. zct now names it once per function, at the first exit (`:1645` and `:1777`), instead of twice.
- The 13 crashes and 4 leaks of the trial are all still named (`real-projects/bugs.py`).
