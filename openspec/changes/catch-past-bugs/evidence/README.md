# Why zct misses past bugs, and what it would take, 2026-12-24

The trial of `report-around-gaps` replays 50 fixes of six public projects. With that change built, zct names 23 of the bugs at the fixed code. Each of the 27 others was read, and a prototype tried what could make zct find it. `prototype.patch` applies to `2a169ca`. It has no tests. The letters below are its switches, set with `ZX=GBLFP`.

## What finds bugs

| Change | Switch | Finds | Errors on the six projects |
|---|---|---|---|
| Check a generic function that no checked code calls once, with unknown types | G | ghostty `5e7714e71`, overflows in a ring buffer | 1,033 more |
| Read built-ins that do nothing at run time or only give a value, such as `@src`, `@bitSizeOf`, `@hasDecl` | B | ghostty `966318548`, an index past the end | 456 new, 301 gone |
| A field of a std type that zct's table leaves out, such as `ArenaAllocator.state`, is an unknown value | F | zls `d7b2f8e`, a leak on an error | 25 new, 18 gone |
| A value stored as a struct or union literal keeps what its fields borrow | P, with F | ghostty `a41248013`, a use after free that crashed the program | 4 more |
| `continue` of a labeled switch goes round like a loop | by hand | zls `80b8dd1`, three overflows | not measured |
| The length of an array may be a constant of std, such as `std.Io.Dir.max_path_bytes` | by hand | ghostty `2d1f9cf10`, a write one past the end | not measured |

Each of the six errors is at the code the fix changes and goes away with the fix. That makes 29 of 50. "By hand" means the source was rewritten to what zct would see, `while (true)` with a `switch` and the number 1024, since the prototype does not have the two. It has a switch L, which reads a labeled switch but not its `continue`. That finds nothing.

zls `48c1075`, an overflow, needs no change: zct finds it when it gets all files of the project instead of only the two the fix touches. That makes 30.

http.zig `c0134f9` is one of three fixes left out of the 50, since Zig 0.17.1 cannot parse the file. With its `**` rewritten, zct finds it. The other two then stop at a `comptime`.

## The cost

G, B, L, F and P together, one run each, all files of the six projects, against `2a169ca`:

| Project | Errors | Instructions, billions | Memory |
|---|---|---|---|
| http.zig | 475 to 580 | 3.50 to 4.28 (1.22 times) | 105 to 121 MB |
| websocket.zig | 329 to 389 | 1.71 to 2.19 (1.28 times) | 67 to 75 MB |
| libvaxis | 1,354 to 1,373 | 26.50 to 26.84 (1.01 times) | 1,375 to 1,379 MB |
| zigimg | 1,302 to 1,465 | 6.94 to 8.38 (1.21 times) | 170 to 212 MB |
| ghostty | 5,906 to 6,466 | 65.60 to 70.96 (1.08 times) | 611 to 674 MB |
| zls | 1,190 to 1,391 | 14.84 to 19.84 (1.34 times) | 321 to 382 MB |

1,108 more errors, 10%: 635 claims it cannot prove, 338 constructs it cannot read, 135 about ownership.

`new_ownership.txt` lists the 136 new ownership errors. About 20 were read:

- One is a real leak in zls today: `src/main.zig:338` returns `.failure`, which is no error, so the `errdefer` of `arena_allocator` does not run. Judged by reading, not by a test. It is not reported to zls.
- 8 in ghostty's `viewer.zig` and one each in zls's `configuration.zig` and `main.zig:341` are false: the code stores `arena.state`, which hands the arena over, often in a `defer`. The change must know that.
- The 4 that P adds follow the borrow rule but are no bugs. Two are a value that points at its pool, which points back at it.
- The others read are the borrow rule on linked lists and on objects that hold a pointer to their owner.

## What did not work

- **Casts** (`@ptrCast`, `@bitCast`, `@floatFromInt` and others as any value of the target type): 671 fewer unread constructs, no bug found, and ghostty takes 1,918 against 665 MB. Reading `@ptrCast` would also break the rule that values of different types never share memory.
- **`comptime` in a condition as any bool**: no bug found, and zigimg takes 37 against 0.17 s, ghostty 6.5 s and 6 GB, since both branches are checked.
- **Keeping `self.next` when code calls a method of `self.list`**: works in small cases, and changes none of the 10,556 errors on the six projects.
- **A rule that `gpa.destroy(p)` needs a `deinit` of each field of `p` that has one**, for libvaxis `cf6e419`: 9 new errors, all 9 false when read, and the bug is still missed.
- The first prototype crashed on zigimg: it read a local that holds a type as a value, so a call and its callee disagreed on the number of arguments.

## The 20 that stay missed

- 9 are wrong logic, wrong behaviour or a race, and nothing in the code says what is right: ghostty `078c188f0`, `1a93d5395`, `6f3a4fade`, `f6a8f0b71`, `2d28705f5`, http.zig `a7f4ee5`, `cfc9987`, libvaxis `a367b89`, websocket.zig `e1f0ab4`. A struct rule on the scroll region could catch `1a93d5395`, if someone writes it.
- 5 use names that the std of 0.17.1 no longer has, such as `ArrayListUnmanaged`, so zct cannot see what the code does: zls `572a4c4`, `290ed6e`, `a6f7e80`, `ef89483`, libvaxis `3a382ea`. The shape of `ef89483`, written with today's std, is found. The other four were not tried that way.
- 2 are no bugs zct could name: ghostty `0aa2f7caf` rewrites the fix before it, and `0d4418ac2` overflows only where `usize` has 32 bits, while zct assumes 64.
- 4 need more: libvaxis `cf6e419` (the rule above), zigimg `9cab251` (G names the overflow at the right line, but still names it after the fix), ghostty `b029a3aa2` (the type depends on a build option), zls `fd043da` (a contract for `MultiArrayList.items`).

## To repeat

`all_files.py <zct> <project>:<commit>...` checks all files of a project before and after a fix, and prints what goes and comes. It expects the clones in `oss/` and zct in `bin/`, beside it. `replay.txt` is the replay of all 54 fixes with the prototype, where only the files a fix touches are checked.

## What the build showed

Added while `catch-past-bugs` was built, task by task.

### Borrows in literals (tasks 2.1 and 2.2)

All files of the six projects, before and after. Four errors are new, none is gone, and none of the four is a bug:

| Error | Why it is no bug |
|---|---|
| websocket.zig `src/server/handshake.zig:394`, `state` leads back to `states` | Each state points at its pool, which owns the states. A cycle by design, which zct says it does not track. |
| zigimg `src/formats/tiff.zig:352` and `:360`, `read_stream` changes while `self.ifd` borrows from it | `IFD` keeps the pointer to the stream, but only `readTags` uses it, and that seeks first. |
| ghostty `src/termio/Termio.zig:399`, `self` changes while `data` borrows from it | `data.mailbox` points at `self.mailbox`. The call gets both and leaves the mailbox alone. |

Lines are those of the checked copies, which have a `//@ check` line more.

### The state of an arena

The first version moved the arena into the literal at `.arena = arena.state`. That gave false errors where a later field of the literal fails, or where the list it is appended to cannot grow, since the `errdefer` then ends an arena that zct took for moved: two in ghostty's `viewer.zig`, two in zls's `main.zig`. Now the arena stays the function's until memory that lives on gets the state. All four are gone, and nothing else changed.

`promote` has no contract. A state that is promoted again in the same function counts as a leak of the arena.

### Generic functions without a caller (task 3.1)

All files of the six projects, before and after: 971 new errors, none gone. 570 are constructs zct cannot read, 334 are claims it cannot prove, 67 are about ownership. They were not read one by one.

| Project | Errors | Instructions, billions |
|---|---|---|
| http.zig | 475 to 584 | 3.52 to 4.30 |
| websocket.zig | 330 to 395 | 1.71 to 2.18 |
| libvaxis | 1,353 to 1,376 | 26.67 to 27.30 |
| zigimg | 1,329 to 1,467 | 8.06 to 8.40 |
| ghostty | 5,938 to 6,521 | 68.58 to 71.85 |
| zls | 1,333 to 1,386 | 19.84 to 20.03 |

Two things the prototype got wrong:

- A generic function that only another uncalled one calls, say as `next(u8, n)`, was checked twice, for `u8` and for any type: 20 errors came double, each with a note that was not true. What a check for any type finds now waits until all others are done, and is dropped if a call has given the function a type.
- The note said that no checked code calls the function. zct queues no check for a call from another file, so the note now says "in this file".

### Labeled switches (task 1.4)

`break :label` out of a labeled `switch` used to end the path in the ownership check without a word, so what followed was never checked. That is fixed too.

A tagged union that is freed in its own prong still counts as a leak in a round that gives the union another variant. A plain `switch` has the same false error, from before this change: a prong with a capture says nothing about what the other variants own.

### The past bugs again (task 4.1)

`replay_built.txt` is the replay with the finished change. zct finds 29 of the 50, the 23 from before and the six this change is for, and each goes away with its fix:

| Fix | Error at the code before it |
|---|---|
| ghostty `5e7714e71` | `src/datastruct/circ_buf.zig:155`, `:285` and `:306`, overflows |
| ghostty `966318548` | `src/terminal/bitmap_allocator.zig:322`, `i < bitmaps.len` |
| ghostty `a41248013` | `src/terminal/tmux/viewer.zig:861`, `windows` is deinitialized while `actions` still borrows from it |
| ghostty `2d1f9cf10` | `src/os/path.zig:35`, `path_len < path_buf.len` |
| zls `d7b2f8e` | `src/configuration.zig:57`, a leak of `arena_allocator` if a later step fails |
| zls `80b8dd1` | `src/features/completions.zig:1199`, `:1237` and `:1245`, `token_index - 1` |

Given all files of the project, zct also finds zls `48c1075`: 30 of 50.

### The six projects at the end (task 4.2)

No run crashes. The 13 crashes and 4 leaks of the trial are all still named (`bugs.py` of `report-around-gaps`). Medians of five runs, before this change and after, on a Mac with 12 cores:

| Project | Errors | Seconds | Memory, MB | Instructions, billions |
|---|---|---|---|---|
| http.zig | 475 to 584 | 0.09 to 0.11 | 110 to 127 (1.15 times) | 3.49 to 4.26 (1.22 times) |
| websocket.zig | 329 to 395 | 0.05 to 0.06 | 71 to 76 (1.06 times) | 1.70 to 2.17 (1.28 times) |
| libvaxis | 1,354 to 1,376 | 0.91 to 0.92 | 1,377 to 1,381 (1.00 times) | 26.79 to 27.21 (1.02 times) |
| zigimg | 1,302 to 1,467 | 0.14 to 0.16 | 169 to 218 (1.29 times) | 6.90 to 8.35 (1.21 times) |
| ghostty | 5,906 to 6,521 | 1.17 to 1.26 | 664 to 690 (1.04 times) | 65.41 to 71.49 (1.09 times) |
| zls | 1,190 to 1,386 | 0.27 to 0.38 | 357 to 397 (1.11 times) | 14.82 to 19.92 (1.34 times) |

The limit was 1.5 times. `zig build test` passes on macOS (arm64) and Linux (x86_64).

### A leak in today's ghostty

`sessionChanged` in `src/terminal/tmux/viewer.zig` promotes the arena of `replacement`, allocates in it with `actions.append`, and saves its state back only after two more calls that may fail. If one does, `replacement.deinit()` frees the old, empty state, and what the arena allocated leaks. It needs a failed allocation. Judged by reading, not by a test, and not reported to ghostty.
