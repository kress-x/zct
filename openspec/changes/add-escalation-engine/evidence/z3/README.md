# zct's solver against Z3, 2026-12-23

Every goal that zct asks its own solver, given to Z3 5.5.0 in the same form. On klap1-mac, one core, at a load of about 13, five runs each, alternating, median and range.

| Goals from | Goals | zct | Z3, given only the related facts | Z3, given all facts |
|---|---|---|---|---|
| zct's own source, `27ef589`, all checked | 50,537 | 550 ms (528 to 605) | 1,428 ms (1,300 to 1,611) | 1,880 ms (1,806 to 2,074) |
| `tests/cases`, `examples`, `bench` | 14,333 | 38 ms (37 to 43) | 578 ms (571 to 591) | 543 ms (527 to 593) |

- zct's time covers all of `arith.prove`, reading the facts included. Z3's covers only asserting and checking: building its terms (about 0.3 to 0.5 s on zct's source) and making a context for each function (about 0.5 s) come on top.
- Z3 ran as a library, with the logic `QF_UFLIA`, the fastest of three setups tried. With its older arithmetic engine (`smt.arith.solver=2`) one goal took 195 s.
- Z3 proves each of the 27,792 and 12,619 goals that zct proves.
- Of the 22,745 goals on zct's source that zct leaves unproven, Z3 proves 375 when it gets all facts, since those contradict each other, and 13 more when it may multiply. The rest does not follow from the facts. Bit operations stayed unknown functions for Z3 here.
- Probes: 11 true claims and 11 false ones. zct proves 7 and rejects 11. It misses `x ^ x == 0`, `x | z <= 15`, and products of two bounded variables. Z3 decides the 10 written for it as they are.

`record-goals.patch` adds the recorder to zct (`ZCT_MODE=1` for times, `2` for goals, `ZCT_OUT=<file>`, with `--jobs 1`). `h.c` runs a goals file: `h <goals> r|i QF_UFLIA 0 3000000 <out>`.
