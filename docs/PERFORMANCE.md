# Performance

Every budget, the command that measures it, and the measured result.
Nothing here is an estimate.

## Machine

| | |
|---|---|
| Model | Apple M4 Pro, 10 performance + 4 efficiency cores |
| Memory | 24 GB |
| macOS | 15.1 |
| Toolchain | Xcode 16.0, Swift 6.0 |
| Build | release (`swift build -c release`) |
| Measured | 2026-07-25; sampling cost and idle CPU re-measured 2026-07-28 |
| Machine state | ordinary working load - browser, editors, a virtual machine, ~615 processes |

Everything except wall-clock launch time is measured with the app's own native samplers via
`vitals-probe`, so what is measured is what the product reports. Launch time is reported by the
app about itself, from the kernel's record of its own start.

Re-measure everything with:

```bash
./Scripts/measure-performance.sh
```

## Results

| Budget | Target | Measured | |
|---|---|---|---|
| Launch to first paint | < 400 ms cold | **310 ms** cold, **170-251 ms** warm | pass |
| Idle footprint, window open | < 60 MB | **48 MB** | pass |
| Idle CPU, window visible | < 1% of a core | **0.65%** of one core | pass |
| Idle CPU, nobody looking | zero | **0.00%** of one core | pass |
| Native sampling cost | cheap enough to be free | **0.089 ms** mean, no process enumeration | pass |
| Sampling duty cycle | - | **0.0045%** of a 2 s interval | pass |
| Quota refresh | bounded, never blocking | **0.9-1.5 s** live, 4 s hard timeout | pass |
| Bundle size | small | **3.0 MB**, Apple frameworks only | pass |
| False strong-suspicion labels, healthy machine | zero | **zero** over a 7-minute live run | pass - dormant, see below |

## Launch to first paint

```bash
open -F -W --env CV_LAUNCH_METRIC=1 --env CV_EXIT_AFTER_FIRST_PAINT=1 'dist/Computer Vitals.app'
log show --last 60s --predicate 'subsystem == "dev.josephchen.ComputerVitals"' --style compact
```

```
launch-to-first-paint: 309.8 ms     # first run of a freshly built binary
launch-to-first-paint: 251.2 ms
launch-to-first-paint: 169.7 ms
```

The predicate must be scoped to the app's own process. `log show`'s own argument list contains
the search string, so an unscoped `eventMessage CONTAINS` match also matches the query itself and
reports that line instead of the measurement.

The interval is measured inside the process: the start instant comes from the kernel's record of
when this process began and the end instant is the first frame, so nothing but the app is being
timed. An external harness would have to spawn something on both sides of a measurement only a
couple of hundred milliseconds long.

The first run of a freshly built binary is always slowest - nothing is warm yet.

## Idle cost

```bash
open -F 'dist/Computer Vitals.app'
sleep 25                                   # settle, so this is steady state and not launch
vitals-probe process-cost --pid <pid> --seconds 60
```

```
footprint      48 MB
cpu            0.65% of one core
```

### The CPU budget is met, and what changed

The target was under 1% of a core. The measured figure is **0.65% of one core**, which is
**0.046% of this 14-core machine**.

This budget was previously recorded as a miss at around 1.7% of a core. It was not met by
relaxing the target or by lengthening the sampling interval, which would have changed what the
suspicion model means. It was met because the work behind the dormant surfaces was disconnected
from the tick: with the process panel and diagnostics window retired, nothing renders process
groups or verdicts, so enumerating every process, grouping it, recording its history, and
evaluating S1-S4 no longer runs on the timer. `ProcessAnalysis.participatesInSampling` is the
single switch, and the implementation and its tests are preserved for a possible return.

What remains is the machine-health sampling the dashboard actually shows, plus SwiftUI redrawing
the window every two seconds.

Three real optimisations were made earlier, and each is worth keeping regardless:

1. **The evaluator no longer formats throwaway strings.** It was building a human-readable
   explanation for every signal that did not fire, for every group, on every tick - about 1,200
   discarded strings per second. Explanations are now built only for the few groups whose reasons
   are actually displayed.
2. **Each group's history window is walked once per pass**, as a slice, instead of being filtered
   into a fresh array three times.
3. **The sorted process list is cached per sample** instead of re-sorting several hundred groups
   on every layout pass. That presentation path is dormant in the current app but retained for a
   possible return. The quota, system, and assessment modules are also published separately, so a
   system tick does not invalidate the quota column - the largest shipped subtree, which changes
   once every five minutes.

Together these cut the test suite's runtime by more than half, which is independent confirmation
they were real. On their own they did not bring idle CPU under 1%; disconnecting the dormant
process work did.

The sampling interval was deliberately left alone throughout. The suspicion model is defined as
150 samples over five minutes, so lengthening the interval would change what the model means -
a product decision, not an optimisation.

### Zero when nobody is looking

```bash
osascript -e 'tell application "System Events" to set visible of application process "Computer Vitals" to false'
vitals-probe process-cost --pid <pid> --seconds 30
```

```
cpu            0.00% of one core over 30.0 s
```

Sampling stops when the window is closed, minimised, fully occluded, or the app is hidden. It
resumes when the window is genuinely visible again.

The per-process deltas are dropped on resume, because group identity cannot survive a gap. The
machine-wide CPU and network baselines are kept and their gap is *measured* instead
(`SystemSampler.spansAMeasurableGap`, bounded at 60s). A rate across a gap of unknown length is
not a rate, but this gap is known: a CPU percentage is a ratio of tick deltas and a throughput
divides bytes by the interval they were counted over, so both stay correct over any window, and
past the bound the reading goes back to being an absence rather than a stale claim. Discarding
the baseline instead is what left a reader who glanced at the window for less than one cadence
interval looking at "measuring… needs two samples" indefinitely: the first pass after a resume is
immediate and the second is a full interval later, so a short look only ever produced one sample.

A window on another Space also correctly reads as unobserved and costs nothing - which looks like
a stopped app when measuring from a full-screen terminal, and is the intended behaviour. What it
must never look like is a *current* dashboard: freshness is derived from the clock whenever it is
asked for rather than stored by the last pass, so a paused window names its real age and is
marked not current. Deriving it costs nothing extra - it reads the two modules, so the header
re-renders when a sample lands and never merely because time passed.

## Native sampling cost

```bash
vitals-probe sample-cost --iterations 30
```

```
processes      0
min            0.061 ms
median         0.076 ms
max            0.237 ms
mean           0.089 ms
duty cycle     0.0045% of a 2 s sampling interval
```

This is the whole shipped pass: CPU and memory, load, swap, pressure, uptime, and network
counters. `processes 0` is the disconnected enumeration, not a quiet machine - the same run
measured 615 processes on this Mac when the dormant path is reconnected. With enumeration,
per-process CPU and footprint, grouping, history, and suspicion included, the same pass measured
**2.879 ms** mean and a **0.144%** duty cycle, so the dormant work was roughly 25x the cost of
everything the dashboard actually displays.

For contrast, the shell-based approach this replaces - `top -l 2` - was measured at roughly
1,270 ms in the planning work. Reading the OS directly is about three orders of magnitude cheaper
and removes an entire category of text-parsing bugs.

## Quota refresh cost

```bash
vitals-probe quota-cost --iterations 2
```

```
run 1         1530 ms (success, both providers live)
run 2          920 ms (success, both providers live)
mean          1225 ms
```

Deliberately few iterations: the provider rate-limits, and hammering it destroys the live reading
the product exists to show. The call is bounded by a 4-second timeout, runs off the main thread,
and never blocks the window - killing the tool mid-refresh leaves every system reading live.

**Re-measured against a fully authenticated tool**, which is the case the earlier 516 ms figure
did not cover: it was taken when the Claude provider was returning an auth failure without
reaching the network. A live run reads the macOS Keychain through a `security` subprocess and
makes network calls for both providers, so the honest margin against the 4-second timeout is
roughly 3x, not the 8x the old number implied. That is still bounded and still non-blocking, but
a cold Node start on a slow network is nearer the ceiling than the previous figure suggested -
and a timeout costs a full background interval, because the attempt counts as made.

The background cadence is five minutes and manual refreshes are floored at 30 seconds, which is
what keeps the app well clear of the rate limit.
The floor is keyed on the provider scope being asked about - see
[ARCHITECTURE.md](ARCHITECTURE.md#the-one-subprocess).

## Suspicion model observation

```bash
vitals-probe watch --minutes 7
```

Runs the real engine against the real machine and reports every label it produces, with evidence.
The probe reconnects process sampling explicitly for this command, so the run still exercises the
engine that ordinary shipped ticks now skip; `sample-cost` above keeps the shipped default for the
opposite reason.

Two seven-minute runs, both under ordinary working load with a browser, editors, a virtual
machine, and a container runtime active.

| | Ticks | Complete window | Strong labels | Worth-checking labels | Groups tracked |
|---|---|---|---|---|---|
| Run 1, before the S4 magnitude floors | 200 | yes | **0** | 63 | 315 |
| Run 2, with the floors in place | 200 | yes | **0** | **0** | 317 |

Zero strong labels met the stated bar in both runs. But 63 soft labels in seven minutes of
ordinary web browsing is noise, and noise teaches a user to ignore the surface - so run 1 was
treated as a failure even though it passed the letter of the criterion.

The cause was S4's rankings having no magnitude floor: "top 3 by footprint growth" was satisfied
by the three least idle groups on a completely calm machine. Both rankings now require material
activity before a position counts - at least 50% of one core, or at least 250 MB of growth across
the window. Run 2 produced no labels of either kind.

The deterministic false-positive corpus in `SuspicionFalsePositiveTests` is the actual acceptance
gate; this live run is the check that the corpus resembles reality.

Both figures were measured while suspicion still ran on every tick. The shipped app no longer
evaluates it at all - the surfaces that displayed verdicts are dormant, so no label of any kind
can reach a user today. The corpus still runs in the test suite, so the guarantee stays honest
for whenever the surface returns, and `watch` can still reproduce the live run on demand because
it reconnects process sampling itself; it would be repeated at that point.

## Notes on measuring this yourself

- Let the app settle for 20+ seconds before measuring idle cost, or you are measuring launch.
- A 2-second CPU average is dominated by whatever happened to land in the window. Use
  `--seconds 30` or more.
- The machine's own load affects these figures. The numbers above were taken under ordinary
  working load rather than on an idle machine, because that is the condition the app runs in.
