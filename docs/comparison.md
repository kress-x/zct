<!-- covers: src/inet/ src/normalize.zig bench/compare.zig -->

# The normalizer and an interaction-net evaluator

<!-- `zig build compare` writes this file. Do not edit it. -->

zct normalizes core terms with its own evaluator, `src/normalize.zig`. `src/inet/` holds another one, ported from Victor Taelin's abstract-algorithm, which reduces terms as interaction nets. This report compares them on every term that the normalizer got while `zig build test` runs the files in `tests/` and `examples/bugs/`, and while the benchmark runs.

## Conclusion

The checker keeps its normalizer. On the benchmark's terms the interaction net takes 2.7x the normalizer's time for a normal form and 6.2x for its head alone. It fails on 14 of all 49918 terms where the normalizer does not. The rule is to switch only for an evaluator that is faster on the benchmark and right on every term.

## Terms

| | Calls | Calls recorded | Different terms |
|---|---:|---:|---:|
| Tests | 1045457 | 1045457 | 48290 |
| Benchmark | 143431 | 143431 | 4058 |

Terms that differ only in the variables around them count as one. A value that a term uses more than once is a `let`, as the checker's scopes share it, and `#0`, `#1` and so on are the variables around the term. Each evaluator gets 100 ms for a term.

## Results

| Result | Terms |
|---|---:|
| same normal form | 49501 |
| interaction net gives another normal form | 0 |
| interaction net runs out of time | 14 |
| interaction net grows past its limit | 0 |
| interaction net spells no term | 0 |
| normalizer runs out of time, interaction net does not | 0 |
| neither gives a normal form in time | 403 |

## Time

| | Normalizer | Interaction net | Ratio |
|---|---:|---:|---:|
| Each term once, normal form | 2.34 s | 5.67 s | 2.4x |
| Each term once, head only | 15.77 ms | 0.11 s | 7.1x |
| Tests, each call, normal form | 4.14 s | 9.78 s | 2.4x |
| Tests, each call, head only | 72.24 ms | 0.44 s | 6.1x |
| Benchmark, each call, normal form | 41.32 ms | 0.11 s | 2.7x |
| Benchmark, each call, head only | 8.37 ms | 51.66 ms | 6.2x |

These are the terms that both evaluators finish. The checker compares types from the head down and stops at the first difference, so it seldom needs a whole normal form: the times for the head alone are nearer to its use. The interaction net's time includes translating the term to a net and, for a normal form, reading it back.

## Terms that only the normalizer gets right

The number is the term's place in `zig-out/comparison.tsv`.

| Number | Result | Calls | Normalizer | Term |
|---:|---|---:|---:|---|
| 20505 | interaction net runs out of time | 1 | 55.02 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 20624 | interaction net runs out of time | 1 | 49.69 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 20757 | interaction net runs out of time | 1 | 44.16 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 20901 | interaction net runs out of time | 1 | 44.22 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 36159 | interaction net runs out of time | 1 | 53.65 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 36197 | interaction net runs out of time | 1 | 51.59 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 36299 | interaction net runs out of time | 1 | 56.34 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 36411 | interaction net runs out of time | 1 | 56.49 ms | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 37747 | interaction net runs out of time | 2 | 60.09 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 37749 | interaction net runs out of time | 4 | 60.92 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 37750 | interaction net runs out of time | 2 | 60.30 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 37751 | interaction net runs out of time | 4 | 83.39 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 37752 | interaction net runs out of time | 14 | 83.87 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 37756 | interaction net runs out of time | 6 | 84.02 ms | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |

## The normalizer's slowest terms

| Normalizer | Interaction net | Rewrites | Term |
|---:|---:|---:|---|
| 0.21 s | 0.10 s | 3177 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 0.21 s | 0.10 s | 639 | `let v = \|r\| struct { low: le(0, r), high: le(r, 18446744073709551615) }; let v' = value(Int, v); let v'' = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v''' = Subset(Int, v''); let v'''' = S...` |
| 0.21 s | 0.10 s | 5480 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 0.21 s | 0.10 s | 4347 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = at(v', #0, 0); let v'''' = value(Int, v); let v''''' = v''''(v'''(0, ?0, ?1)); let...` |
| 0.21 s | 0.10 s | 639 | `let v = \|r\| struct { low: le(0, r), high: le(r, 18446744073709551615) }; let v' = value(Int, v); let v'' = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v''' = Subset(Int, v''); let v'''' = S...` |
| 0.21 s | 0.10 s | 7148 | `let v = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v, \|n\| \|_\| \|_'\| \|_''\| let _''' = @as(v, \|n'\| \|_'''\| \|_''''\| \|_'''''\| let _'''''' = @as(v, \|n''\| \|_''''''\| \|_''''''...` |
| 0.20 s | 0.10 s | 10396 | `let v = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v, \|n\| \|_\| \|_'\| \|_''\| let _''' = @as(v, \|n'\| \|_'''\| \|_''''\| \|_'''''\| let _'''''' = @as(v, \|n''\| \|_''''''\| \|_''''''...` |
| 0.20 s | 0.10 s | 5669 | `let v = \|r\| struct { low: le(0, r), high: le(r, #0), floor: le(mul(r, #1), #0), ceil: lt(#0, add(mul(r, #1), #1)) }; let v' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; ...` |
| 0.20 s | 0.10 s | 639 | `let v = \|r\| struct { low: le(0, r), high: le(r, 18446744073709551615) }; let v' = value(Int, v); let v'' = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v''' = Subset(Int, v''); let v'''' = S...` |
| 0.20 s | 0.10 s | 3177 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |

## The interaction net's slowest terms

| Normalizer | Interaction net | Rewrites | Term |
|---:|---:|---:|---|
| 49.69 ms | 0.12 s | 1535 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 84.02 ms | 0.12 s | 66 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 83.39 ms | 0.12 s | 65 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 44.16 ms | 0.11 s | 1535 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 44.22 ms | 0.11 s | 1535 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = refine(Int, v); let v'' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v'', \|n\| \|_\| \|_'\| \|_''\| let _''...` |
| 0.12 s | 0.10 s | 114 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.12 s | 0.10 s | 146 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 0.11 s | 0.10 s | 78 | `let v = sub(sub(sub(#0, #1), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#0, #1)), ceil: lt(sub(#0, #1), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
| 51.59 ms | 0.10 s | 1628 | `let v = \|r\| struct { low: le(0, r), high: le(r, 255) }; let v' = Subset(Int, v); let v'' = len(v', #0); let v''' = (n: Int) -> (0 _: le(0, n)) -> (0 _': le(n, 255)) -> struct {} -> Int; @as(v''', \|...` |
| 0.11 s | 0.10 s | 108 | `let v = sub(sub(sub(#1, #2), mul(value(Int, \|r\| struct { floor: le(mul(r, 18446744073709551616), sub(#1, #2)), ceil: lt(sub(#1, #2), add(mul(r, 18446744073709551616), 18446744073709551616)) }, floo...` |
