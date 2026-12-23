# Check Memory

## Purpose

Keeps the memory and the processor work of a large run small enough that zct can check a whole project, on one core or on several, on an ordinary machine.

## ADDED Requirements

### Requirement: Peak memory of a large run
On klap1-mac, checking the source of zct as of commit `7ef2fdc`, with every function checked, SHALL need at most 1.5 GB of memory at its peak.

#### Scenario: zct checks its own source
- **WHEN** the run is measured with `/usr/bin/time -l`
- **THEN** its peak memory footprint is at most 1.5 GB

### Requirement: Processor work of a large run
On klap1-mac, the same run SHALL take at most 85% of the instructions that zct took for it at commit `7ef2fdc`.

#### Scenario: Before and after
- **WHEN** both versions check the same source five times each, in turn
- **THEN** the median number of instructions of the new one is at most 85% of that of the old one

### Requirement: Saving work changes no output
The messages, their order, the summary line, the laws digest and the exit status of a run SHALL NOT depend on which results zct kept from earlier work in the same run.

#### Scenario: Same files before and after
- **WHEN** zct at commit `84b9a84`, the last one before this change, and zct after it check the same files
- **THEN** both print the same bytes and exit with the same status

#### Scenario: One file alone and among others
- **WHEN** a file that imports nothing is checked alone, and then after a much larger file
- **THEN** its messages are the same in both runs
