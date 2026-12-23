# zig-comment-types

zct checks Zig code against rules written in Zig itself: the `assert` calls the code already has, and `//@` comments. It reads them as dependent types and proves the code obeys them, or fails with a Zig-style `file:line:col` error. `zig-comment-types` and `zct` are provisional names.

This is a private project of kxress. Keep the repository private. Commits use the kxress identity.

## Plan every change with OpenSpec

Every change to this repository starts as an OpenSpec change in `openspec/changes/`. This covers code, tests, CI, and tooling. The specs of current behavior are in `openspec/specs/`.

- Plan the change with the `openspec-propose` skill: a proposal, spec deltas, a design when needed, and tasks. A change that alters no behavior sets `skip_specs: true` in its `.openspec.yaml` and still has a proposal and tasks.
- Show the artifacts to the user, and stop. Do not edit any file outside `openspec/changes/<name>/` before the user approves the change.
- After the approval, implement the tasks with `openspec-apply-change`. Archive the change with `openspec-archive-change` only after every task is done.
- Write behavior in specs only.
- OpenSpec artifacts take precedence over the plan and spec files of other skills, such as Superpowers' `docs/superpowers/`. Do not write those files here.

`mise.toml` pins Zig and the `openspec` CLI that the skills run. Run `mise install` to install them, and `mise run ci` to run the checks.

## Ported code

Code ported from Victor Taelin's projects keeps a comment naming its source repository. abstract-algorithm's `package.json` says MIT, without a license text. optlam, HVM4 and the Interaction Calculus list no license. Such code stays in this private repository.
