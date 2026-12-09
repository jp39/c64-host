# C64 host development

Use the smallest complete change. Keep project-owned code/comments within
80 display columns. Do not reformat vendor sources. Preserve all dependency
notices and GPL markings in native/sd2iec and the VICE patches.

The host owns VICE, SDL, input timing, disks, and owned video/audio frames.
All core calls stay on the emulation thread. Workers encode owned copies
only. Bounded capture/input paths must not wait on clients or worker locks.
Capture timestamps share the host timer; input expiry uses finite per-key
deadlines independent of client receipt locks. Never retry silently.

Software catalogs are protected. Mutable slots are formatted lazily, never
over existing files. Hold both catalog-root locks until VICE stops. Labels
are optional sidecars, separate from opaque disk IDs and on-disk headers.
Listings expose only ID/label. Reset preserves disk/eject intent and uses a
media epoch. Keep runtime assets, tools, vendor sources, and captures ignored.

The resident is a separate application. Do not add providers, credentials,
model prompts, shell tools, or scenario downloads to the host. Native
resource defaults follow the install prefix, not any resident checkout.
The historical XDG c64-resident state root must not change accidentally.

Validation is targeted: style, Zig build and relevant unit tests for small
native changes; relevant disposable-host integration coverage for input,
disks, firmware, protocol, or dependency paths. Do not rerun every real-core
scenario by default. See docs/results.md for commands. Python clients/tests
use standalone Python. Never attach tests to the live machine, reuse saved
disks, or overwrite provisioned resources merely to rerun a check.

Pause after about 8-10 tool calls or two failed iterations with findings,
blocker, and next step. Prefer independent batched inspections and reuse
passing results. Host builds and tests have no Node/Pi/Hermes dependency.
