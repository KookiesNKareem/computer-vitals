# Privacy boundaries

Computer Vitals reads this Mac and shows you the result.
Nothing leaves the machine, and nothing about the machine is written down.

## Nothing leaves this Mac

- **No telemetry, analytics, crash reporting, or remote logging.** Not opt-out - absent. There
  is no code to send anything anywhere.
- **No outbound request of its own.** The app makes none. The quota tool does its own
  networking in its own process, on its own behalf.
- **No listening socket.** There is no local server, so there is no port to bind, no origin to
  trust, and no DNS-rebinding surface. The whole category is gone with the server.
- **No account, no cloud storage, no sync.**

## No credentials, ever

- The app holds zero secrets and never prompts for a password.
- It never runs `sudo`, never installs a privileged helper, and never asks for administrator
  access. Every metric that ships was verified readable as an ordinary user first.
- The quota tool reads its own local authentication sources itself. `--allow-keychain-prompt`
  is never passed, so no Keychain dialog can appear on the app's behalf.
- `--full` is never passed, so account identity is never even requested.
- Signing in happens in the provider's own CLI. The next refresh picks it up.

## What is read about processes, and what is not

In this version, nothing: the surfaces that showed processes are dormant, so ordinary sampling
does not enumerate them at all - see [ARCHITECTURE.md](ARCHITECTURE.md#dormant-surfaces).
The bounds below are what the preserved implementation reads when it does run - under
`vitals-probe` today, and again if a surface returns.

Read:

- executable **name** (the last path component only)
- PID and start time, as the identity pair
- CPU time and physical memory footprint

Never read:

- command lines or arguments
- document names, window titles, or URLs
- environment variables
- open files, network connections, or anything about what a process is doing

The executable path is resolved in order to derive a display name and is discarded
immediately; only the derived name is retained.

## What is stored, and where

| Data | Where | How long |
|---|---|---|
| Process names, PIDs, group history | memory only | bounded window, discarded on quit - not collected at all while the process surfaces are dormant |
| Last-good metric and quota values | memory only | process lifetime |
| Preferences (enabled providers, grouping, sort order) | `UserDefaults` | until changed |
| Diagnostic messages | `os_log` | system-managed |
| Metric history, process history, quota history | **nowhere** | - |

No database ships. No log file of ours is created. Nothing about processes, quota, or machine
health is written to disk at any point, so there is nothing to leak, rotate, or migrate.

Preferences are inspectable, and contain no secrets:

```
defaults read dev.josephchen.ComputerVitals
```

## No thermal data of any kind

Die temperature, fan speed, and thermal pressure are not collected.
This is a decision, not a limitation: there is no thermal sampler, no thermal field in the data
model, no thermal row in any window, no thermal setting, and no thermal test.

Nothing in the app calls `powermetrics`, `pmset -g therm`, `ProcessInfo.thermalState`, a
third-party sensor tool, or the battery service's temperature key - which is read past
deliberately while reading charge, state, cycle count, and health from the same dictionary.

## The app never acts on the machine

It is read-only instrumentation. No process is killed, suspended, reniced, quit, or throttled.
No disk is ejected, no setting is changed, no provider account is modified.

## Rendering cannot be an injection sink

Process names and tool messages are rendered through SwiftUI `Text`, which draws strings as
text by construction. There is no HTML interpreter, no template engine, and no web view in the
app, so there is nowhere for a hostile process name to become anything other than text.

## What is in this repository

No secrets, no credentials, no captured process data, and no real quota output.

The quota test fixtures use representative tool payload shapes - real field names, nesting,
both `resetsAt` formats, and optional `credits` - with entirely synthetic values.
Those shapes are what the parser tests need pinned; the readings are private, so they are not
committed.
