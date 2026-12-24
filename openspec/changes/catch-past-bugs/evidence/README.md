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
