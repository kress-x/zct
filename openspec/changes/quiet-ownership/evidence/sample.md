# 30 ownership errors, read one by one, 2026-12-24

Drawn at random (seed 20261224) from the 798 ownership errors outside of test folders that zct `7168f5f` reports on the six projects. Judged by one reader, Claude, from the code around each. Line numbers are those of the checked copies, which have a `//@ check` line more.

1 is a bug, 28 are not, 1 is unclear. With a sample of 30, the share of false alarms is likely between about 79% and 98%.

Corrected on 2026-12-25: error 1 was judged a bug at first, but its allocator is an arena's in the only caller.

| Verdict | Count |
|---|---|
| reads | 7 |
| arena | 7 |
| field | 5 |
| literal | 3 |
| bug | 1 |
| copy | 2 |
| tag | 2 |
| content | 2 |
| unclear | 1 |

| | Error | Verdict | Why |
|---|---|---|---|
| 1 | zigimg src/formats/gif.zig:164:13: leak: 'new_sub_image' is not destroyed if this fails | arena | The only caller passes the allocator of `self.arena_allocator`. |
| 2 | ghostty src/font/SharedGridSet.zig:136:18: use after move: 'c' is already moved | literal | `c` moves into a literal whose later field fails, so the `errdefer` is right. |
| 3 | zls src/tools/config_gen.zig:1025:28: 'args_it' changes while 'config_path' still borrows from it | reads | `next()` of an argument iterator. |
| 4 | ghostty src/terminal/c/abi/check.zig:515:30: leak: 'names' is not deinitialized if this fails | arena | Its callers pass an arena. |
| 5 | ghostty src/terminal/tmux/control.zig:387:26: 'self.buffer' changes through 'line' while 'cmd' still borrows from it | reads | A regex search gets the line and changes nothing. |
| 6 | ghostty src/terminal/kitty/graphics_exec.zig:1003:5: 'terminal' changes while 'storage' still borrows from it | field | Another part of `terminal` changes. |
| 7 | ghostty src/cli/list_themes.zig:184:9: leak: 'arena' is not deinitialized before this return | bug | Nothing ends `arena` on any return. |
| 8 | http.zig src/worker.zig:662:33: 'self' changes while 'thread_pool' still borrows from it | field | Another field of `self` changes. |
| 9 | ghostty src/cli/ssh_cache.zig:302:35: leak: 'entries' is not deinitialized before this return | arena | The caller passes an arena. |
| 10 | zls src/analysis.zig:6272:5: leak: 'scope_iterator.next()' is not freed before it goes out of scope | copy | The value is an index, not memory. |
| 11 | zls src/tools/config_gen.zig:1009:27: 'args_it' changes while 'version_data_path' still borrows from it | reads | As 3. |
| 12 | ghostty src/terminal/kitty/graphics_exec.zig:1158:9: leak: '.init(io, alloc, cmd, storage.image_limits, storage.total...' is not deinitialized before this jump | literal | The value is the result of a block. |
| 13 | ghostty src/Surface.zig:900:4: 'queueIo' uses up 'msg' on some paths only, so its caller cannot know who owns it | tag | The tag of `msg` says who owns it. |
| 14 | http.zig src/request.zig:1360:29: 'self' changes while 'ck' still borrows from it | field | Another field of `self` changes. |
| 15 | ghostty src/terminal/render.zig:894:13: 'self.row_data' changes through 'cells' while 'self.row_data.items(.arena)' still borrows from it | field | Another column of the same list changes. |
| 16 | http.zig src/buffer.zig:126:12: 'free' uses up 'buffer.data' on some paths only, so its caller cannot know who owns it | tag | The type of the buffer says who owns it. |
| 17 | ghostty src/build/GhosttyXcodebuild.zig:61:34: leak: 'env_map' is not destroyed if this fails | arena | The allocator of a build is an arena. |
| 18 | libvaxis src/Vaxis.zig:320:9: leak: 'screen_last.buf' is not freed if this fails | literal | There is an `errdefer`, and the value moves into the result. |
| 19 | ghostty src/cli/args.zig:1525:17: 'entry' changes while 'value' still borrows from it | content | Bytes move inside one buffer. |
| 20 | zls src/features/hover.zig:92:28: 'decl_handle' changes while 'tree' still borrows from it | reads | `nameToken()` reads. |
| 21 | zls src/bsp.zig:945:9: 'multi_reader' changes while 'client.in' still borrows from it | reads | The callee reads from the reader. |
| 22 | ghostty src/cli/ssh.zig:89:17: leak: 'alloc.dupe(u8, rest)' is not freed if this fails | arena | The options hold an arena. |
| 23 | ghostty src/cli/ssh.zig:738:18: leak: 'control_path_opt' is not freed if this fails | arena | The function makes an arena. |
| 24 | ghostty src/terminal/c/osc.zig:39:5: 'parser_' is deinitialized while 'alloc' still borrows from it | copy | An `Allocator` copied out before the `deinit`. |
| 25 | ghostty src/build/GhosttyResources.zig:245:5: leak: 'steps' is not deinitialized before this return | arena | The allocator of a build is an arena. |
| 26 | ghostty src/termio/shell_integration.zig:676:5: leak: 'prependEnv( stack_alloc, env.get(xdg_data_dirs_key) orels...' is not freed before it goes out of scope | unclear | A stack buffer with a fallback: a leak only if the text is long and the fallback is no arena. |
| 27 | ghostty src/terminal/tmux/control.zig:296:26: 'self.buffer' changes through 'line' while 'cmd' still borrows from it | reads | As 5. |
| 28 | ghostty src/terminal/render.zig:1630:25: 'row_data' changes through 'row_highlights' while 'row_arenas[range.start..range.end]' still borrows from it | field | Another column of the same list changes. |
| 29 | ghostty src/cli/args.zig:1526:17: 'entry' changes while 'key' still borrows from it | content | As 19. |
| 30 | zls src/tools/config_gen.zig:1009:27: 'args_it' changes while 'langref_version' still borrows from it | reads | As 3. |
