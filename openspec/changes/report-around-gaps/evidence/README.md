# Prototype of keeping a function's other errors, 2026-12-24

`prototype.patch` applies to `b2dc7f7`. It has no tests. `real-projects/` holds the trial that led to this change.

Two versions were tried on the six projects and on the 31 past bugs that zct had missed:

- **Stop** (`go_on = false`): the path ends at the construct zct cannot read. The errors before it, and those of other paths, are reported.
- **Go on** (`go_on = true`): the construct is a value zct knows nothing of, and the path goes on.

| | Today | Stop | Go on |
|---|---|---|---|
| Past bugs found, of 50 | 19 | 23 | 24 |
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

- The trial's notes suggested that giving up on functions explains 19 of the 31 misses. Mostly it does not: with the functions read to their end, 14 of the 19 are still missed.
- The first version crashed on four of the six projects, since it kept the state of a statement that had ended half-way.

## Ownership errors before and after the two fixes

All files of the six projects, compared with the commit before. Each error that went was read.

- A value in an allocation: 10 went, none came. http.zig `t.zig:148` and `worker.zig:1946`; libvaxis `InternalScreen.zig:171` and `:189`; ghostty `OpenURI.zig:260` and `Screen.zig:204`, `:741`, `:1672`, `:2881`, `:2920`. All were false: each deinitializes the value and then destroys the allocation.
- An error named through its set: 7 went and 2 came, all in zigimg. 3 were false: `farbfeld.zig:88`, `jpeg/huffman.zig:64`, `tiff.zig:360`, each with an `errdefer`. The other 4 are about `encoder` in `gif.zig`, which nothing deinitializes. zct now names it once per function, at the first exit (`:1645` and `:1777`), instead of twice.
- The 13 crashes and 4 leaks of the trial are all still named (`real-projects/bugs.py`).

## Contracts

- `tests/random_contracts.zig` calls each of the 15 functions with 100,000 random inputs. None breaks its contract. Each contract was also made wrong in up to three ways, 24 in all, such as `i + 1 < slice.len`, and the test caught all 24.
- On the six projects, 209 index and overflow errors went and 5 borrow conflicts came, where code writes to a buffer while a trimmed part of it is still in use: websocket.zig `handshake.zig:68` and ghostty `args.zig:1524` and `:1525`. 28 more came in the tests of zls, see D4 in `../design.md`. The errors that went are claims zct now proves. A sample of about 45 was read, not all.

## The whole change, before and after

`b2dc7f7` against the finished change, all files of the six projects. `gone.txt` lists the 220 errors that went. The 13 crashes and 4 leaks of the trial are still named.

| Project | Errors | Cannot read | Cannot prove | Ownership and other |
|---|---|---|---|---|
| http.zig | 439 to 475 | 77 to 87 | 332 to 360 | 30 to 28 |
| websocket.zig | 271 to 329 | 79 to 87 | 175 to 224 | 17 to 18 |
| libvaxis | 1,197 to 1,354 | 264 to 283 | 901 to 1,041 | 32 to 30 |
| zigimg | 1,050 to 1,302 | 234 to 270 | 784 to 1,005 | 32 to 27 |
| ghostty | 4,915 to 5,906 | 2,349 to 2,712 | 2,073 to 2,703 | 493 to 491 |
| zls | 979 to 1,190 | 238 to 285 | 648 to 812 | 93 to 93 |

Five runs each, in turns, on a Mac that was busy with other programs, so the instructions say more than the times.

| Project | Time, fastest and slowest | Memory, most | Instructions, billions, median |
|---|---|---|---|
| http.zig | 0.11-0.31 to 0.10-0.30 s | 121 to 118 MB | 3.29 to 3.50 (1.07 times) |
| websocket.zig | 0.06-0.16 to 0.05-0.16 s | 62 to 74 MB | 1.39 to 1.71 (1.23 times) |
| libvaxis | 0.96-1.81 to 0.96-1.93 s | 1,361 to 1,375 MB | 24.57 to 26.80 (1.09 times) |
| zigimg | 0.14-0.33 to 0.17-0.28 s | 142 to 171 MB | 5.09 to 6.93 (1.36 times) |
| ghostty | 1.34-3.02 to 1.38-4.04 s | 600 to 626 MB | 50.56 to 65.80 (1.30 times) |
| zls | 0.25-0.47 to 0.32-0.47 s | 245 to 350 MB (1.43 times) | 9.48 to 14.90 (1.57 times) |

`replay_built.txt` is the replay of the past bugs with the finished change: 23 of 50 found, the 19 of before and the 4 of "stop".

These counts were one lower until 2026-12-24. libvaxis `8d842c8` had been judged a miss, but zct names `col + w` on the line that the fix changes, before this change too.

