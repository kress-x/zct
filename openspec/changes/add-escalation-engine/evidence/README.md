# Evidence of 2026-12-23

The programs and raw results behind the table in ../design.md. Compiled files are left out.

- `metal/`: batches of small terms on the Mac's GPU against one core.
- `cuda/`: the same on an RTX 4070 SUPER.
- `hvm1-terms/`: zct's recorded terms on HVM1.
- `hvm2-cuda/`: the port of HVM2's CUDA runtime to Windows, and its results.
- `hvm2-checker/`: a small dependent checker in Bend 1 for HVM2, and its C twin.
- The same checker written for CUDA directly is in `experiments/gpu/`, with its results.
- `z3/`: every goal of zct given to Z3, with times and verdicts.
- `mutants.txt`: faults put into the finished code on purpose, and which test found each.
