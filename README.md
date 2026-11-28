# NativeCow

A native macOS menu bar client for the Cloudflare WARP daemon (formerly `native-coc` — **C**lient **o**ver **C**LI).
It drives the daemon through `warp-cli`, so the official GUI can stay closed.
Unofficial; not affiliated with or endorsed by Cloudflare, Inc.

Status: the popover from [docs/ui.md](docs/ui.md) (Variant B) shows live status and switches the tunnel on and off.
Not built yet: notifications, Copy Diagnostics, the local-network override.
Only two states were recorded from a live daemon, connected and switched off. The others are built from reason names found in the `warp-cli` binary.

## Build

A Swift package with no Xcode project. Built and tested with Swift 6.4 (Xcode 27.2).

```sh
swift test                    # rules, store and parser against recorded fixtures; the process runner against /bin/sh
open "$(Scripts/bundle.sh)"   # builds .build/NativeCow.app and launches it
```

`swift build` alone produces a bare executable. It runs, but Launch at Login needs an app bundle, so use the script.

`LIVE=1 swift test --filter LiveDaemon` asks the daemon on this Mac instead of the fixtures. It only reads, so it is safe on a working tunnel.

To see the UI without launching it, `RENDER_DIR=/tmp/cow swift test --filter Render` writes a PNG of every popover state, the menu bar icons and the settings pane, in dark and light.
For live previews, open `Package.swift` in Xcode.

## Format and lint

SwiftFormat and SwiftLint are pinned in `mise.toml`; `.swiftformat` and `.swiftlint.yml` hold the rules.

```sh
mise install                                       # once: installs the pinned versions
ln -s ../../Scripts/pre-commit.sh .git/hooks/pre-commit   # once per clone
mise exec -- swiftformat .                         # format everything
mise exec -- swiftlint lint --strict               # lint everything
```

The pre-commit hook runs for any commit that touches `Package.swift`, `Sources` or `Tests`.
It formats the staged Swift files, refuses the commit on any lint finding, then runs the tests.
The tests read the working tree, so the hook also refuses when those paths hold anything that is not staged.
There is no CI, so the hook is the only gate.

## Layout

`Sources/NativeCowKit` holds everything; `Sources/NativeCow` is three lines that start the app.

- `Daemon`: everything about `warp-cli`. `ChildProcess` is the only code that spawns a process, `WarpClient` owns the command lines, `WarpParser` is the only file that reads the JSON, `WarpModels` are the values they produce.
- `System`: the rest of macOS. `OfficialApp` is the official client the sign-in flow needs, `LoginItem` is launch at login, `Preferences` names the app's own settings.
- `State`: `WarpState` holds the rules that turn daemon facts into what is on screen, `WarpStore` follows the status stream and performs actions.
- `UI`: the popover, the settings pane and the menu bar icon.
- `App`: the scenes, and the one place that wires the real daemon, official app and login item into the store and the views.

`WarpClient`, `OfficialApp` and `LoginItem` are values of closures, so tests drive the store with a scripted daemon and previews run without one.
Dependencies point one way: `UI` reads `State`, `State` calls `Daemon` and `System`, and nothing below `App` creates a live dependency.

Outside the sources:

- `NativeCow.xcconfig`: bundle id and version. SwiftPM does not read it; `Scripts/bundle.sh` writes the app's `Info.plist` from it.
- `Tests/NativeCowKitTests/Fixtures`: `warp-cli` output recorded from WARP 2026.8.2115.0, with names, IDs, keys and addresses replaced.
