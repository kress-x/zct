# zct on real projects, 2026-12-24

zct at `b2dc7f7`, with `//@ check` put at the top of each file and no other annotation. Nothing here was reported to the projects. Several of these bugs let a remote client or a file crash a program, so keep this folder private.

| Project, commit | Functions | Errors | Functions zct gave up on | Errors about ownership and borrowing, and a few syntax errors |
|---|---|---|---|---|
| http.zig `f9ee998` | 319 | 428 | 75 | 30 |
| websocket.zig `b37e0e5` | 226 | 257 | 75 | 17 |
| libvaxis `e596c1c` | 1,125 | 1,140 | 222 | 24 |
| zigimg `7bc6e14` | 821 | 1,061 | 239 | 32 |
| ghostty `3b9972e41` | 5,978 | 4,521 | 1,980 | 478 |
| zls `ceb8d3f` | 707 | 817 | 204 | 86 |

No crash and no hang. The longest run was ghostty's 1.25 s. Not counted as functions: 998 generic ones that no checked code calls, and 761 declared in the body of another.

## Bugs that a test confirms

Each crashes a build with safety checks at the line zct names. Valid input of the same kind works in the same test.

| Where | Input | zct said |
|---|---|---|
| http.zig `request.zig:483` | multipart `name="a\` | cannot prove pos + 1 < fields.len |
| http.zig `request.zig:470` | multipart `a;b=c` | cannot prove value_start <= value_end |
| websocket.zig `handshake.zig:114` | request line `GET HTTP/1.1` | cannot prove separator + 1 <= request_line.len - 9 |
| libvaxis `Parser.zig:1142` | `ESC [ c` | cannot prove sequence.len >= 4 |
| libvaxis `Parser.zig:1273` | `ESC [ ? 1 ; y` | cannot prove delim_idx + 1 <= sequence.len - 2 |
| libvaxis `Parser.zig:1389` | `ESC [ M` and a byte below 32 | cannot prove full_input[4] - 32 >= 0 |
| zigimg `pcx.zig:393` | xmin above xmax, or a width of 65,536 | cannot prove xmax - xmin >= 0, and + 1 <= 65535 |
| zigimg `netpbm.zig:165` | binary PGM or PPM with maximum 0 | cannot prove max_value != 0 |
| zigimg `netpbm.zig:224` | text PPM with maximum 0 | cannot prove header.max_value != 0 |
| zigimg `tga.zig:1083` | palette from entry 65,535 | cannot prove first_entry_index + length <= 65535 |
| zigimg `tga.zig:1086` | palette from entry 2 | cannot prove data_index < data.palette.len |
| zigimg `gif.zig:341` | empty NETSCAPE2.0 block | cannot prove 1 <= application_info.data.len |
| zigimg `gif.zig:552` | plain text block of 255 bytes | cannot prove sub_data_size + 1 <= 255 |

- The first and third libvaxis bugs are in its public pull request 473, opened on 2026-12-18. A search of the four trackers showed none of the others.
- A BMP with negative height, which the format allows for rows from top to bottom, crashes too, at `bmp.zig:302`. zct did not name that line, only `bmp.zig:168`, where the same height is converted again.

Four leaks, each confirmed with a test: websocket.zig `Pool.init` (`buffer.zig:225`), zigimg `Image.dupe`, `Image.fromRawPixels` and comments in PAM files. `fromRawPixels` leaks for any format it does not support, the others only when memory runs out.

Setting `pos + 1 == fields.len` in the check above `request.zig:483` makes that error go away.

## Bugs already fixed

`replay.py` checks the files of a past fix before and after it: 54 commits whose message names an overflow, a leak or the like. One touches no source file that was checked, and three are in files that Zig 0.17.1 cannot parse.

- Of the other 50, zct names the bug at the changed code in 19 (18 until libvaxis `8d842c8` was read again). That was judged by reading each one, among all other errors of the file.
- 19 of the 31 misses are in code where zct had given up on the function (or type). `why.py` lists them. Keeping the rest of the function finds only 4 of the 31, see `../README.md`.

## What zct gets wrong

- **It gives up on a function at the first construct it cannot read, and then hides the function's other errors too**, those before it included (`dropped.zig.txt`). That is 2,795 of 9,176 functions, 30%. Most often: `comptime` (500), `@ptrCast` (337), field access (162), `@bitCast` (143), names such as `void` or a C import (106), `@src` (103), capture by pointer (98), `@floatFromInt` (98), slicing (97).
- **`p.deinit(); gpa.destroy(p);`** of an arena made with `gpa.create` is right, and zct calls it a double free (`dropped.zig.txt`).
- **`return ReadError.InvalidData`** through a named error set does not count as an error, so zct thinks the `errdefer` does not run and reports a leak (`named_error.zig.txt`).
- `std.mem.startsWith`, `indexOfScalarPos` and similar have no contract, so an index they return cannot be proven.

## To repeat

`replay.py` and `why.py <replay.py>` expect the clones in `oss/`, zct in `bin/zct-b2dc7f7` and the scripts beside them. The `.zig.txt` files go at the end of the file they name, or beside zigimg's `zigimg.zig` as its root test.
