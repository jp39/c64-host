# Project development guidelines

## Architecture

- The host owns VICE, SDL, input timing, disks, and owned video frames.
- All core calls stay on the emulation thread.
- Workers may write owned image copies but must never call the core.
- The Python reference at ../c64-llm-harness is separate; do not modify it
  as part of work in this repository.
- Runtime assets, vendor sources, tools, and captures remain untracked.

## Readability

- Keep code and comments within 80 display columns. Count tabs at their
  expanded width; prefer spaces.
- Explain workflow stages, rules, assumptions, and exceptions in comments.
  Brief explanations of simple steps are useful when they clarify intent.
  Avoid mechanically narrating every assignment.
- Separate setup, execution, assertions, and cleanup with blank lines,
  including in tests.
- Split dense conditions and nested logic into named steps or small helpers
  where useful. Preserve behavior, evaluation order, and control flow.
- Apply cleanup to new or modified code. Do not reformat unrelated code,
  third-party sources, or serialized test payloads unnecessarily.

## Checks

After ./scripts/bootstrap.sh:

    ./scripts/check-style.sh
    ./scripts/zig build test
    ./scripts/zig build -Doptimize=ReleaseSafe

Run real-core scenarios from the repository root. Do not overwrite an
existing disk just to rerun a test; create a fresh test disk or explicitly
choose a disposable one.
