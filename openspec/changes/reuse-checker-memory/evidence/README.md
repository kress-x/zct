# Evidence of 2026-12-23

- `no-gain-p12.patch`: lazy arguments, on top of steps D1 to D6. 59.6 G instructions against 59.7 G.
- `no-gain-p15.patch`: union-find over equal values, on top of the same steps. 59.9 G against 59.4 G for the step before it.
- `ab.py` and `ins.py`: the scripts that ran two builds in turn and compared time, instructions, peak memory and output.

The steps that helped are in `prototype.patch`, against `7ef2fdc`, and ../design.md has the table. The finished code differs: see D7 there.

## The finished code

`mutants.txt` lists the places that were broken on purpose, one at a time, and the test that noticed. Leaving the terms of the last function in place is the only one that no test notices: it takes more memory and changes no output.
