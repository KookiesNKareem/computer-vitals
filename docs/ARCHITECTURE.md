# Architecture

Computer Vitals is one native macOS process.
There is no server, no port, no HTTP, no browser, and no privileged helper.

## Shape

```
ComputerVitals (executable)   @main only - one file
  └── VitalsUI (library)      SwiftUI views, view model, design system
        └── VitalsCore        model, native samplers, quota, suspicion engine

vitals-probe (executable)     the same VitalsCore with no UI - see docs/TESTING.md
```

Everything except the `@main` declaration lives in a library, which is what makes the view
model and the whole presentation layer testable.
`VitalsCore` has no SwiftUI dependency at all, so a future menu-bar scene would be another
scene over the same engine rather than a second implementation.

## Data flow

```
                    ┌──────────────────────────────┐
   timer (2 s) ───► │ VitalsEngine (actor)         │
                    │  · owns sampling             │
                    │  · owns bounded history      │
                    │  · runs the suspicion engine │
                    └───────────┬──────────────────┘
                                │ one immutable Vitals snapshot
                                ▼
                    ┌──────────────────────────────┐
                    │ VitalsViewModel (@MainActor) │
                    │  · awaits snapshots          │
                    │  · holds presentation state  │
                    └───────────┬──────────────────┘
                                ▼
                          SwiftUI views
```

`VitalsEngine` is an actor because it holds the mutable measurement history that the
suspicion model needs and is driven from a timer.
`VitalsViewModel` is `@MainActor` and `@Observable`.
Concurrency safety is therefore structural rather than remembered: sampling cannot touch the
UI, and publication happens on the main actor by construction.

## Failure is a value, not an exception

`Module<T>` carries the last good value, when it was sampled, and a status.
A failed sampler writes a status and leaves the value in place; it never throws into a view
and never empties a card.
Because failure is a value there is exactly one rendering path, and "never present a stale
value as fresh" is enforced by the type rather than by discipline - `freshValue` returns nil
unless the status is `fresh`.

A partial dashboard is the product working correctly.
A blank or crashed window is the product broken.

A retained value that is on screen is marked rather than obscured.
The marking is a thin rule down the leading edge of the surface plus `NotCurrentBadge` - a
shape and the words "not current" - with the same phrase appended to the accessibility label,
so the state never rests on colour, on texture, or on sight alone.
Nothing is ever painted over the figures and nothing is dimmed: a retained reading is the only
number the reader has, and an unreadable one is worse than a marked one.
`QuotaCardRenderingTests` renders the real views and measures that.

Age is part of the same contract, and it applies to readings that never failed at all.
Sampling stops while the window is unobserved, so a dashboard can go on showing perfectly good
figures that are simply no longer being maintained, and presenting those as live is the same lie.
`Freshness` is therefore derived from the clock whenever it is asked for rather than stored by
the last pass - a stored snapshot could only be refreshed by a pass, and every pass computes it
immediately after sampling, so the value left behind always read "Updated 0s ago" however long
ago sampling had stopped.
Past `Freshness.systemNotCurrentAfter` the header names the real age and turns amber through the
existing treatment; quota is excluded from that rule because its cadence is five minutes by
design, so its age is not evidence that anything has stopped.
`FreshnessReadoutRenderingTests` renders the readout and measures that the marking adds ink
rather than taking it away.

## Native sampling

No system metric spawns a subprocess.
Each sampler is small, has one job, and is separately testable.

| Metric | API | Replaces |
|---|---|---|
| CPU utilisation | `host_statistics(HOST_CPU_LOAD_INFO)` | `top -l 2` |
| Load average | `sysctlbyname("vm.loadavg")` | `uptime` |
| CPU topology | `sysctlbyname("hw.perflevel*.logicalcpu")` | `sysctl -n` |
| Memory | `host_statistics64(HOST_VM_INFO64)` | `vm_stat` |
| Page size | `host_page_size` | - |
| Memory pressure | `sysctlbyname("kern.memorystatus_vm_pressure_level")` | `memory_pressure` |
| Swap | `sysctlbyname("vm.swapusage")` | `sysctl vm.swapusage` |
| Per-process CPU and memory | `proc_listpids` + `proc_pid_rusage(RUSAGE_INFO_V4)` | `top -l 2 -o cpu` |
| Battery | `IOPSCopyPowerSourcesInfo` | `pmset -g batt` |
| Battery health | `IOServiceMatching("AppleSmartBattery")` | `ioreg -r -c AppleSmartBattery` |
| Network throughput | `getifaddrs` + `if_data` | `netstat -ib` |
| Primary interface | `SCDynamicStore` | `route get default` |
| Disk capacity | `URLResourceValues.volumeAvailableCapacityForImportantUsage` | `df -k` |

**No thermal metric is collected.**
There is no thermal sampler, no thermal field in the model, no thermal row in any window,
no thermal setting, and no thermal test.
Nothing calls `powermetrics`, `pmset -g therm`, `ProcessInfo.thermalState`, or the battery
service's temperature key.

### Three traps, each with a regression test

1. **Page size is not 4096.** It is 16384 on Apple Silicon. Hard-coding it understates every
   memory figure by 4x. `MemorySampler` always reads `host_page_size`, carries the value it
   used on the reading, and `SamplerCalculationTests` asserts the same page counts produce
   exactly four times the bytes on a 16K host as on a 4K one.
2. **`rusage_info_v4.ri_user_time` is in mach absolute time units, not nanoseconds** - despite
   reading like a nanosecond counter. On this Mac the timebase is 125/3, so the naive reading
   reported 2.4% for a process `top` showed at 84%. `MachTimebase` exists to give that
   conversion one testable home.
3. **`proc_pid_rusage` takes `rusage_info_t *`, which is `void **`.** The correct call
   reinterprets the destination struct's address. Passing the address of a separate pointer
   variable compiles, returns success, and silently leaves the struct zeroed.

### What is deliberately not measured

`proc_pid_rusage` returns `EPERM` for processes owned by another user - roughly a third of
the processes on a typical Mac, including `kernel_task`, the window server, and the system
daemons.
`/usr/bin/top` sees them only because it is installed setuid root.

Computer Vitals will not install a privileged helper or ask for an admin password, so those
processes are **absent from the process surface**.
Machine-wide CPU and memory come from `host_statistics`, which needs no privilege, so the
summary readings stay complete even though the per-process attribution below them does not.
The count of unreadable processes is carried on the model and rendered by `DiagnosticsView`,
which is dormant - see [the dormant diagnostics view](#the-dormant-diagnostics-view) - so the
current app does not surface that count anywhere.

## The one subprocess

The scoped quota query is the only process this app spawns.

- Launched with an argument array, never a shell string, so no interpolation path exists.
- Absolute path resolved once at launch and pinned: the user-level npm prefix first, then
  `~/.local/bin`, the bounded Homebrew and system directories, and only then `PATH`, because a
  Finder launch inherits a system-only `PATH` and would otherwise not find the tool at all.
  Symlinks are left unresolved so a package-manager update does not invalidate the pin.
- `--full` is never passed: it returns account identity the product does not need.
  `--allow-keychain-prompt` is never passed, so no system password dialog can appear.
- Minimal environment, stdin closed, both pipes drained concurrently with a hard byte
  ceiling, bounded timeout, terminated and then killed if it ignores the term. The child PATH
  places the pinned tool's directory and the bounded Homebrew, system, npm-prefix, and
  `~/.local/bin` runtime locations before inherited PATH entries. Finder launches with a
  system-only PATH, while the npm entry point uses `env node` and the Codex fallback may need
  to resolve the CLI from `~/.local/bin`.
- Never on the main thread.
- An empty provider list never becomes an unscoped query: without `--provider` the tool
  would query every provider it knows, including the ones this product keeps disabled.

`QuotaService` owns every refresh and is deliberately restrictive, because aggressive polling
makes the provider rate-limit and destroys the live reading the product exists to show.
Refreshes are coalesced, manual refreshes are floored at 30 seconds, rate limits back off
exponentially, and the last good value is retained with honest freshness throughout.
A backoff holds back the quota query only - including for a scope no attempt has covered -
and never the manual control itself.
The same press re-reads the whole machine, and nothing about a provider rate limiting makes a
local reading unsafe to take, so a backoff that can reach an hour must not leave the app's only
manual control dead for an hour.
What the user is told differs by where the rate limit surfaced, and neither line invents a
promise the app does not keep.
A run that failed outright says "The provider is rate limiting" and names the retry time,
because that time is the module's own state.
A provider reporting its own rate limiting inside a run that otherwise succeeded leaves the
module fresh, so its card says only that the provider is rate limiting and that the numbers
shown are its previous reading - which is what is true of that card.

Both the coalescing and the floors are keyed on the *question being asked*, not on timing
alone.
A caller only joins a refresh already in flight when that run covers its provider scope, and
a scope no attempt has covered is not withheld by the manual floor or the background cadence
- otherwise enabling a provider in Settings answers it from a query that was never going to
ask about it, and the new provider is missing from the window until the cadence comes round.
A scope already covered is floored exactly as before, so repeating a question still collapses
to one subprocess and narrowing the scope spawns none: the retained value already answers it.

## The suspicion engine

See [SUSPICION.md](SUSPICION.md) for the model, its thresholds, and its limits.
Structurally: `ProcessHistoryStore` holds bounded per-group history in memory and nowhere
else, and `SuspicionEvaluator` is a pure function of that history.
Both take their thresholds as a value and their time as a supplied uptime, which is what lets
the tests replay exact windows and gaps through a synthetic clock.

## Design system

Colour lives in `VitalsPalette`, severity in `Severity`, and type, spacing, and layout in
`VitalsTheme`.
No view reaches for a raw colour: it resolves one through the palette in the environment,
which is what makes the increased-contrast surface work everywhere rather than in the places
someone remembered.
`Severity` is the single source of truth for how a reading is presented, so the same state
cannot appear with two different meanings in two different views.
Thresholds and the state-to-style mapping are both pinned by tests.

The two-column split is deterministic rather than flexible: above
`Layout.twoColumnMinimumWidth` the quota column takes exactly
`Layout.quotaColumnFraction` of the width left after the window insets and the gap between the
columns, and system health takes the rest. Below that width the dashboard stacks into one
column, and below `Layout.compactWidth` the system readings collapse to a compact strip.
`DashboardLayoutTests` pins the arithmetic.

## App Sandbox is deliberately not enabled

This is a considered deviation from the original plan, recorded here rather than left silent.

The App Sandbox confines a child process to the app's container.
The quota tool reads its own local authentication sources from the user's home directory and
makes its own network requests on its own behalf, so under the sandbox it would be cut off
from both and the only feature with an external dependency would stop working.

What the sandbox would have protected against is largely absent by construction:
the app opens no listening socket, makes no outbound request of its own, holds no credential,
writes nothing about processes to disk, and renders every string through SwiftUI `Text`,
which has no interpreter and therefore no injection sink.

The bundle is ad-hoc signed. A locally built app carries no quarantine attribute, so
Gatekeeper never gates it and notarisation - which exists so *other people* can safely open a
downloaded app - is not a problem this build has.

## Window behaviour

`NSQuitAlwaysKeepsWindows` is false and `VitalsAppDelegate` guarantees a visible window on
launch and on reopen.
This is not hypothetical: with Cocoa state restoration active, quitting while the window was
closed made the next launch restore *no windows*, leaving the app running with nothing on
screen. A utility launched from Spotlight has to produce a window.

`VitalsScenes` declares one `Window` and `Settings`, and nothing else.
`VitalsScenesTests` asserts that, because a scene is what turns a view into a Window-menu entry, a keyboard shortcut, and a restoration entry all at once.

## Dormant surfaces

The shipped window is the dashboard: a quota column and a system-health column, and nothing else.
Two built surfaces sit behind that line, retained but unreachable.

### Retirement record

Before the surfaces were disconnected, every end-user route to diagnostics was reproduced
against the parent of the retirement commit and recorded here:

| Route | Former behaviour |
|---|---|
| Dashboard header | The diagnostics icon called `openWindow` with the diagnostics scene identifier. |
| "What's using this Mac" panel | Its **Details** button called the same `openWindow` route. |
| Window menu | Declaring `Window("Diagnostics", …)` automatically exposed the scene as a window command. |
| Command-D | The diagnostics `Window` scene owned this keyboard shortcut. |
| Restoration | The declared scene gave Cocoa a diagnostics restoration entry; a previously open diagnostics window could return as part of scene restoration. |
| Reopen / second launch | If diagnostics was already the only main window, the generic reopen delegate could keep or bring that candidate forward. It did not create diagnostics from a dashboard-only state, but it could re-expose an existing diagnostics candidate. |

The dashboard controls and both of their help strings were removed, and the diagnostics
`Window` declaration was removed rather than merely hidden. With only the dashboard `Window`
scene left, the menu, shortcut, restoration, and reopen routes have no diagnostics window to
target. Stale Cocoa window state is also rejected by `VitalsAppDelegate`.

### The dormant diagnostics view

`Sources/VitalsUI/Diagnostics/DiagnosticsView.swift` is **not part of the shipped app**.
It has no scene, no control, no menu item, and no shortcut, so nothing a user can do brings it on screen.

It held the full process list, machine context, disk capacity, and the evidence behind every assessment including the reasons a large healthy group was cleared.
Re-adding its `Window` scene to `VitalsScenes` is the whole of what shipping it again would take.

### The dormant process panel

`Sources/VitalsUI/Dashboard/ProcessPanel.swift` - "What's using this Mac" - **is no longer on the dashboard**.
Its only remaining caller is `DiagnosticsView`, which is itself dormant, so nothing in the shipped app constructs it.
It still carries the suspicion banner, the roll-up of helper processes, and the in-product unit explanation; it stays in `Dashboard/` because that is where it belongs if it returns.

The suspicion engine underneath both is untouched and still fully tested - see [SUSPICION.md](SUSPICION.md).

It is no longer evaluated on ordinary samples, because nothing can display the result.
`ProcessAnalysis.participatesInSampling` is the single switch: while it is false, a pass skips process enumeration, grouping, history recording, and the S1-S4 evaluation entirely, and uptime is read straight from the monotonic clock instead of from the process reading.
That is what brought idle CPU under its budget - the dormant work was roughly 25x the cost of everything the dashboard actually displays; see [PERFORMANCE.md](PERFORMANCE.md).
Turning it back on restores the full pass, and `DormantProcessSamplingTests` proves both directions: an ordinary sample enumerates nothing, and the preserved implementation still groups a real machine when reconnected.
`vitals-probe processes` and `vitals-probe watch` are the reconnected callers: they pass the flag explicitly so the tool this project uses to check a sampler against reality keeps reading a real machine, while `sample-cost` and the app itself stay on the dormant default.

Where the rest of `docs/` describes "the diagnostics window" or the process panel, read it as a description of these dormant surfaces rather than of current product behaviour.
`VitalsScenesTests` fails if either is wired back into the dashboard or the scene graph without that being a deliberate decision.

## Storage boundaries

| Data | Lives in | Lifetime |
|---|---|---|
| Provider credentials | never touched | - |
| Last-good metric values | memory | process lifetime |
| Process names, PIDs, and group history | memory | bounded window, dropped on quit |
| Preferences | `UserDefaults` | until changed |
| Diagnostic log | `os_log` | system-managed |
| Metric history | nowhere | - |

See [PRIVACY.md](PRIVACY.md) for what that means in practice.
