# Memory behind items that zct does not see, 2026-12-24

`items.zig.txt` and `removed.zig.txt`, checked with zct `7168f5f` and run with `zig test`:

| Function | The bug | When run | zct |
|---|---|---|---|
| `itemsLeak` | a list of buffers is deinitialized, not its buffers | leaks | silent |
| `itemsDouble` | two loops free the same items | panics, double free | silent |
| `itemsFreedThenUsed` | an item is read after a loop freed it | not run | silent |
| `itemsRight` | none | clean | silent, as it should be |
| `mapLeak` | a map is deinitialized, not its values | leaks | silent |
| `sliceOfSlices` | the outer slice is freed, not the inner one | leaks | silent |
| `Box.reset` | a new buffer replaces the old one | not run | silent |
| `popLeak` | a popped buffer is dropped | not run | silent |
| `clearLeak` | a list of values with a `deinit` is cleared | not run | silent, except for a failed `append` |

The sources of the six projects have 74 lists of slices or pointers and 121 uses of hash map types, and 77 loops on one line that free or deinitialize each item, counted with `grep`.
