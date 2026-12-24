# Design

## Context

See proposal.md for the reason and `evidence/README.md` for how real Zig shares memory. The ownership passes already know, for each function, which memory it changes, keeps and returns, as paths from its parameters, and they repeat until no summary changes. Loans already say how long a borrow lasts.

## Goals / Non-Goals

**Goals:**
- zct reports each bug in `evidence/threads.zig.txt`, and nothing in `Locked.good`.
- At most 10 false alarms in 30 random errors on the five projects that start threads.

**Non-Goals:**
- Deadlocks between two locks, and the order of atomic operations. Rust checks neither.
- Threads that C code or a library outside of the checked files starts, except through `//@ shared`.
- Proving that a value sent through a queue is no longer used by its sender. The queue's `push` keeps it, which the ownership rules cover in part.

## Decisions

### D1: A start is a call that lasts (Claude's call)

It borrows its arguments as a call does, but the loan ends at the `join`, not at the statement. The first two requirements then need little beyond the loans and resources of today.

### D2: Accesses with the locks held, in each summary (Claude's call)

A summary gets a list: this path of this parameter is read or written, with these locks held, given as paths too. At a call, the caller's names go in and its own locks are added. At a start, the lists of the thread and of the code that may run beside it are compared. This is close to how Facebook's RacerD finds races in Java (⚠️ from memory, not checked).

- Over an annotation for each guarded field, as Clang's `guarded_by`: the code already shows which lock it takes, and Chris wants few annotations.
- Over Rust's way, a type that holds its data: Zig's `Mutex` stands beside the data, so that would mean another program.

### D3: Without two threads, no race (Claude's call)

A struct with a lock is not shared by that alone: `//@ shared` or a start that zct sees makes it so. Otherwise each `init` would get errors.

- ⚠️ A library whose users start the threads gets no race errors without the comment. Its locks are still checked for release. zct prints a note at a type with a lock that nothing shares.

### D4: A prototype first (Claude's call)

It lists the pairs of accesses without locks on the five projects. Paths that name memory loosely, such as anything behind an item of a list, may drown the result.

## Risks / Trade-offs

- [Two paths that zct cannot tell apart are different memory, as `workers[i]` for each thread] → An index that is the loop's own variable counts as different in each iteration.
- [A flag or another order of events keeps two accesses apart, not a lock] → A false alarm. Rust refuses such code as well. `//@ trusted` covers it.
- [Many false alarms] → Task 1.2 stops the work if over half of 30 are false.
- [The summaries grow] → At most 1.5 times the instructions and memory before this change on each project.

## Provisional names

- The change `check-threads`, the capability `threads`, `//@ shared` and `src/threads.zig`.
