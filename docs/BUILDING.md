# Building and running

## Requirements

- macOS 14 or later (developed and measured on macOS 15.1)
- Xcode 16 or later, for the Swift 6 toolchain and the macOS SDK
- No other toolchain, package manager, or dependency. The app links only Apple frameworks and
  has zero third-party runtime dependencies.

Confirm the toolchain:

```bash
xcode-select -p          # /Applications/Xcode.app/Contents/Developer
swift --version          # Apple Swift 6.x
```

Only the quota feature has an external dependency: the `quota-axi` command-line tool. It is
located at launch from the usual install locations as well as `PATH`, so a Finder launch finds
it too - see [ARCHITECTURE.md](ARCHITECTURE.md#the-one-subprocess). Without it the quota column
shows a one-line install hint and every system reading keeps working.

## From a clean clone

```bash
git clone <repository> computer-vitals
cd computer-vitals

swift build                     # library, app, and probe
swift test                      # the whole suite
./Scripts/build-app.sh          # release build, assembled and signed into dist/
open 'dist/Computer Vitals.app'
```

That is the whole build. There is no project file to open, no scheme to select, and no
generated code step.

## The app bundle

```bash
./Scripts/build-app.sh              # release into dist/
./Scripts/build-app.sh --debug      # faster edit-run loop
./Scripts/build-app.sh --install    # also copy into /Applications
```

The script assembles `dist/Computer Vitals.app`, copies `Resources/Info.plist` and the checked-in
icon, and ad-hoc signs the result.

Installing is a copy into `/Applications`; launching is Spotlight, the Dock, or Launchpad.
A locally built bundle carries no quarantine attribute, so Gatekeeper never gates it and
notarisation is unnecessary - it exists so *other people* can safely open a downloaded app,
which is not a problem this build has.

## The probe

`vitals-probe` links the same `VitalsCore` as the app with no UI in the way, so what it prints
is what the app would show. It is the fastest way to check a sampler.

```bash
swift run vitals-probe              # every reading, once
swift run vitals-probe system
swift run vitals-probe processes --memory
swift run vitals-probe quota
swift run vitals-probe --help
```

See [TESTING.md](TESTING.md) for its measurement and observation modes.

## The application icon

The icon is generated from source and the result is checked in, so a clean clone builds without
regenerating it. To redraw it after editing the generator:

```bash
swift Scripts/make-icon.swift Resources
```

## Development notes

- The whole package builds under Swift 6 language mode with strict concurrency. It is expected
  to stay warning-clean; a new concurrency warning is a design question, not noise to silence.
- `Sources/ComputerVitals` contains only the `@main` declaration. Everything else belongs in a
  library so it can be tested - if you find yourself adding logic to the executable target, it
  probably belongs in `VitalsUI` or `VitalsCore`.
- The file is not named `main.swift` on purpose: SwiftPM treats that name as top-level script
  code, which is incompatible with the `@main` an App requires.

## Reviewing the interface

The review pass itself - what to capture, which states to compare, and how to do it without stealing focus - is in [TESTING.md](TESTING.md#reviewing-the-interface).

Two prerequisites of `Scripts/capture-windows.swift` belong here, because they are properties of the machine rather than of the pass.
It needs Screen Recording permission for the terminal running it.
It also lists windows with `.optionAll`, because the on-screen list is scoped to the caller's Space - a window on another desktop would otherwise look as though it did not exist.

## Resetting to first-run state

```bash
pkill -f 'Computer Vitals.app/Contents/MacOS/ComputerVitals'
killall cfprefsd                        # or the delete below is cached away
defaults delete dev.josephchen.ComputerVitals
open -F 'dist/Computer Vitals.app'      # -F ignores saved window state
```
