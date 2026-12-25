# What quiet-ownership finds, and what it cost, 2026-12-25

All numbers are from the six projects of `sample.md`, ReleaseFast builds, one run each, on a Mac with 12 cores.

## Milestones 1 and 2

| | `7168f5f` | with this change |
|---|---|---|
| Borrow conflicts reported as errors | 259 | 44 |
| Doubts | none | 147 of 11,327 checked functions, 1.30 for each 100 |
| Instructions, billions | 134.5 | 141.4, 1.05 times |
| Claims that zct cannot prove | 6,850 | 6,864: it now reads `@memmove`, which was one unsupported construct each |

A conflict here is an error that says `still borrows`. By project, errors then doubts: http.zig 2 and 7, websocket.zig 3 and 4, libvaxis 1 and 3, zigimg 1 and 1, ghostty 30 and 65, zls 7 and 67.

- The output is the same with 1 and with 8 threads, and between a ReleaseFast and a ReleaseSafe build.
- The four bugs of `stale.zig.txt` are errors, and its three functions without a bug give nothing.
- The replay of 54 past fixes loses no ownership bug. The five errors that are gone at one fix, ghostty `1a93d5395`, have nothing to do with it: that fix is about arithmetic.
- Five leaks are no longer reported in ghostty's `CApi.zig` and `sentry_envelope.zig` and zls's `DocumentStore.zig`. All five were false: the memory leaves in the result.
- Eight more false leaks are gone, in http.zig's `request.zig` (6) and in ghostty's `search/terminal.zig` and `snapshot/terminal.zig`. A method keeps the memory, and zct now reads that in its source.

## Milestone 3

Over the six projects, leaks go from 457 (`24b2b8c`) to 397, and moves of what is gone already from 9 to 6. Nine errors are new in ghostty and zls. Seven are leaks that zct reported one step too early before, and that are right if the allocator is no arena: `Config.zig:8571`, `sentry_envelope.zig:100` and `layout.zig:125` and `:226` lose what they got if a later step fails. The caller of the second one passes an arena. Task 3.1 has to find such callers.

- A literal takes its fields once all have their value, and a labeled block keeps its value also where zct does not know its type. This removes the errors 2 and 12 of the sample and 16 leaks `before this jump`.
- The parts of a value that is an error are not there either. That removes 20 leaks, most of them where a `return switch` "fails".
- `iter.deinit()` on a value whose type zct cannot read now means no leak. That removes 35 leaks in ghostty's `src/cli/` and `src/benchmark/`, and each of the 17 files has a `defer iter.deinit()`. Taken as a full `deinit` it gave 8 false errors, since zct cannot tell which part ends, and 3 false double frees where the value is a pointer.
- Leaks that stay are right ones as well: ghostty `src/config/Config.zig:5499` leaks `conds` if the `dupe` in the same literal fails, unless the allocator is an arena.

### Arenas from the callers (task 3.1)

Leaks go from 397 to 293: http 5 to 3, zigimg 17 to 16, ghostty 316 to 215, the others as they were. No error is new. I read the callers of the 46 functions that lost an error: 19 use the allocator of a `std.Build`, and the other 27 get an arena's in every call outside of tests. The borrow conflicts stay 44, and the doubts 149.

- The first version silenced more than it should. zct made no flow for a function that it cannot read in full, so the calls in one did not count, and a function whose only general-purpose allocator came from there looked like one that gets arenas only. The spec's scenario "One caller without" showed it, since zct cannot read `std.heap.smp_allocator` either. Such functions now have a flow for this search alone. That brought back 16 leaks and one borrow conflict, and showed that 6 more leaks are none, since such a function passes an arena.
- To take each function of a method's name as called, where zct does not know the receiver, costs no false leak in the six projects.
- `RepeatablePath.parseCLI` in ghostty's `path.zig` is called by reflection, so nothing seems to call it. The first version took its allocator for a general one, and that took `arena_alloc` of `Path.parse` its name. Four false leaks, gone since zct tells "general" from "cannot tell".

### Containers that grow in place (found by task 4.2)

- No error is new on the six projects, and four false ones are gone: two leaks at websocket.zig `client.zig:1357` and two borrow conflicts, at libvaxis `c_api.zig:267` and ghostty `gtk/ext/slice.zig:36`. Instructions go from 144.8 to 145.9 billion.
- The first version did not know the `deinit` of a part that came out of a callee, which gave false leaks in zls's `goto.zig`. The first fix freed everything below a freed part, and that hid a real leak: a `deinit` that forgets a field. The case `forgotten` in `grown_parts.zig` holds the difference.
- With `child_allocator` known, an `ArenaAllocator` had only handles as fields and counted as one, so a copy of it took nothing. That lost a double free after `var arena = self.arena; arena.deinit();`. A struct with a `deinit` is no handle. The case is `destroyedTwice`.

## Bugs it found

- ghostty `pkg/android-ndk/build.zig:172`: `latest_.name` keeps `file.name` of a directory iterator, whose buffer the next `iterator.next()` fills again, and line 186 uses it. Judged by reading, not by a test. Not reported to ghostty.
- websocket.zig `src/client/client.zig:357`: `key` is a slice of `encoded_key`, a variable of the block that the slice leaves, and lines 360 and 362 use it. Judged by reading, not by a test. Not reported to websocket.zig.
- zct itself, a use after free: the list of type bindings was saved by copying its struct, and an `append` to the original freed the items. A release build read the old values by luck. A safe build reported `name 'T'` in ghostty's `src/cli/args.zig`. Found because the two builds disagreed, not by zct. Fixed in `d520b67`.
- zct itself, an assertion that does not hold: a safe build of `5814834` stopped on zls and on ghostty. Fixed in `d520b67`, with the case `nested_generics.zig`.

## What went wrong on the way

- The first pass followed calls again at each use, so its cost grew without bound on zls. It now keeps what each function does and goes round until nothing changes.
- That search did not end either, once it told fields apart: a set of 24 places that overflowed became a smaller one, which could grow again. A set must only grow.
- A quieter rule for what containers hold also silenced `std.fmt.bufPrint` into the same buffer twice, a bug that the first version found. The case for the spec's scenario caught it. A writer's own `buffer` counts again.
- A loop that writes `b.* = 0` over the elements of its argument was no change at all. It is now a doubt, as the spec says.
- Letting each callee without source give back its arguments made 595 doubts, 5.25 for each 100 functions. With the types of the result and the arguments it was 196, against 188 before the change.
- My comparison of the errors with those of `7168f5f` looked for some messages only, and not for `points into`. So nine new errors went unread until the numbers here were checked. One is the bug in websocket.zig, and eight were false, all in ghostty. The causes: a callee that gets the address of a variable was taken to keep all its other arguments there, a value of a generic type was taken to be kept by a writer, and a value without a name ended with its statement. zct now reads what a callee keeps, and such a value lives as long as the block around it. The comparison now covers every message.
- The first fix for these let nothing behind a `vtable` keep anything, and lost the bug in `build.zig` above. The types now decide there.
- Using what a callee keeps for every parameter, and not only for those of a generic type, gave some 50 errors about cycles, nearly all in `build.zig` files. zct uses it there only to report no leak.

## Known misses

- A callee without source whose result type zct cannot read, such as the result of a function pointer, may give back its argument. zct counts an ownership gap there and no doubt.
- A pointer that a callee stores through a parameter that is not of a generic type gives no borrow, as before this change. zct reads that it is stored, but uses this only against false leaks.
