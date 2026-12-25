# Projects that zct had never seen, 2026-12-25

Every number about the six projects is from code that I read while I fixed zct. So I ran zct on 20 other projects, read each ownership error, and only then fixed what I found. "First sight" is the honest number for a project that nobody tuned zct on. Judged by one reader, Claude, by reading.

| | First set, first sight | Second set, first sight | First set, final | Second set, final |
|---|---|---|---|---|
| Functions | 3,870 | 2,411 | 3,867 | 2,411 |
| Errors that claim a bug | 90 | 77 | 29 | 60 |
| of them real | 29 | 43 | 27 | 42 |
| of them false | 61, 68% | 34, 44% | 2, 7% | 18, 30% |
| Parent pointers and cycles, refused by design | not counted, libxev crashed | 2 | 19 | 2 |
| Doubts for each 100 functions | not kept | 2.3 | 3.7 | 2.5 |

⚠️ The final numbers are after tuning on these very projects. Expect about 4 false errors in 10 on a new project, and maybe fewer, since the two most common causes of the second set are gone.

⚠️ The goal of 2 doubts for each 100 functions holds on the six projects (1.7) and not on these. ziglint alone has 80 in 480: zct cannot tell whether `self` changes while code holds a slice of its syntax tree.

## First set

Three cloned projects, zf `e00f9e9`, libxev `451a2bc` and z2d `19840e5`, and seven from Zig's package cache: ziglint 0.13.0, lsp_kit, metrics, testingx, cli, stdx and uucode.

- Real: testingx `bench.zig` (one double free named three times, and 11 leaks); ziglint `Linter.zig:496`, `ModuleGraph.zig:175` and `:314`, `TypeResolver.zig:1596`, `:1646`, `:1648`, `:2162`, `:2188`, `:2306`, `:2338` and `:2340`, `doc_comments.zig:46` and `:57`. In the final build `lsp.zig:816` is one more, and `ModuleGraph.zig:175` and both of `doc_comments.zig` are doubts.
- False at first sight: 39 in ziglint, 15 in zf (one cause: an allocator field that is always an arena's), 4 in z2d, and one each in lsp_kit, metrics and testingx.
- False still: metrics `metric.zig:263`, z2d `Path.zig:719`.
- zct crashed on libxev: it read the type of a result before it was set. Fixed, with a case in `read_values.zig`.

## Second set

Cloned: pg.zig `59e71ce`, zul `23f1ecb`, log.zig `95f9c07`, zig-clap `dd42665`, superhtml `b00f3d2`, ziggy `7fc62a5`, known-folders `c7a8a19`, zig-graph `5662c0a`, zig-toml `9a793c8`, zld `8f241c9`.

- Real: known-folders `:441`; pg.zig `pool.zig:251`, `result.zig:821`; superhtml `Ast.zig:400`, `cli/check.zig:17`, `:20`, `:25`, `:28`, `:67`, `cli/fmt.zig:27`, `:30`, `:34`, `:74`, `css/Ast.zig:385` to `:389`, `fuzz/afl.zig:336` twice and `:338`; ziggy `Ast.zig:806`, `convert.zig:171`, `fmt.zig:30`, `:40`, `:44`, `:54`, `:58`, `:68`, `lsp.zig:200` and `:210`, `lsp/logic.zig:374`, `fuzz/afl.zig:93`, `:231`, `:268`, `:296`, `:299`, `:307`, `schema/Ast.zig:1168`; zld `Dylib.zig:314` and `:481`; zul `arc.zig:190` (a doubt in the final build), `string_builder.zig:1137`.
- Many of these are leaks in a command that is about to exit, so they do no harm. ziggy `lsp.zig:200` and `:210` do: an `errdefer` guards paths that leave with a plain `return`.
- False, and fixed: 9 in zig-toml and 3 in pg.zig (an allocator field that is always an arena's), 4 in log.zig (`_ = l.level(x)`, where the method returns its receiver).
- False still: zul `fs.zig:20`, `:25` twice, `:104`, `http.zig:274`, `:277` twice (a value rebuilt from the parts of another); zig-clap `streaming.zig:239` to `:245` (a dangling pointer left in the caller's value, which nothing reads); zig-toml `table.zig:53` and `:56`; known-folders `:270` (a flag cleared right before the `return`); superhtml `lsp.zig:189` (a callee read in part keeps the text); ziggy `convert.zig:184` (the list is empty there); pg.zig `auth.zig:106`.

## Zig's own `lib/compiler`

2,550 functions. An early build gave 126 errors here and the final one 13 that claim a bug: 10 real, in `Maker/Fuzz.zig`, aro's `GCCDetector.zig` (6 about one iterator), resinator's `ani.zig` and `main.zig:80`, and `translate-c/PatternList.zig`; 3 false, aro `Value.zig:796` and resinator `main.zig:386` and `:420`. 20 more are cycles in aro's `Parser.zig`. 42 doubts, 1.6 for each 100.

None of the real ones is reported to its project, and none was tried in a running program.
