# Project development guidelines

## Scope

Default to the smallest complete change that satisfies the request while
preserving safety, correctness, and existing behavior outside its scope.
Include necessary tests and documentation, but do not add adjacent features,
speculative abstractions, unrelated cleanup, or extra configuration without
agreement. Reuse existing patterns and coverage where practical. If the task
requires substantially broader work than expected, explain why and confirm
the expanded scope before proceeding. Report unrelated issues separately
unless they block the requested change.

## Execution efficiency

- Keep work within the scope above. State the intended change briefly and
  surface substantial research or architectural work before expanding it.
- After roughly 8-10 tool calls or two failed build/debug iterations, pause
  to summarize findings, the blocker, and the next step. This is a progress
  checkpoint, not a hard limit or a reason to compromise correctness.
- Batch independent inspections and related edits; prefer targeted reads and
  filtered output. Follow the targeted-validation rules below and reuse
  passing results rather than repeating unaffected checks.
- Retain conclusions, not raw logs or exhaustive inventories, in handoffs.
  At feature boundaries, prefer a fresh session with a short handoff: current
  commit/task, live-machine safety constraints, and relevant unresolved issues.
  Refer to repository documentation instead of repeating project history.

## Architecture

- The host owns VICE, SDL, input timing, disks, and owned video frames.
- All core calls stay on the emulation thread.
- Workers may encode owned pixel/PCM copies but must never call the core.
- Capture requests use a bounded mailbox; the main thread never waits for
  socket I/O, encoding, or a worker lock. Preserve recent-window semantics.
- Capture timestamps share the host timer. Audio start is sample-duration
  based, not a physical playback timestamp.
- Live controls use per-key finite deadlines. Input expiry cannot depend
  on socket clients or acquiring their receipt lock. Never retry silently.
- Live disk commands select direct catalog images, never client-supplied
  host paths. Software in assets/disks/software/ is always protected.
  Fixed storage slots live in XDG state disks/ and are formatted lazily on
  first insertion, never over existing files. Hold both catalog-root locks
  until VICE stops. Box labels are optional sidecars, separate from opaque
  disk IDs and on-disk headers. Use <disk-id>.d64 image filenames; disk-box
  listings expose only id and label, never protection/allocation status.
  Snapshot mutable labels before socket I/O;
  labelling must not take over input or create a disk image. Test with
  disposable roots; preserve saved disks.
- Reset preserves disk/eject intent and invalidates media using an epoch.
- Runtime assets, vendor sources, tools, and captures remain untracked.
- The resident is stock Pi plus a narrow C64 extension in a separate
  TypeScript process. The operator launcher and dedicated model tools may
  start, stop, and check the status of the resident's configured C64 host.
  The tools accept no executable, path, PID, or shell command from the
  model. Check the live process and socket rather than trusting a cached
  flag. Starting an already-running host or stopping an already-stopped
  host is a no-op. Report uncertain state without retrying.
- Keep provider/auth details out of the host and model tools; no shell, paths,
  or generic RPC tool. Isolate resident config/resources from coding Pi.
- Never put credentials, provider response bodies, or private reasoning in
  model prompts or public logs. Delegate supported OAuth flows to Pi; do not
  implement another auth framework or import other apps' credential files.
  Exception: user-authorized Microtown and Foxtrot BBS credentials may be
  supplied in a private, unversioned prompt append for their respective
  microtownbbs.com:6400 and foxtrotbbs.hopto.org:6400 logins.
  Never include them in versioned skills, tests, or documentation. This does
  not permit other credentials or raw transcripts in prompts/public logs;
  avoid repeating the BBS password in commentary or validation output.
  Private SDK conversation files may contain model reasoning and screenshots.
- Pi's TUI renders activity, without dumping media or provider payloads.
  Thinking is visible by default with an opt-out. C64 tool calls/results
  require --verbose; errors remain visible. Treat the terminal as operator
  output, not a default public feed.
  Never print encrypted state/signatures or promise hidden reasoning.
- Budget/interrupt cancellation is a normal stop, not host failure. Genuine
  transport failures and uncertain mutations must not be hidden by a timeout.
- Preserve complete tool-result groups when bounding history. Stop on
  uncertain commands; never silently retry inference or native mutations.
- Character instructions live in UTF-8 prompt files, not the agent loop.
  A custom prompt replaces the default; private SYSTEM_APPEND.md adds to
  either story. Bundled modem guidance loads only with --modem. Tool
  permissions stay enforced in code.
- Manuals are a curated, read-only bookshelf with fixed IDs and bounded
  excerpts. No model URL/path/download tools. Historical book files remain
  ignored reference assets, not MIT-licensed or packaged project content.

## Licensing

- Project-owned code and documentation use MIT.
- Preserve dependency notices and review new code or assets for compatible
  licensing. Do not copy GPL implementation code into the host casually.
- VICE and ROM assets retain separate terms. Dynamic loading alone is not
  an exemption from GPL obligations for distributed combinations.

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

Use targeted validation by default to keep iteration fast:

- Documentation, prompt wording, and commit organization: whitespace/style
  checks only; do not rerun code tests unless behavior changes.
- Small TypeScript changes: type check and the relevant test file.
- Small Zig changes: build and relevant unit tests.
- Disk writes, input timing, firmware, or protocol changes: run the relevant
  disposable-host integration test, not every real-core scenario.
- Reserve the full suite for broad refactors, release checkpoints, or an
  explicit request. Do not run it automatically after every change.

Batch related edits before validating. Reuse passing results unless later
edits affect them; avoid overlapping suite runs. Report what was checked
and any meaningful validation gaps instead of running everything by default.

Add tests for meaningful behavior, tricky edge cases, and regressions, not
mechanically for every edit. Reuse existing coverage for wording changes,
straightforward wiring, and behavior already tested.

The full validation checklist, after `./scripts/bootstrap.sh` and `npm ci`:

    ./scripts/check-style.sh
    ./scripts/zig build test
    ./scripts/zig build -Doptimize=ReleaseSafe
    npm run check
    npm test

`npm run test:host` also needs the full `./scripts/build.sh` build and
`c1541` from standalone VICE on PATH.

Agent tests use scripted loopback inference, never real credentials. Native
control/capture clients and tests under scripts/ still use standalone Python.

Run real-core scenarios from the repository root. Do not overwrite an
existing disk just to rerun a test; create a fresh test disk or explicitly
choose a disposable one.
