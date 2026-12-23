# A type checker on the GPU

A small dependent type checker that runs on one core, on all cores and on an Nvidia GPU, to find out whether zct should use a GPU. It should not for now. Nothing here is part of zct.

- `checker.c`: the checker in plain C, with its own test definitions.
- `core.h`: the same checker for the CPU and for CUDA. It works on flat arrays.
- `bench.cu`: checks N definitions with each, and compares every verdict with those of `checker.c`.
- `orig.c`: `checker.c` as a library, with two kinds of heavy definitions.
- `calib.c`: what a heavy definition costs next to a plain one.
- `results/`: the runs of 2026-12-23, on an M4 Pro (`mac.txt`) and on a Windows PC with an RTX 4070 SUPER (`pc.txt`, and `pc-sorted.txt` with definitions grouped by size).

## Run it

On a Mac, without a GPU:

```sh
./build-mac.sh
./bench-mac nmin=100000 nmax=100000
```

Each line must say `pass 58333` and `wrong 0`.

With `load=1` or `load=2`, one definition in 1,000 is heavy.

On Windows with CUDA 13.1 and the Visual Studio 2022 build tools, `build.bat` makes `bench.exe`, which takes the same options. `push.sh` copies the files from the Mac to the PC `kdsk0-win11` and builds them there.

## When to try again

When a real batch from zct takes at most half the time of all cores on the same machine, with copies, and with what the GPU gives up on finished on the CPU. The reasons are in design D7 of the change `add-escalation-engine`, under `openspec/changes/`.
