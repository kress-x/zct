<!-- covers: src/inet/ src/normalize.zig bench/compare.zig -->

# The normalizer and an interaction-net evaluator

<!-- `zig build compare` writes this file. Do not edit it. -->

zct normalizes core terms with its own evaluator, `src/normalize.zig`. `src/inet/` holds another one, ported from Victor Taelin's abstract-algorithm, which reduces terms as interaction nets. This report compares them on every term that the normalizer got while `zig build test` runs the files in `tests/` and `examples/bugs/`, and while the benchmark runs.

## Conclusion

The checker keeps its normalizer. On the benchmark's terms the interaction net takes 2.8x the normalizer's time for a normal form and 8.7x for its head alone. It fails on 11 of all 49254 terms where the normalizer does not. The rule is to switch only for an evaluator that is faster on the benchmark and right on every term.

## Terms

| | Calls | Calls recorded | Different terms |
|---|---:|---:|---:|
| Tests | 1060579 | 1060579 | 47620 |
| Benchmark | 146197 | 146197 | 3976 |

Terms that differ only in the variables around them count as one. A value that a term uses more than once is a `let`, as the checker's scopes share it, and `#0`, `#1` and so on are the variables around the term. Each evaluator gets 100 ms for a term.

## Results

| Result | Terms |
|---|---:|
| same normal form | 48837 |
| interaction net gives another normal form | 0 |
| interaction net runs out of time | 11 |
| interaction net grows past its limit | 0 |
| interaction net spells no term | 0 |
| normalizer runs out of time, interaction net does not | 0 |
| neither gives a normal form in time | 406 |

## Time

| | Normalizer | Interaction net | Ratio |
|---|---:|---:|---:|
| Each term once, normal form | 2.95 s | 5.74 s | 1.9x |
| Each term once, head only | 13.97 ms | 0.11 s | 7.9x |
| Tests, each call, normal form | 5.42 s | 10.51 s | 1.9x |
| Tests, each call, head only | 57.55 ms | 0.47 s | 8.1x |
| Benchmark, each call, normal form | 41.57 ms | 0.12 s | 2.8x |
| Benchmark, each call, head only | 6.39 ms | 55.74 ms | 8.7x |

These are the terms that both evaluators finish. The checker compares types from the head down and stops at the first difference, so it seldom needs a whole normal form: the times for the head alone are nearer to its use. The interaction net's time includes translating the term to a net and, for a normal form, reading it back.

## Terms that only the normalizer gets right

The number is the term's place in `zig-out/comparison.tsv`.

| Number | Result | Calls | Normalizer | Term |
|---:|---|---:|---:|---|
| 20285 | interaction net runs out of time | 1 | 62.14 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 20404 | interaction net runs out of time | 1 | 62.31 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 20537 | interaction net runs out of time | 1 | 62.07 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 20681 | interaction net runs out of time | 1 | 62.40 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 35828 | interaction net runs out of time | 1 | 62.84 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 35866 | interaction net runs out of time | 1 | 61.64 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 35968 | interaction net runs out of time | 1 | 62.06 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 36080 | interaction net runs out of time | 1 | 61.06 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 37419 | interaction net runs out of time | 2 | 74.85 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 37421 | interaction net runs out of time | 4 | 73.67 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 37422 | interaction net runs out of time | 2 | 74.60 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |

## The normalizer's slowest terms

| Normalizer | Interaction net | Rewrites | Term |
|---:|---:|---:|---|
| 0.23 s | 0.10 s | 90 | `let v = sub(sub(sub(#1, #2), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#1, #2)), ceil: lt(sub(#1, #2), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.22 s | 0.10 s | 96 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.22 s | 0.10 s | 108 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.22 s | 0.10 s | 123 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.21 s | 0.10 s | 122 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.21 s | 0.10 s | 103 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.21 s | 0.10 s | 114 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.21 s | 0.10 s | 90 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.21 s | 0.10 s | 87 | `let v = sub(sub(sub(#1, #2), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#1, #2)), ceil: lt(sub(#1, #2), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.21 s | 0.10 s | 106 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |

## The interaction net's slowest terms

| Normalizer | Interaction net | Rewrites | Term |
|---:|---:|---:|---|
| 0.11 s | 0.13 s | 1534 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = at(v', #0, 0); let v'''' = value(Int, v); let v''''' = v''''(v'''(0, ?0, ?1)); let...` |
| 0.10 s | 0.13 s | 66 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.11 s | 0.12 s | 1534 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = at(v', #0, 0); let v'''' = value(Int, v); let v''''' = v''''(v'''(0, ?0, ?1)); let...` |
| 0.11 s | 0.12 s | 66 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.11 s | 0.12 s | 1534 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = at(v', #0, 0); let v'''' = value(Int, v); let v''''' = v''''(v'''(0, ?0, ?1)); let...` |
| 0.11 s | 0.12 s | 1534 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = at(v', #0, 0); let v'''' = value(Int, v); let v''''' = v''''(v'''(0, ?0, ?1)); let...` |
| 62.40 ms | 0.10 s | 1535 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 61.64 ms | 0.10 s | 1628 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 62.84 ms | 0.10 s | 1628 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 0.21 s | 0.10 s | 93 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
