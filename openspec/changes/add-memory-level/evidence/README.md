# Errors by kind, 2026-12-24

zct `7168f5f` on all files of the six projects, with `//@ check` put on top of each file. Different error lines:

| Project | Functions | Cannot prove | Cannot read | Ownership and other |
|---|---|---|---|---|
| http.zig | 492 | 421 | 127 | 36 |
| websocket.zig | 324 | 242 | 119 | 34 |
| libvaxis | 1,311 | 1,053 | 285 | 38 |
| zigimg | 981 | 1,107 | 331 | 29 |
| ghostty | 7,283 | 2,969 | 3,013 | 539 |
| zls | 936 | 1,002 | 247 | 137 |
| All | 11,327 | 6,794 | 4,122 | 813 |

Rust's compiler reports nothing like the 6,794: it accepts an index or an addition that may be out of bounds, and lets it panic when run. So 58% of what a new user of zct sees is about something Rust does not promise.

In the same runs zct made 22,145 unchecked calls, 7,124 unchecked operations and 5,090 ownership gaps. Each is counted in the summary line, and none is an error.

`@memcpy(xs[0..3], xs[1..4])` passes zct and panics when run: `@memcpy arguments alias`.
