# Project agent memory

This file is the project's committed home for project-intrinsic agent knowledge: build, test, release, architecture, and sharp-edge notes that should travel with the code.

Computer Vitals is a native SwiftUI macOS app: quota headroom plus machine health in one window.
Start with [README.md](README.md), then the document in `docs/` for whatever you are touching -
they are the authoritative reference and are kept current.

## Build, test, run

```bash
swift build && swift test          # whole package; expected warning-clean under Swift 6
./Scripts/build-app.sh             # assembles and signs dist/Computer Vitals.app
swift run vitals-probe --help      # every sampler with no UI in the way
```

`swift test` is the gate. `vitals-probe` is how you check a sampler against reality without
launching the app - it links the same `VitalsCore`, so what it prints is what the app shows.

## Sharp edges that have already cost time

- **`rusage_info_v4.ri_user_time` is in mach absolute time units, not nanoseconds.** Reading it
  as nanoseconds silently reports ~2% for a process using a full core. All such conversions go
  through `MachTimebase`; do not add another.
- **`host_page_size` is 16384 on Apple Silicon.** Never assume 4096 anywhere near memory.
- **`proc_pid_rusage` wants the destination struct's address reinterpreted as `rusage_info_t *`.**
  Passing the address of a pointer variable compiles, returns success, and leaves the struct
  zeroed.
- **`proc_pid_rusage` returns EPERM for other users' processes.** That is permanent and
  deliberate - the app refuses privilege escalation. Do not "fix" the resulting gaps; the count
  of unreadable processes is carried on the model on purpose.
- **Diagnostics and the process panel are dormant, not deleted.** `DiagnosticsView` has no scene
  and no route, and `ProcessPanel` is no longer on the dashboard; both are kept compiling for a
  possible return. `VitalsScenesTests` fails if any window, control, or shortcut exposes either
  again. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#dormant-surfaces).
- **Process enumeration and suspicion are disconnected from sampling**, via the single switch
  `ProcessAnalysis.participatesInSampling`. While no surface renders them, a pass skips
  enumeration, grouping, history, and S1-S4, and takes uptime from the monotonic clock rather
  than from the process reading. This is what put idle CPU under its budget. Do not reconnect it
  without a surface to justify it; `DormantProcessSamplingTests` guards both directions.
  `vitals-probe processes` and `watch` opt in explicitly so they still read a real machine;
  `sample-cost` and the app keep the dormant default.
- **A `Canvas`'s own drawing commands ignore `foregroundStyle`.** `context.stroke(path, with:
  .color(...))` is an explicit shading, so a `.foregroundStyle(...)` on the `Canvas` view is
  dead. That is how a stale-marking hatch meant to be warning-tinted at 16% shipped as opaque
  white stripes across the Codex card. Use `.foreground` shading when the environment's style
  is what you want, and render the view to pixels before believing it.
- **A reading that is not current is marked, never veiled.** One thin leading rule plus the
  `NotCurrentBadge` word and shape, resolved through `NotCurrentMark`; nothing is ever painted
  over the figures and nothing is dimmed. `QuotaCardRenderingTests` renders the real views and
  measures them, so a treatment that obscures a quota figure fails the suite rather than the
  reader. The contract is in
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#failure-is-a-value-not-an-exception); the fixture
  dump that shows every state and width is in
  [docs/TESTING.md](docs/TESTING.md#reviewing-the-interface).
- **Age is part of that contract, and `Freshness` must stay derived.** Sampling stops while the
  window is unobserved, so a dashboard keeps showing good figures nobody is maintaining. A
  *stored* freshness could only be refreshed by a sampling pass, and every pass computes it right
  after sampling - so the value left behind always read "Updated 0s ago" no matter how long ago
  sampling stopped. It is computed from the clock on demand instead; do not turn it back into a
  stored snapshot. `PausedFreshnessTests` and `FreshnessReadoutRenderingTests` guard it.
- **On resume the CPU and network baselines are kept, not dropped.** Only the per-process deltas
  go, because group identity cannot survive a gap. A rate across a gap of *unknown* length is not
  a rate, so the gap is measured instead and bounded at `SystemSampler.maximumCarriedGap`.
  Dropping the baselines is what made a window glanced at for under one cadence interval show
  "measuring… needs two samples" forever: the first pass after a resume is immediate and the
  second is a full interval later. `PausedSamplingRatesTests` guards both ends.
- **The app never takes focus on its own.** Only launch and reopen may bring a window forward,
  both through `VitalsAppDelegate`; sampling and refresh touch no AppKit. `WindowActivationTests`
  guards this - a background utility that jumps in front of the reader is a defect.
- **Finder launches with a system-only `PATH`.** `QuotaProcessRunner` pins the quota executable,
  then gives it a minimal child environment whose bounded PATH includes both npm runtime and
  user-local CLI locations; do not replace it with the GUI process's inherited PATH. See
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#the-one-subprocess).
- **`open` discards stderr.** App-side measurements go through `os_log`; see `LaunchMetric`.
- **`CGWindowListCopyWindowInfo(.optionOnScreenOnly)` is scoped to the caller's Space.** A window
  on another desktop looks nonexistent. `Scripts/capture-windows.swift` uses `.optionAll`.
- **Cocoa window restoration can restore *no windows*.** `NSQuitAlwaysKeepsWindows` is false and
  `VitalsAppDelegate` guarantees a window; use `open -F` when testing launch.
- **SwiftUI `onDisappear` does not fire on occlusion.** Window visibility - and therefore whether
  sampling runs at all - goes through `WindowVisibilityReporter`.
- **Unequal column heights stretch panel contents.** Columns end with `Spacer(minLength: 0)` so
  slack lands between panels instead of inside their rows.

## Non-negotiable product constraints

These are approved product decisions, not preferences. Changing one is a product decision, not a
refactor.

- **No thermal metric anywhere** - no temperature, fan speed, or thermal pressure, in any window,
  setting, model field, sampler, or test.
- **No GitHub, commit, streak, or code-activity feature.**
- **Only Claude and Codex are queried.** Grok and Kimi exist solely as disabled entries and must
  never appear in an argument list.
- **One subprocess only**, the scoped quota query. Every system metric is read natively in-process;
  no recurring shell commands.
- **Read-only.** Nothing is killed, suspended, reniced, quit, or throttled.
- **Nothing leaves the Mac and nothing about processes is written to disk.** See
  [docs/PRIVACY.md](docs/PRIVACY.md).
- **Assessments say "suspicion", never "cause"**, always carry their evidence and window, and never
  fire on size alone. [docs/SUSPICION.md](docs/SUSPICION.md) is the contract; its false-positive
  corpus is the acceptance gate.

## Conventions

- `Sources/ComputerVitals` holds only `@main`. Logic belongs in `VitalsUI` or `VitalsCore` so it can
  be tested.
- Failure is a value, not an exception: samplers write a status onto `Module<T>` and leave the last
  good value in place. Never throw into a view; never present a retained value as fresh.
- Absence is not zero. A metric with no reading yet renders as absent - the first tick has no CPU
  or network *rate*, and 0 would be a claim.
- Colour, severity, and spacing come from `VitalsPalette`, `Severity`, and `VitalsTheme`. Views do
  not hold raw colours or ad-hoc numbers, which is what keeps contrast and semantics consistent.
- Time is injected (`VitalsClock`) so windows and gaps replay exactly in tests.
- Performance budgets and how each is measured live in [docs/PERFORMANCE.md](docs/PERFORMANCE.md).
  Re-measure rather than assume, and never quietly relax a budget.

## Maintaining this file

Keep this file for knowledge useful to almost every future agent session in this project.
Do not repeat what the codebase already shows; point to the authoritative file or command instead.
Prefer rewriting or pruning existing entries over appending new ones.
When updating this file, preserve this bar for all agents and keep entries concise.
