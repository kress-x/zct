# Two new samples and every error that is left, 2026-12-25

Judged by one reader, Claude, from the code around each error. An error is real if the memory can be lost, freed twice or used too late on some path, also if the program is about to exit.

## First new sample (task 4.3)

30 drawn (seed 20261225) from the errors of an early build. 6 were real and 24 false, so the goal of at most 10 false was missed by far.

- Real: ghostty `crash_report.zig:94`, three about `arena` in `list_themes.zig`, libvaxis `vxfw.zig:274`, zls `main.zig:338`.
- What made the others false led to design D7 and D9 and most of the requirements that this change adds beyond its plan.

## Second new sample

30 drawn (seed 20261227) from the 41 errors that were left then. 22 were real and 8 false, which meets the goal. ⚠️ This is no blind test: I had read the same six projects to find what to fix.

- False: zls `folding_range.zig:164`; ghostty `InstallDirs.zig:197`, `abi/check.zig:771` and `:782`, `graphics_storage.zig:454`, `sliding_window.zig:647`; websocket.zig `server.zig:2230` and `:2231`.
- Real: ghostty `list_themes.zig:131`, `:184` and `:202`, `Atlas.zig:423`, `coretext.zig:2792`, `boo.zig:239`, `SharedGridSet.zig:131`, `color.zig:299`, `ScreenClone.zig:571`, `inspector/widgets/surface.zig:37`, `crash_report.zig:67` and `:78`, `sfnt.zig:255`, `android-ndk/build.zig:172`; zls `bsp.zig:179`; zigimg `pam.zig:94`, `jpeg/Frame.zig:57`, `Image.zig:238`, `Image/Managed.zig:77`; websocket.zig `client.zig:357`; libvaxis `vxfw.zig:274` and `:292`.

## All that is left

The final build reports 53 ownership errors on the six projects, where `7168f5f` reported 803.

| | Errors |
|---|---|
| Real | 29 |
| False | 8 |
| Parent pointers and cycles, refused by design outside of `//@ trusted` | 16 |

So 8 of the 37 that claim a bug are false, 22%.

- False: ghostty `InstallDirs.zig:197`, `:198` and `:199` (the allocator of a build), `graphics_storage.zig:454`, `sliding_window.zig:647`; websocket.zig `server.zig:2230` and `:2231`; zls `analysis.zig:6156`.
- Real, beyond the samples: ghostty `tmux/viewer.zig:804`, `list_themes.zig:177`, `crash_report.zig:94`, `ScreenClone.zig:575`, `validate_config.zig:71`; zls `config_gen.zig:819`; libvaxis `vxfw.zig:290` and `:295`; zigimg `Image.zig:213`.
- Real ones that are only doubts: zls `bsp.zig:179` and `main.zig:338`, zigimg `jpeg/Frame.zig:57`, http.zig `t.zig:213`, websocket.zig `buffer.zig:226` (one of the trial's four leaks). Each is a leak that is none if the allocator is an arena's, and zct cannot tell that.
- Not one of these was tried in a running program, and none is reported to its project.
