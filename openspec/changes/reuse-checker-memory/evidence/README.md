# Evidence of 2026-12-23

- `no-gain-p12.patch`: lazy arguments, on top of steps D1 to D6. 59.6 G instructions against 59.7 G.
- `no-gain-p15.patch`: union-find over equal values, on top of the same steps. 59.9 G against 59.4 G for the step before it.
- `ab.py` and `ins.py`: the scripts that ran two builds in turn and compared time, instructions, peak memory and output.

The steps that helped are in `../prototype.patch`, and ../design.md has the table.
