# Spec Delta

## ADDED Requirements

### Requirement: Threads are resources
What `std.Thread.spawn`, and `async` and `concurrent` of an `Io` return, and a group that something was started in, SHALL be used up exactly once on every path: joined, detached, awaited or cancelled, or handed over as other resources are.

#### Scenario: Thread that nobody joins
- **WHEN** a checked function starts a thread and drops its handle
- **THEN** zct reports that the thread is never joined or detached

#### Scenario: Handle kept in a field
- **WHEN** a method stores the handle in `self.thread`, and `deinit` joins it
- **THEN** zct reports nothing

#### Scenario: Awaited group
- **WHEN** a checked function starts work in a group and returns early through a `try` before `group.await`
- **THEN** zct reports at the `try` that the group is not awaited or cancelled

### Requirement: Threads borrow what they get
From its start until it is joined, awaited or cancelled, a thread SHALL borrow everything its arguments point at. A detached thread SHALL borrow it for good.

#### Scenario: Local that ends first
- **WHEN** a checked function passes `&c`, a local, to a thread and detaches it
- **THEN** zct reports that the thread may still use `c` when it ends

#### Scenario: Freed while the thread runs
- **WHEN** a checked function frees `buf` between the start of a thread that got `buf` and its `join`
- **THEN** zct reports an error at the free

### Requirement: Shared memory
Memory SHALL count as shared from the start of a thread that can reach it to the thread's end, if code outside of the thread, or another thread, can reach it too. An access to shared memory SHALL be an error if another thread may access the same memory at the same time, one of the two writes, and they are neither both atomic nor both under one lock. The error SHALL name both accesses.

#### Scenario: Two threads add to a counter
- **WHEN** a checked function starts a thread that writes `c.n` without a lock, and writes `c.n` itself before the `join`
- **THEN** zct reports a data race at one write, with a note at the other

#### Scenario: Use after the join
- **WHEN** the function writes `c.n` only after `thread.join()`
- **THEN** zct reports nothing

#### Scenario: Only reads
- **WHEN** both threads only read `c.n`
- **THEN** zct reports nothing

#### Scenario: Atomic flag
- **WHEN** the threads share a `*std.atomic.Value(bool)` and use its methods
- **THEN** zct reports nothing

#### Scenario: Same thread function twice
- **WHEN** a loop starts several threads with the same pointer to a pool, whose function changes the pool without a lock
- **THEN** zct reports a data race of the function with itself

### Requirement: Locks guard fields
A lock SHALL be held from a successful `lock`, `lockUncancelable` or `tryLock` to its `unlock`, and a shared lock of an `RwLock` SHALL allow only reads. A function that uses shared memory without taking the lock SHALL be right if each call that zct sees holds it. A wait on a condition SHALL release the lock and take it again.

#### Scenario: One method forgets the lock
- **WHEN** a shared struct has `mutex` and `n`, one method writes `n` with the lock held, and another writes it without
- **THEN** zct reports the second write, and names the lock that the first one holds

#### Scenario: Helper called under the lock
- **WHEN** `pushLocked` changes the queue without a lock, and each caller holds it
- **THEN** zct reports nothing

#### Scenario: Write under a shared lock
- **WHEN** a method writes a field while it holds only `lockShared`
- **THEN** zct reports the write

### Requirement: Locks are released
A lock that a function takes SHALL be released once on every path, unless each caller that zct sees releases it. Taking a lock that is held, and releasing one that is not, SHALL be errors.

#### Scenario: Return with the lock held
- **WHEN** a checked function takes `self.mutex` and returns through a `try` without an `unlock`
- **THEN** zct reports that `self.mutex` is still held at the `try`

#### Scenario: Taken twice
- **WHEN** a method that holds `self.mutex` calls another method that takes it
- **THEN** zct reports the call, since it would wait forever

### Requirement: Facts about shared memory
zct SHALL know nothing of the contents of shared memory after it takes the lock that guards it, after a wait, and after any access without a lock. What it learns under a lock SHALL hold until the lock is released.

#### Scenario: Length read before the lock
- **WHEN** a checked method tests `self.len > 0`, takes the lock, and reads `self.buf[self.len - 1]`
- **THEN** zct reports that it cannot prove `self.len - 1 >= 0`

#### Scenario: Length read under the lock
- **WHEN** the test comes after the lock is taken
- **THEN** zct proves the claim

### Requirement: Types shared elsewhere
The methods of a type after `//@ shared` SHALL be checked as if several threads called them at once on the same value, except for `init` and `deinit`.

#### Scenario: Queue of a library
- **WHEN** `//@ shared` comes before `const Queue = struct {`, and `push` changes `len` without a lock
- **THEN** zct reports a data race of `push` with itself
