# The suspicion model, and what it does not mean

Computer Vitals will sometimes name a process group as a likely reason the Mac feels slow.
This is the only feature in the product that makes a claim, so this document states exactly
what the claim is, what evidence it requires, and where it is silent.

## What the labels mean

**Strong suspicion** - over a complete five-minute observation window, two or more
independent signals fired, and the machine is *currently* measurably degraded.
Every firing signal is shown beside the label with the value that made it fire, and so is the
window it was measured over.

**Worth checking** - exactly one signal fired, or two fired while machine health is still
nominal.
An invitation to look, not a verdict.

**Nothing flagged** - the normal state, and what you should almost always see.

**Suppressed** - no assessment is possible right now, because a full window has not been
observed or because a sampling gap invalidated the one in progress.

## What the labels do not mean

- **Not a cause.** The product says "suspicion" and never "cause", "culprit", or "responsible
  for". This is correlation measured over a window. It can be wrong, and the evidence is shown
  precisely so you can disagree with it.
- **Not an accusation about size.** Footprint size is not an input to any signal. A virtual
  machine holding six gigabytes flat and a browser spread over twenty helpers are both doing
  their jobs, and the engine clears them by name with the reasons each signal failed.
- **Not an action.** Nothing in this product kills, suspends, renices, quits, or throttles
  anything. Activity Monitor is one click away for anyone who wants to intervene.
- **Not a complete account of the machine.** The process surface covers processes this app is
  permitted to read. System daemons owned by other users are excluded - see
  [ARCHITECTURE.md](ARCHITECTURE.md#what-is-deliberately-not-measured). A machine can be
  degraded by something the app cannot see, and in that case it flags nothing, because a
  degraded machine is not itself evidence against any particular process.

## The four signals

Each is evaluated over a rolling window of 150 samples at 2-second intervals, on the summed
values of a process **group** rather than per PID.
A signal either fires for the whole window or does not fire; there is no partial credit.

### S1 · Sustained CPU

Fires when group CPU is at or above **80% of one core** in at least **80% of the window's
samples**.

Deliberately not enough on its own: a spike, a compile that finishes, or a burst during app
launch cannot reach 80% of the window.

### S2 · Growth under pressure

Fires when group footprint grows by at least **25% and 500 MB** across the window, **and** in
the same window either memory pressure worsens a level or swap used grows by at least
**250 MB**.

Growth alone does not fire. A cache filling up on a machine with headroom is normal behaviour,
not a symptom. Both growth bars must be cleared: 400 MB is below the absolute bar however
large the percentage, and a 10% move is below the fraction bar however many megabytes it is.

### S3 · Onset correlation

Fires when the group crossed its activity threshold within **60 seconds** of machine health
degrading - CPU busy crossing 70%, pressure leaving nominal, or swap beginning to grow.

Onset is a *transition*, not merely a true value. A group that was already busy when the
window opened has no onset inside it, which is exactly what stops a long-running virtual
machine being blamed for a later slowdown.

### S4 · Multiple symptoms

Fires when the group is simultaneously among the **top 3 by CPU** and the **top 3 by footprint
growth**, or when its own footprint growth accounts for more than **40% of the window's swap
growth**.

Both rankings require material activity before a position counts: at least 50% of one core to
be eligible for the CPU ranking, and at least 250 MB of window growth for the growth ranking.
Without those floors, "top 3" is satisfied by the three least idle groups on a completely calm
machine - measured against a live seven-minute run on a healthy Mac, the unfloored version
produced 63 spurious "worth checking" labels during ordinary web browsing.

The swap attribution is floored on both sides for the same reason: the machine must have
swapped at least **250 MB** across the window, and the group must have grown at least
**250 MB** of its own.
Without the machine-side floor, four megabytes of ordinary swap noise is a denominator that
any wandering group clears, so every group that moved more than 1.6 MB fires at once - and
the evidence line reads "accounts for 1250% of the 4 MB of swap growth in this window".
A ratio between two immaterial numbers is not evidence.

The swap attribution is honest about what it is: a comparison of two measured numbers, the
group's own footprint growth against the machine's swap growth. It is not a claim that the
kernel swapped this group's pages.
When the group grew by more than the machine swapped, the evidence says so in those terms
rather than reporting a percentage above one hundred.

## Earning a label

| Level | Requires |
|---|---|
| Strong suspicion | ≥2 signals, complete window, **and** machine currently degraded |
| Worth checking | exactly 1 signal, or ≥2 signals with machine health nominal |
| Nothing flagged | 0 signals over a complete window |
| Suppressed | no complete window available |

"Machine currently degraded" means the latest sample shows CPU busy at or above 70%, memory
pressure off nominal, or swap growing over the recent tail.

## The ways history lies, and what is done about them

- **PID reuse.** macOS reuses PIDs. Identity is the pair `(pid, start time)`, so a new process
  inheriting a dead PID starts an empty series rather than adopting one.
- **Process exit.** A group that disappears has its series dropped immediately, so it cannot
  resurrect when a same-named process appears later.
- **Wholesale membership replacement.** If a group's name persists but every process behind it
  is new, the series resets - the group-level equivalent of PID reuse. Partial churn does
  *not* reset it, or opening one browser tab would erase five minutes of observation.
- **Sampling gaps.** Timers stop when the window is hidden or occluded, so history
  legitimately has holes. Any gap longer than **20 seconds** marks the window incomplete and
  suppresses every label until a full window has been rebuilt. Starved sampling - full
  coverage but far too few samples - counts as incomplete too.
- **Membership growth.** Helper count travels with every sample and signals are computed on
  summed group values, so a group that grows from six helpers to forty registers that growth
  even when every individual member stays small.

History is bounded to 150 samples per group, held in memory only, and never written to disk.

## How this is verified

Every threshold is asserted at its exact boundary - 80% of the window fires and 79% does not,
60 seconds of separation fires and 62 does not - by replaying recorded sample series through a
synthetic clock, so windows and gaps are exact rather than approximate.

The real acceptance gate is the false-positive corpus in
`Tests/VitalsCoreTests/SuspicionFalsePositiveTests.swift`.
Each scenario is an ordinary shape of workload on a healthy machine, and every one must
produce **no strong label**:

- a virtual machine holding 6 GB flat, including while the machine is degraded for an
  unrelated reason
- a browser spread over twenty helpers, both steady and growing
- a compile burst that finishes
- an application launch spike
- a sustained high-CPU render
- a degraded machine with no visible candidate
- rising memory pressure around a large flat group

A corpus alone would be satisfied by a model that never speaks, so the same suite also asserts
that a genuine runaway *is* labelled, with the larger virtual machine sitting right beside it
and still cleared.

Alongside the deterministic tests, `vitals-probe watch` runs the real engine against the real
machine and reports every label it produces.
The probe opts into process sampling explicitly, so it still observes the engine even though
the shipped app's ticks no longer evaluate it - see [ARCHITECTURE.md](ARCHITECTURE.md#dormant-surfaces).
See [PERFORMANCE.md](PERFORMANCE.md#suspicion-model-observation) for the recorded runs.

## If you think a label is wrong

**The current app shows no labels at all**, so in this version the question cannot arise in
front of a reader.
Both surfaces that displayed them - the dashboard's suspicion banner inside `ProcessPanel`, and
the full evidence list in `DiagnosticsView` - are dormant. See
[ARCHITECTURE.md](ARCHITECTURE.md#dormant-surfaces).

The engine itself is unchanged, but it is no longer evaluated on ordinary samples: with no
surface to read a verdict, a shipped tick skips group history and S1-S4 entirely.
It is preserved and still exercised - by the false-positive corpus, and by `vitals-probe watch`,
which reconnects process sampling explicitly so a live run still measures the real engine
against the real machine.
Every label still carries
its firing signals with measured values and its observation window, and `SuspicionReport` still
records the largest groups that were considered and cleared with the reason each signal failed.
That is asserted by the false-positive corpus in `SuspicionLevelTests`, so the model's reasoning
stays verifiable in the test suite even while it has nowhere to show it.

If the surfaces return, this is the contract they must keep.
