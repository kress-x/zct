# Proposal

## Why

About half of zct's own functions fail, mostly because nobody wrote down what they need. zct says what it could not prove, but leaves the rule to the reader. Two ideas from Victor Taelin's work help here: a tool that proposes the missing piece and lets the checker confirm it, and Kind's holes, which show what is known at a place. Chris asked for both on 2026-12-23.

## What Changes

- New command `zct suggest <paths...>`: for each unproven claim, zct tries preconditions and prints the first that makes the claim hold, once it has checked the function again with it. It changes no file.
- New ghost code `//@ @compileLog(i, xs.len);`: zct prints what it knows about those values at that place. It is Zig's own builtin for printing during compilation, and as in Zig, leaving one in is an error.
- `zct check` prints the same as before.

## Capabilities

### New Capabilities

- `rule-suggestions`: which rules zct suggests, and what it checks before it does.

### Modified Capabilities

- `annotations`: `@compileLog` in ghost code.
- `cli`: the command `zct suggest`.

`annotations` and `cli` come from `add-zct-v1`, which is built but not archived, so this change is archived after it.

## Impact

- `src/cli.zig`, `src/translate.zig`, `src/explain.zig`, and a new file for the suggestions; README sections for both.
- Expect a suggestion for about one error in eight: 62 of 528 sampled errors on zct's own source, with the simplest guesses.
- The names Claude picked are provisional; the design lists them under Provisional names.
