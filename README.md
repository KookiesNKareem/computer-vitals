# Computer Vitals

A small native macOS app that answers one question: **can I keep working right now, and on
what?**

Model quota headroom sits next to machine health in one window. It opens from Spotlight or the
Dock like any other Mac utility - no browser, no tab, no local server, no helper process, and no
administrator access.

## What it shows

**Model quota** - Claude and Codex, every window the tool reports: session caps, weekly caps,
per-model caps, and credit balances. Each one shows the percentage remaining and a plain-English
countdown, because "29% left" is not a decision without "resets in 1d 14h".

**System health** - CPU with load average, memory with pressure and swap, battery with cycle
count and health, and network throughput on the primary interface.

**What's using this Mac** - process groups sorted by CPU or by memory, with helper processes
rolled up so a browser's real total is visible rather than spread across twenty invisible rows.
Growth markers, physical memory footprint, and the units explained in the product.

**Diagnostics** (Cmd-D) - the full process list, machine context, disk capacity, the evidence
behind every assessment, and an explicit account of what the app deliberately does not measure.

## What it will not do

- Claim a process is the cause of anything. It says "suspicion", shows its evidence, and lets
  you disagree - see [docs/SUSPICION.md](docs/SUSPICION.md).
- Suspect a process for being large. A virtual machine holding six gigabytes steadily is doing
  its job, and the app clears it by name with reasons.
- Kill, suspend, renice, quit, or throttle anything. It is read-only instrumentation.
- Collect any thermal reading - no temperature, no fan speed, no thermal pressure, anywhere.
- Send anything anywhere. No telemetry, no analytics, no crash reporting, no account, no
  listening socket - see [docs/PRIVACY.md](docs/PRIVACY.md).
- Ask for a password, handle a credential, or run `sudo`.

## Quick start

```bash
swift build
swift test
./Scripts/build-app.sh
open 'dist/Computer Vitals.app'
```

Requires macOS 14+ and Xcode 16+. There is nothing else to install: the app links only Apple
frameworks and has zero third-party runtime dependencies.

The quota column needs the `quota-axi` tool on `PATH`. Without it, the column shows a one-line
hint and every system reading keeps working.

## Documentation

| Document | Contents |
|---|---|
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | How it is put together, which native API backs each metric, and the three unit traps that have regression tests |
| [PRIVACY.md](docs/PRIVACY.md) | What is read, what is not, and what is stored |
| [SUSPICION.md](docs/SUSPICION.md) | The assessment model, its thresholds, and what its labels do not mean |
| [BUILDING.md](docs/BUILDING.md) | Toolchain, build, probe, and how to reach each interface state |
| [TESTING.md](docs/TESTING.md) | What is covered, how determinism is achieved, and how to verify against Activity Monitor |
| [PACKAGING.md](docs/PACKAGING.md) | The bundle, signing, launch behaviour, and uninstall |
| [PERFORMANCE.md](docs/PERFORMANCE.md) | Every budget, the command that measures it, and the measured result |

Contributor conventions live in [AGENTS.md](AGENTS.md).

## Design provenance

The information design was informed by a third-party dashboard screenshot, which established
that quota headroom and machine health belong in the same glance. Nothing else was taken from
it: the layout, type scale, colour system, component structure, naming, icon, and every line of
code here are original. No affiliation with that screenshot's creator is claimed or implied.
