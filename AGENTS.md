# AGENTS.md — genctl: the agent working contract

Read before any work in the repo. Language of replies to the user: Russian.

## What the project is

**genctl** — a remote control for the image-generation engine
[TheNoise](https://github.com/lemonade-sdk/thenoise) (a container on a ROCm
machine; the target is AMD Strix Halo: gfx1151, 64 GiB unified memory,
rootless podman).

Architecture and boundaries — the **graph spec**: [SPEC.md](SPEC.md). Machine
exclusivity (RAM) is the user's call: genctl never stops or touches other
services.

## Invariants (SPEC §2, short)

- **I1** bare Ubuntu in one command (`./genctl start <profile>`), targeted sudo.
- **I2** scenario acceptance without manual fixes.
- **I3** deploys/runs on the machine come from GitHub only (clone → pull).
- **I4** the thenoise image is pinned to an exact tag; an upgrade = an explicit bump.

## Development

- Bash core (`core/`, POSIX style, `set -euo pipefail`) + python3-stdlib
  (`core/tpl/python/watch.py`); profiles — `profiles/<id>.sh` with `GENCTL_*`
  variables.
- Full gate: `tests/run_checks.sh` = shfmt -i 2 + shellcheck + bats.
  bats facts: `run` is a subshell (check globals by calling functions
  directly), die writes to stderr (bats puts it into `$output`), load
  helpers with `load 'helpers'` AFTER the header comment.
- Tests isolate the machine: faux `GENCTL_KFD_GID`, `GENCTL_MEMINFO`,
  `GENCTL_DATA_DIR`, `GENCTL_CANON`, `GENCTL_UNIT_DIR`, `GENCTL_IMAGE`;
  real podman from PATH is never called in tests (faux scripts in tests 05).
- Dynamic scoping: module globals (no `__` prefixes — all core globals are
  UPPER_SNAKE, profiles use `GENCTL_*`); when adding a library function,
  grep its assignments.
- Errors: `die` rc 1 (user-facing, always with a recipe), `die2` rc 2
  (internal).
- Live EXPs on the target machine — only on the user's GO; results are
  committed under `exp/` (`EXP-00N-*.md` reports, `EXP00N-*.txt` raw
  captures).
