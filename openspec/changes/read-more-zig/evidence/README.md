# What zct cannot read, 2026-12-24

4,122 different `unsupported construct` errors of zct `7168f5f` on all files of the six projects, 11,327 functions, grouped by a script from the message and the source at that place:

| Group | Errors |
|---|---|
| `comptime` conditions, `inline` loops, `@TypeOf`, `@import` and other compile-time code | 1,082 |
| Pointer casts: `@ptrCast`, `@ptrFromInt`, `@constCast`, `@intFromPtr`, `@alignCast`, `@fieldParentPtr` | 754 |
| Floats: literals, conversions, arithmetic with other types | 452 |
| Bit casts: `@bitCast`, `@fromBackingInt` | 194 |
| Field access, mostly `xs.ptr` | 253 |
| Slicing of values zct does not know | 130 |
| Captures by pointer and of the tag | 123 |
| Assignment to a part of a value | 55 |
| Atomics | 15 |
| Everything else | 1,064 |

The `comptime` conditions are mostly questions about the target (`builtin.os.tag == .windows`) or about build options (`!lib.feature(.input_encoding)`). 39 are `errdefer comptime unreachable`.

## Known from before

- In the prototype of `catch-past-bugs`, casts as values nothing is known of found no bug, and took 1,918 instead of 665 MB on ghostty.
- `comptime` conditions as any bool took 37 instead of 0.17 s on zigimg, since both branches are checked at every one.
