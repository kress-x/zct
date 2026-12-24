# What reading undefined memory costs to check, 2026-12-24

`prototype.patch` applies to `7168f5f`. It has no tests. It marks a local declared `= undefined`, and reports a read of it before code assigns it or a field or element of it, takes its address, slices it or calls a method on it. zct `7168f5f` reports nothing for any of this.

## On small programs

`undefined.zig.txt` has five functions that read undefined memory and one that does not. Run with `zig test`, all five give `aa` bytes. zct finds none. The prototype finds the first, a `u32` set on one path only. The others need elements, fields and allocations, which it does not track.

## On the six projects

11,327 functions with 3,465 uses of `= undefined`, of which 1,962 are local arrays. Two versions: one takes a local that a loop assigns for set after the loop, the other does not. `reports.txt` lists all 29.

| | Reports | Real reads | False |
|---|---|---|---|
| Set after a loop | 14 | 12 | 2 |
| Added when not | 15 | 3 | 12 |

- 11 of the 12 are in one test file of zls that reads `undefined` on purpose. The other is `selected` in ghostty's `src/cli/list_themes.zig:417`: it is set only if the filtered list has items, and `selected.len` is read later if the new list has some. Judged by reading.
- The 3 are one bug in zigimg, `src/formats/jpeg/Scan.zig:170`. A scan may name a component that the frame lacks, since the check before it also accepts one whose Huffman table exists. **Reproduced:** `jpeg_crash.zig.txt` writes a JPEG with zigimg, changes one byte, and reads it back: `index out of bounds: index 12297829382473034410, len 3`. That index is `0xAAAA...`, the undefined value. Any program that opens untrusted JPEGs is affected.
- False: the length of an array inside an undefined struct; a loop over an undefined array that ignores the items; ten arrays that a loop fills; one loop that runs at least once, since `entries[0]` was read before; one variable that is set whenever `state` has a certain value.

Neither bug is reported to its project, by Chris's decision, so this folder stays in the private repository.
