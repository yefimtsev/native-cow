# NativeCow

A native macOS menu bar client for the Cloudflare WARP daemon (formerly `native-coc` — **C**lient **o**ver **C**LI).
It drives the daemon through `warp-cli`, so the official GUI can stay closed.
Unofficial; not affiliated with or endorsed by Cloudflare, Inc.

## What it does

- Shows the tunnel's status in the menu bar and switches it on and off.
- Shows the colo, latency and protocol while connected, with endpoint, packet loss and traffic one click away.
- Changes the mode when the organization allows it, and the virtual network when there is more than one.
- Keeps the switch disabled while the organization locks it, and shows a running override with the time it has left.
- Opens the browser sign-in when the Access session has expired.
- Launches at login.

Not built: notifications, Copy Diagnostics, the local-network override, a custom path to `warp-cli`.

## What has been checked

Reads are tested against fixtures recorded from WARP 2026.8.2115.0 and against a live daemon.
Commands that change the tunnel are tested against a scripted daemon.
They were also run once against a real daemon through the app's store: connect, disconnect, a virtual network change, and a mode change the organization refused.
Recorded live: connected, switched off, switch locked by the organization, and an admin override from start to end.
Sign-in required and paused are built from reason names found in the `warp-cli` binary.
Launch at login registers with the ad-hoc signature and stays registered when the bundle is rebuilt at the same path.

## Requirements

- macOS 26 or later. It has only been run on macOS 27.
- Cloudflare WARP installed in `/Applications`. NativeCow uses its daemon and its `warp-cli`.
- The official app for the first registration and for signing in again: `warp-cli` can do neither.
- Swift 6.4 (Xcode 27.2) to build.

## Build and run

```sh
open "$(Scripts/bundle.sh)"   # builds .build/NativeCow.app and launches it
swift test
mise run install              # release build into /Applications, where Launch at Login points; restarts the app
mise run release              # Developer ID signature, notarized and stapled: .build/NativeCow.zip
```

`release` needs the Developer ID certificate in the keychain and, once per Mac, a notary profile.
`xcrun notarytool store-credentials notary --apple-id <Apple ID> --team-id <Team ID>` creates it and asks for an app-specific password.

Run the app through the script, not the bare binary.
`swift build` stamps the executable with the deployment target as its SDK version instead of the SDK it was built with, and AppKit picks its behaviour by that number.
The script restamps it and wraps it in an app bundle, which Launch at Login also needs.

`LIVE=1 swift test --filter LiveDaemon` reads from the daemon on this Mac instead of the fixtures. It changes nothing.
`RENDER_DIR=/tmp/cow swift test --filter Render` writes a PNG of every popover state, the menu bar icons and the settings pane, dark and light.

## Format and lint

SwiftFormat and SwiftLint are pinned in `mise.toml`.

```sh
mise trust && mise run setup   # once per clone: the pinned tools and the pre-commit hook
```

The hook formats the staged Swift files, lints the tree with `--strict` and runs the tests.
The checks read the working tree, so it refuses a commit while `Package.swift`, `Sources`, `Tests` or the lint configs hold anything that is not staged.
CI (`.github/workflows/ci.yml`) runs the same checks on every push to `master` and every pull request, for commits that never ran the hook: rebases, `--no-verify`, edits on GitHub.
It also runs SwiftLint's analyzer rules, which find unused imports and declarations and need a full build log.
Compiler warnings are errors in every target, so they stop both gates like a lint warning does.

## Layout

Everything is in `Sources/NativeCowKit`; `Sources/NativeCow` only starts the app.

- `Daemon`: `warp-cli`. The one place that spawns a process, the command lines, the JSON parser.
- `System`: the official app, the login item, the app's own settings.
- `State`: the rules for what is on screen, and the store that follows the daemon.
- `UI`: the popover, the settings pane, the menu bar icon.
- `App`: the scenes and the wiring.

`UI` reads `State`; `State` calls `Daemon` and `System`.
Real dependencies are created in `App` only. Tests and previews pass their own.

`NativeCow.xcconfig` holds the bundle id and the version; `Scripts/bundle.sh` writes `Info.plist` from it.
The fixtures in `Tests/NativeCowKitTests/Fixtures` are real `warp-cli` output with names, IDs, keys and addresses replaced.

## License

MIT, see [LICENSE](LICENSE).
