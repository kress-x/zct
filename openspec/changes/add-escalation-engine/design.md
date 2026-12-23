# Design

## Context

See proposal.md for why. What shapes the approach, all measured on 2026-12-23 on klap1-mac (M4 Pro, 8 fast and 4 slow cores) unless said otherwise:

- zct's own source with `//@ check` on every file has 1,041 functions and took 3.97 s on one core, with a peak of 6.6 GB. With timing on it took 4.48 s: translation 1.15 s, arithmetic 0.99 s, normalization 0.78 s, type checking 0.60 s, ownership 0.53 s, the rest 0.43 s.
- One function, `loop` in `src/translate.zig`, takes 1.18 s, a third of all function time. The next takes 0.27 s.
- With whole functions as the unit, about 0.91 s stays serial and no run can be shorter than `loop`, so the best possible gain is about 2.2x. Four cores reach it.
- Each function already has its own arena and its own `Core` (`File.translate`). The state that functions share is in `Units` (library files, flows), the file's messages, summary and queue of generic instances, and the counters of `src/timing.zig`.
- `ownership.solve` runs once over all functions, callees first, until nothing changes.

Measured again after `reuse-checker-memory` (`34595f5`): 55.8 G instructions instead of 68.0 G, a peak of 1.05 GB, and about 3.3 s on one core of a quiet machine.

### What the other levels would give

| Tried | Result |
|---|---|
| Normalizer calls sent to a GPU | A batch must hold 10,000 to 15,000 small terms on the Mac's GPU, or about 5,000 on an RTX 4070 SUPER, to beat one core. zct asks for one small answer at a time |
| Starting a GPU | About 35 ms with Metal, 75 ms with CUDA. zct's benchmark takes 54 ms in all |
| A small dependent checker on HVM2 | Right verdicts. For 100,000 definitions: 49 ms in C on one core, 702 ms with HVM2 on 8 cores, 4,615 ms with HVM2 on the RTX 4070 SUPER |
| The same checker written for CUDA directly | 100,000 equal definitions: 26 ms on one Mac core, 3.0 ms on 12, 4.9 ms on the GPU with copies. With 1 in 1,000 definitions 735 times as heavy: 73 ms, 9.7 ms and 118 ms |
| Kind2's checker of March 2024, one proof | 22 ms compiled by GHC, 49 ms on HVM1, 109 ms on HVM2. More threads did not help HVM1 |
| zct's recorded terms on HVM1 | 4.3 times as slow for a normal form, about even for the head, no wrong result. It does not finish on terms that copy a copy of themselves |
| HVM1 on repeated work inside functions | Church `not` about a million times: 244 rewrites, 0.002 ms, against 84 ms for the normalizer |

All of these ran while other programs used the machines.

## Goals / Non-Goals

**Goals:**

- Two levels, one core and all cores, with one way for work to move up.
- A structure that a third level could join, without code for it now.

**Non-Goals:**

- A GPU level, an HVM level, or an interface for them.
- A faster normalizer. Comparing calls before unfolding them, and evaluating arguments only when needed, as Bend 2's checker does, is worth a change of its own.
- Running `ownership.solve` or parsing on several cores.

## Decisions

### D1. Time, not size, triggers escalation

The first thread checks functions in order and reads the clock between them. Once the escalation time has passed and two or more functions wait, it starts the other threads, and all of them take functions from one shared counter.

The size of a function says little about its cost: `loop` takes over four times as long as the next. A run that ends early never pays for a thread. Claude's call: 10 ms to begin with ⚠️, set in task 2.3 from the measured cost of starting threads.

Alternative: estimate the work from the number of tokens. Rejected, since it needs a model of the cost that would have to be kept right.

### D2. Workers write to buffers, one thread merges

A worker checks one function into its own messages, summary, flows and requests for generic instances. After all functions of a round are done, the first thread merges the buffers in the order of files and functions. The result is then the order that one core gives.

`--jobs 1` runs the same code with the same buffers, so there are not two paths to keep equal.

### D3. Generic instances go in rounds

Checking a function may ask for instances of a generic one, and there is a limit per function, so who asks first matters. Workers only record what they ask for. The merge queues the requests in source order and applies the limit, and the queued instances are the next round.

### D4. Library files are loaded under a lock

`Units.open` reads a file of the standard library when code first names it. It takes a lock, and `Units.list` moves to storage whose elements stay in place as it grows. The number a library file gets then depends on timing, so no output may be ordered by it. `Units.classify` runs before any worker starts.

### D5. Proof goals of one function: measured first, then decided

Whole functions leave `loop` as the floor. Its proof goals take 0.70 s of its 1.18 s, and a verdict only feeds the error report, so goals could be solved after the function is type checked, on several cores. The obstacle is that `arith.prove` writes to tables of `Core` (`numbered`, `like`, `shapes`, `linear`, `facts`) and may create terms and values, so each thread would need its own.

First comes a look at why `loop` is slow, since a fix there helps every level. Then a prototype. It stays only if it takes at least another 20% off the large run (Claude's call); otherwise it is removed, and this section says so.

### D6. Threads come from `std.Io`

`Io.Group` from the `io` that `cli.run` already gets, with `Io.Group.concurrent`, which reports when no thread can be started. zct then goes on with the threads it has. Its default limit in Zig 0.17.1 is none (`concurrent_limit` in `std/Io/Threaded.zig`), so zct counts its own threads against `--jobs`. ⚠️ What a thread costs is not measured yet; task 2.1 does.

### D7. No GPU and no HVM level, and what would change that

Claude's call, from the table above:

- **GPU**: worth a level when a real batch from zct, with copies and with what the GPU gives up on finished on the CPU, takes at most half the time of all cores on the same machine. What stands against it today: each run would pay the start, a heavy definition took about 85 ms on the GPU against 0.47 ms on a core, and arithmetic needs integers of any size. An editor server that stays running, or a proof search that tries thousands of candidates, would be reasons to measure again.
- **HVM1**: worth a path for single terms when a term from real code takes the normalizer over 100 ms and HVM1 under a tenth of that. zct unfolds recursive definitions one level at a time, so no recorded term is of that kind. It would need a limit on its steps, one thread, since runs with more hung, and a check of its answer by zct's own checker.
- **HVM2, HVM4**: no. Lambdas that copy a copy of themselves are unsound in both: HVM4 returned a wrong term without an error in a test, and HVM2's paper describes the same limit. HVM2 also has numbers of 24 bits only.

The GPU program and its results go to `experiments/gpu/`, so that the first condition can be tested again.

### D8. Goals share an index of their facts

`arith.prove` took 0.39 s of the 0.78 s of `loop`. Counting there showed two things that depend on the length of a function, and are zct's fault:

- Each of its 4,083 goals read all its facts again, about 1,380 of them, though the next goal has nearly the same ones. `Core.fact_index` now keeps them, by the atoms they mention, and a goal changes only what differs from the last one.
- To find reads and calls that may be equal, each goal walked every value of the same outline that the function ever had: 174 million pairs, of which 329,000 were worth a look. The index now lists only the values that the current facts mention.

The first was the guess before measuring, and gave 2% of the instructions of the large run. The second gave 5%. Together 55.9 G became 52.2 G, with the same output, and the arithmetic of `loop` went from 0.39 s to 0.28 s.

The rest of `loop` is its size: 1.27 million terms and 4,083 goals. It stays the longest function, at about 0.7 s of 2.8 s.

Left out: goals about nothing but an impossible path try each group of facts again, which is 17,900 of the 23,100 decisions in `loop`. Keeping those verdicts would save about 3% of a run, but a new fact can change the verdict of an old group through equal arguments, so it would need care for little gain.

## Risks / Trade-offs

- [A race that shows only sometimes] → A test checks every case file with 1, 2 and 8 threads and compares the bytes. A stress run repeats the large check 50 times.
- [Memory grows with the number of functions checked at once] → `reuse-checker-memory` goes first; its prototype needs 1.0 GB instead of 6.6. The spec limits the growth to 1.5 times.
- [Slow cores take a long function and hold up the end] → Accepted. The order of functions could change later without a change in output.
- [The phase times of `zig build bench` add up to more than the time that passed] → The bench prints the times of all threads together, says so, and gives the total from the clock.
- [The 60% target rests on a calculated limit of 45%] ⚠️ → If a run of the finished code misses it, that is reported to Chris with the numbers, not silently relaxed.

## Migration Plan

None. A run without `--jobs` prints what it printed before.

## Provisional names

Claude picked these, and none is settled until Chris chooses it. "Escalation engine" is Chris's word.

- The change `add-escalation-engine` and the capability `escalation`, both after Chris's word.
- The option `--jobs`, the terms "escalation time", "level" and "round".
- The folder `experiments/gpu/`.
