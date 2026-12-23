# Escalation

## Purpose

Lets zct use as much of the machine as the work repays: one core for a small run, all cores for a long one, with the same output in both cases.

## ADDED Requirements

### Requirement: Every run starts on one core
`zct check` SHALL start each run on one core, and SHALL start no other thread for a run whose checking ends within the escalation time, which is a constant of zct.

#### Scenario: Small run
- **WHEN** `zct check` runs on a file with ten small functions
- **THEN** zct starts no thread besides its first one

### Requirement: Long runs use all cores
When a run is still checking after the escalation time, and at least two functions wait to be checked, zct SHALL check the waiting functions on as many threads as `--jobs` allows.

#### Scenario: Large project
- **WHEN** `zct check` runs with the default `--jobs` on zct's own source with every function checked, on a machine with several cores
- **THEN** functions are checked on more than one thread

#### Scenario: One long function
- **WHEN** a run reaches the escalation time in its only function
- **THEN** zct starts no thread to check functions

### Requirement: Same output on one core and on many
The messages, their order, the summary line, the laws digest and the exit status of a run SHALL be the same, byte for byte, for every value of `--jobs` and on every repetition.

#### Scenario: Errors in several files
- **WHEN** the same files, with errors in several functions of several files, are checked with `--jobs 1` and with `--jobs 8`
- **THEN** both runs print the same bytes and exit with the same status

#### Scenario: Generic function near its limit
- **WHEN** calls in several functions need more instances of one generic function than zct allows
- **THEN** every run reports the limit at the same call, whatever the number of threads

### Requirement: Time decides no verdict
zct SHALL use elapsed time only to choose where work runs. Whether a claim is proven, not proven or given up on SHALL depend only on the code checked.

#### Scenario: Slow machine
- **WHEN** the same code is checked on a machine that takes ten times as long
- **THEN** zct gives the same verdict for every claim

### Requirement: Limiting the cores
`zct check --jobs <n>` SHALL use at most `n` threads, and without the option at most one per core of the machine. A value that is not a whole number of at least 1 SHALL be a bad argument.

#### Scenario: One job
- **WHEN** `zct check --jobs 1 src` runs on a large project
- **THEN** zct uses one thread from start to end

#### Scenario: Bad value
- **WHEN** a user runs `zct check --jobs 0 src`
- **THEN** zct prints an error that names `--jobs` and exits with status 2

### Requirement: No thread at hand
When the system refuses to start a thread, zct SHALL finish the run with the threads it has, and give the same output.

#### Scenario: Thread limit reached
- **WHEN** no thread can be started
- **THEN** zct checks every function on its first thread and reports no error about it

### Requirement: Speed on a large run
On klap1-mac, checking zct's own source with every function checked SHALL take at most 60% of the time with the default `--jobs` that it takes with `--jobs 1`, and `--jobs 1` SHALL take at most 5% longer than zct did before this change.

#### Scenario: All cores against one
- **WHEN** both are timed five times on klap1-mac on the same source
- **THEN** the median with all cores is at most 60% of the median with `--jobs 1`

### Requirement: Memory on a large run
On klap1-mac, checking zct's own source with every function checked SHALL need at most 1.5 times the peak memory with the default `--jobs` that it needs with `--jobs 1`.

#### Scenario: Peak memory
- **WHEN** both runs are measured with `/usr/bin/time -l`
- **THEN** the maximum resident set size with all cores is at most 1.5 times that with `--jobs 1`
