# Testing

```bash
swift test                                      # everything
swift test --filter SuspicionFalsePositiveTests  # one suite
```

The suite is fast and fully deterministic, with two deliberate exceptions noted below.

## What is covered

| Suite | Covers |
|---|---|
| `SamplerCalculationTests` | CPU delta arithmetic, memory page arithmetic, the page-size and mach-timebase traps, network rate deltas, disk thresholds, byte formatting |
| `QuotaParserTests` | schema 2 and 3 acceptance, schema 4 rejection, additive schema 3 fields being ignored, both real `resetsAt` formats, absent reset times, credits present and absent, malformed output, unrequested-provider filtering, unknown window kinds |
| `ResetWordingTests` | every band of the countdown wording, including "resetting now" and no-reset-time |
| `QuotaDegradationTests` | every degradation branch, last-good retention, manual floor, background cadence, exponential backoff and its recovery, a backoff holding back the query without disabling the control, refresh coalescing, provider scoping, and Finder-style child PATH composition for npm and user-local tools without unrelated inherited variables |
| `ProcessGroupingTests` | rollup arithmetic, PID-reuse identity, the machine's per-process CPU ceiling, growth deltas, membership growth, both sort orders, permission honesty |
| `SuspicionSignalTests` | each of S1-S4 at its exact threshold boundary, and the magnitude floors |
| `SuspicionLevelTests` | the machine-health gate, level assignment, cleared groups, size-invariance |
| `SuspicionHistoryTests` | too-young windows, gaps, gap recovery, starved sampling, a pass with no machine reading, process exit, membership replacement, bounded history |
| `SuspicionFalsePositiveTests` | the acceptance corpus - see [SUSPICION.md](SUSPICION.md#how-this-is-verified) |
| `DormantProcessSamplingTests` | an ordinary sample enumerates no processes and evaluates no suspicion, machine health and uptime survive the skip, and the preserved implementation still groups a real machine when reconnected - see [ARCHITECTURE.md](ARCHITECTURE.md#dormant-surfaces) |
| `VitalsThemeTests` | measured WCAG contrast for every ink tier and semantic hue, on every surface, in both contrast variants |
| `SeverityTests` | every severity threshold boundary and the state-to-style mapping |
| `ProviderStatusNoteTests` | the line a provider's own stale, rate-limited, failed, or signed-out status puts on its card, the closing sentence following whether a reading is behind it, which figures the card may draw and mark, and that both marked surfaces - the card and the system panel - speak the state rather than only showing it |
| `VitalsViewModelTests` | first-run, provider scoping, degradation reaching the view model, what the quota column says with no cards and with a failure line over retained ones, sort orders, manual-refresh discipline, preference persistence |
| `VitalsScenesTests` | the app declares only the dashboard window and Settings, no diagnostics scene, route, or Command-D, and no process panel on the dashboard - see [ARCHITECTURE.md](ARCHITECTURE.md#dormant-surfaces) |
| `PausedFreshnessTests` | a dashboard whose sampling has stopped names its real age and is marked not current, the ordinary two-second cadence never trips that marking, quota's own five-minute cadence never trips it either, and a returning window samples again |
| `PausedSamplingRatesTests` | repeated visible bursts too short for a second pass still end in CPU and network rates, the very first pass still has none, the carried baseline is bounded at both ends, and the occlusion pause survives |
| `FreshnessReadoutRenderingTests` | the header readout rendered offscreen in both states, measured rather than eyeballed: the not-current marking adds warning-tinted ink and never dims or covers the line it describes |
| `QuotaCardRenderingTests` | the quota column rendered offscreen in every state and at every width it is given, measured rather than eyeballed: no repeating texture over the figures, no veil or dim over the ink, and marking a card as not current draws a rule down its leading edge while reflowing none of the text already on it |
| `DashboardLayoutTests` | the deterministic 60/40 split measured after insets and the gap, the two-column threshold, a stale wide measurement clamped rather than overflowing, and the type-scale and hit-target floors |
| `WindowActivationTests` | only launch and reopen may bring a window forward; sampling and refresh touch no AppKit |

## How determinism is achieved

**A synthetic clock.** `SyntheticClock` only moves when a test moves it, so a five-minute
window is exactly 150 samples rather than approximately 150. Everything that reads time takes a
`VitalsClock`; nothing calls `Date()` directly.

**Supplied uptime.** The suspicion engine takes the sample uptime as a parameter, so a test can
replay a window with an exact 22-second gap in the middle.

**A stub quota runner.** Every degraded path - timeout, crash, malformed output, unsupported
schema, rate limit, signed out, missing binary - is a scripted outcome. No test spawns a
subprocess or touches the network.

**Fixtures, not captures.** Quota fixtures mirror the tool's real schema with synthetic values.
Process fixtures are constructed. Nothing from a real machine's process table or quota account
is committed - see [PRIVACY.md](PRIVACY.md#what-is-in-this-repository).

**Two deliberate exceptions.** A handful of tests read the real machine, because arithmetic
against a fixture cannot prove the syscall works: that the host reports a plausible page size,
that a load average comes back in a sane range, that the disk sampler reads this volume, and
that the process sampler can see the test process itself with a non-zero footprint. They assert
plausibility, not specific values, so they hold on any Mac.
`DormantProcessSamplingTests` reads the real machine for the same reason: an empty enumeration
is only evidence the work was skipped if a reconnected one on the same Mac is not empty.

## Live verification with the probe

Some things cannot be proven by a unit test. `vitals-probe` exists for those.

```bash
swift run vitals-probe system            # cross-check against Activity Monitor
swift run vitals-probe processes         # CPU order
swift run vitals-probe processes --memory
swift run vitals-probe quota             # real tool, real windows, real wording
```

`processes` and `watch` turn process sampling back on explicitly, because the shipped app leaves
it disconnected - see [ARCHITECTURE.md](ARCHITECTURE.md#dormant-surfaces).
That is what keeps their output a real reading of this machine rather than an empty table.
`sample-cost` deliberately keeps the shipped default, so the cost it reports is the cost the app
actually pays.

### Suspicion model observation

```bash
swift run -c release vitals-probe watch --minutes 7
```

Runs the real engine against the real machine and reports every label it produces, with the
evidence. This is how the "zero false strong-suspicion labels during ordinary use" bar is
checked rather than claimed - see [PERFORMANCE.md](PERFORMANCE.md#suspicion-model-observation)
for recorded runs.

### Verifying per-process figures against Activity Monitor

The footprint column is `ri_phys_footprint`, which is the number Activity Monitor shows in its
Memory column. To confirm on any process:

```bash
swift run vitals-probe process-cost --pid <pid>
footprint -p <pid>                  # phys_footprint should match
```

Cross-checked during development: `footprint -p` reported 924 MB for a process this app's
sampler read at 924 MB and `top` reported as 924M.

## Reviewing the interface

Build, run, and capture each window:

```bash
./Scripts/build-app.sh --debug
open -F 'dist/Computer Vitals.app'
swift Scripts/capture-windows.swift .review
```

What the capture script needs from this Mac is in [BUILDING.md](BUILDING.md#reviewing-the-interface).

The quota states that need a provider to misbehave are reachable without one. This writes the
whole set - fresh, per-provider stale, rate-limited, failed and signed out, module stale, module
rate-limited, module signed out both with a reading behind it and with none, tool missing, no
providers enabled, no reading yet, and no windows returned - at every width the column is given,
as PNGs to look through side by side:

```bash
CV_QUOTA_FIXTURE_DIR=.review/states swift test --filter QuotaCardRenderingTests
```

`swift Scripts/capture-windows.swift .review --pid N` captures one specific process, which is
how a freshly built bundle is reviewed while an installed copy keeps running untouched.

States worth reviewing as a set, because inconsistencies only show up in comparison:

| State | How to reach it |
|---|---|
| First run | reset preferences (see [BUILDING.md](BUILDING.md#resetting-to-first-run-state)) |
| Loading | the first second after launch - CPU and network read as absent, not zero |
| Healthy dashboard | ordinary use |
| Quota warning and critical | wait for a window to fall below 25% and 10% |
| Quota tool missing | temporarily rename the installed tool - renaming it only on `PATH` is not enough, because discovery also searches the npm prefix and the bounded install directories |
| Quota failing before any reading | replace the installed tool with a stub that exits non-zero - the column names the failure, never "no providers are enabled" |
| Two-column split | at full width the quota column is exactly 60% and system 40% of the width left after the insets and the gap - `DashboardLayoutTests` asserts the arithmetic, this confirms it renders |
| Responsive layout | inspect 1040 × 720, 700 × 760, and 440 pt wide; drag repeatedly through 721 → 719 pt and 461 → 459 pt, then wide → narrow → wide. The header and refresh control stay visible, 1040 pt remains two-column, narrower widths stack immediately, and no horizontal scroll appears. |
| Increased contrast | `open -F --env CV_FORCE_HIGH_CONTRAST=1 'dist/Computer Vitals.app'` |
| Reduced motion | System Settings › Accessibility › Display › Reduce motion |
| Differentiate without colour | System Settings › Accessibility › Display › Differentiate without color |
| No battery | a desktop Mac, or read the code path - the row is absent, never a zero gauge |

The dashboard is the app's only window, alongside Settings, and it carries two panels: quota and system health.
`DiagnosticsView` and `ProcessPanel` are retained in the codebase but are not part of the shipped interface - see [ARCHITECTURE.md](ARCHITECTURE.md#dormant-surfaces).
`VitalsScenesTests` guards that, and a review pass should confirm it in the built app too: the Window menu must list only Computer Vitals, Cmd-D must do nothing, and no process list may appear.
The pre-retirement route inventory is recorded in
[ARCHITECTURE.md](ARCHITECTURE.md#retirement-record).

### Reviewing without stealing focus

The app must never pull itself in front of the reader, so a review pass must not do it either.
Do not drive the app with `activate`, `set frontmost to true`, or synthetic keystrokes: those *are* focus changes, and they make it impossible to tell whether the app raised itself or the automation did.
Launch it with `open -g` so the window appears without activation, then read the result with `swift Scripts/capture-windows.swift`, which captures by window list rather than by focus.
`WindowActivationTests` asserts the invariant in the source; this is how it is confirmed on screen.

Confirm on screen that pressing the ordinary Refresh button leaves the frontmost application
unchanged, and end the pass by terminating the app yourself rather than expecting it to exit.

## Accessibility checks

- Every gauge, rail, and row is `.accessibilityHidden` on the decoration and carries a spoken
  label and value on the row, so VoiceOver reads "Claude week, 29 percent remaining, resets in
  1 day 14 hours" rather than announcing a shape.
- Reset countdowns have a separate spoken form: "1 day 16 hours", not "1d 16h".
- Nothing exceptional is conveyed by colour alone. Warning and critical states carry a symbol
  and a word; with Differentiate Without Color on, the accent level earns a symbol too.
- Contrast is asserted numerically for both contrast variants rather than eyeballed.
- Every interactive control has a keyboard path, a visible focus ring, and a hit target of at
  least 30 pt, asserted by `DashboardLayoutTests`.
- Gauge animation is disabled entirely under Reduce Motion.
