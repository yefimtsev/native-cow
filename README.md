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
swift test                    # parser and state rules, against recorded fixtures
open "$(Scripts/bundle.sh)"   # builds .build/NativeCow.app and launches it
```

`swift build` alone produces a bare executable. It runs, but Launch at Login needs an app bundle, so use the script.

To see the UI without launching it, `RENDER_DIR=/tmp/cow swift test --filter Render` writes a PNG of every popover state, the menu bar icons and the settings pane, in dark and light.
For live previews, open `Package.swift` in Xcode.

## Layout

`Sources/NativeCowKit` holds everything; `Sources/NativeCow` is three lines that start the app.

- `Daemon`: the way out of the process. `WarpCLI` runs `warp-cli`, `WarpParser` is the only file that reads its JSON, `OfficialApp` is the official client the sign-in flow needs.
- `State`: `WarpState` holds the rules that turn daemon facts into what is on screen, `WarpStore` follows the status stream and performs actions.
- `UI`: the popover, the settings pane and the menu bar icon.
- `App`: the scenes.

`WarpCLI` and `OfficialApp` are values of closures, so tests drive the store with a scripted daemon and previews run without one.

Outside the sources:

- `NativeCow.xcconfig`: bundle id and version. SwiftPM does not read it; `Scripts/bundle.sh` writes the app's `Info.plist` from it.
- `Tests/NativeCowKitTests/Fixtures`: `warp-cli` output recorded from WARP 2026.8.2115.0, with names, IDs, keys and addresses replaced.
