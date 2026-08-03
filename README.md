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

The window is these two columns and nothing else: quota on the left, machine on the right.

## What it will not do

- Show a process list, name a process, or accuse one of anything. The suspicion engine and its
  surfaces are dormant and unreachable in this version - see
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#dormant-surfaces) and
  [docs/SUSPICION.md](docs/SUSPICION.md) for what that engine does and what its labels never
  meant.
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

The quota column needs the `quota-axi` tool installed. It is found at its usual install
locations - an npm prefix under your home directory, Homebrew, `/usr/local/bin` - as well as on
`PATH`, so it works the same launched from Finder as from a shell. Without the tool, the column
shows a one-line hint and every system reading keeps working.

Three things about installing it are worth knowing, because each fails quietly:

```bash
npm install -g quota-axi     # run this under Node 22.19 or newer
quota-axi --allow-keychain-prompt   # once, on macOS; approve with "Always Allow"
```

- **Install it under a current Node.** `quota-axi` declares `engines: >=22.19`, and npm's own
  launcher resolves `node` from `PATH`. Under an older Node, npm silently resolves *backwards* to
  an old release of the tool rather than reporting a problem.
- **Check where it landed.** If npm's prefix is a version manager's directory (nvm, asdf), the
  binary is somewhere this app does not search. `/opt/homebrew/bin`, `/usr/local/bin`,
  `~/.npm-global/bin`, and `~/.local/bin` are all searched; a version manager's prefix is not.
- **Grant Keychain access once, on macOS.** Claude Code stores its credential in the Keychain, and
  the tool will not read it without a one-time grant. This app never triggers that prompt itself -
  by design, so no password dialog can appear behind a background refresh - so the grant has to be
  given once in a terminal. Until it is, the Claude card reports that it needs it.

## Documentation

| Document | Contents |
|---|---|
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | How it is put together, which native API backs each metric, and the three unit traps that have regression tests |
| [PRIVACY.md](docs/PRIVACY.md) | What is read, what is not, and what is stored |
| [SUSPICION.md](docs/SUSPICION.md) | The assessment model, its thresholds, and what its labels do not mean |
| [BUILDING.md](docs/BUILDING.md) | Toolchain, build, the app bundle, and the probe |
| [TESTING.md](docs/TESTING.md) | What is covered, how determinism is achieved, how to verify against Activity Monitor, and how to reach each interface state |
| [PACKAGING.md](docs/PACKAGING.md) | The bundle, signing, launch behaviour, and uninstall |
| [PERFORMANCE.md](docs/PERFORMANCE.md) | Every budget, the command that measures it, and the measured result |

Contributor conventions live in [AGENTS.md](AGENTS.md).

## Design provenance

The information design was informed by a third-party dashboard screenshot, which established
that quota headroom and machine health belong in the same glance. Nothing else was taken from
it: the layout, type scale, colour system, component structure, naming, icon, and every line of
code here are original. No affiliation with that screenshot's creator is claimed or implied.
