# Packaging and launch

## What ships

One `.app` bundle containing one executable and one icon:

```
Computer Vitals.app/
  Contents/
    Info.plist
    MacOS/ComputerVitals
    Resources/AppIcon.icns
    PkgInfo
    _CodeSignature/
```

Around 3 MB, linking only Apple frameworks. There is no embedded runtime, no helper tool, no
launch agent, no login item installed by default, and no auto-update framework.

## Building it

```bash
./Scripts/build-app.sh              # release into dist/
./Scripts/build-app.sh --install    # and copy into /Applications
```

## Signing

Ad-hoc (`codesign --sign -`), verified as part of the build script.

A locally built bundle carries no `com.apple.quarantine` attribute, so Gatekeeper never gates
it. `spctl -a` reports `rejected`, which is the assessment path for *downloaded* apps and is not
a blocker for one built on the machine that runs it.

Notarisation is deliberately skipped. It exists so other people can safely open an app they
downloaded, which is not a problem a private local build has. If this were ever distributed to
someone else, notarisation and a Developer ID signature would become requirements, and that is a
separate decision.

## Why not App Sandbox

Recorded in [ARCHITECTURE.md](ARCHITECTURE.md#app-sandbox-is-deliberately-not-enabled): the
sandbox would confine the quota subprocess to this app's container, cutting it off from the
local authentication sources it reads on its own behalf and from the network it needs. What the
sandbox would have protected against is largely absent by construction.

## Info.plist decisions

| Key | Value | Why |
|---|---|---|
| `LSUIElement` | false | A regular windowed app: Dock presence and Spotlight, which is the launch experience v1 was scoped to |
| `LSMinimumSystemVersion` | 14.0 | The Observation framework and the SwiftUI scene types used here |
| `NSRequiresAquaSystemAppearance` | false | The interface is one dark industrial surface; a light titlebar above it would be the only unstyled element on screen |
| `NSQuitAlwaysKeepsWindows` | false | See below |
| `LSApplicationCategoryType` | utilities | What it is |
| `NSHighResolutionCapable` | true | Retina |

### The window-restoration decision

With Cocoa state restoration active, quitting while the window was closed makes the next launch
restore *no windows* - the app runs with nothing on screen and no obvious way to get it back.
That was reproduced during development, so restoration is off and `VitalsAppDelegate` also
guarantees a window on launch and on reopen.

Window size and position are still remembered: SwiftUI autosaves the frame separately from the
restoration system.

## Launch behaviour

| Behaviour | How |
|---|---|
| Launch | Spotlight by name, the Dock, Launchpad, or a keyboard shortcut |
| Second launch | Activates the existing window rather than starting a second copy |
| Window geometry | Restored between launches |
| Idle while hidden | All sampling suspended - see [PERFORMANCE.md](PERFORMANCE.md) |
| Updates | Rebuild and copy. No update server, no signing infrastructure |

## Uninstalling

```bash
rm -rf '/Applications/Computer Vitals.app'
defaults delete dev.josephchen.ComputerVitals
```

That is everything. The app installs no helper, writes no data files, and creates no launch
agent, so there is nothing else to remove.

## The icon

Generated from source by `Scripts/make-icon.swift` and checked in as `Resources/AppIcon.icns`,
so a clean clone builds without regenerating it. The mark is original: a pulse trace across a
dark rounded square in the product's own accent, the same glyph as the in-window wordmark. It
borrows nothing from the reference screenshot that informed the information design.

```bash
swift Scripts/make-icon.swift Resources
```
