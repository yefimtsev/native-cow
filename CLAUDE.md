# NativeCow

Native macOS menu bar app (SwiftUI `MenuBarExtra`) that replaces the official Cloudflare WARP GUI.
The tunnel itself stays with Cloudflare: the Rust daemon and the Swift Packet Tunnel extension.
NativeCow only talks to the daemon through `warp-cli`.

## Facts about the client (WARP 2026.8.2115.0)

- Official GUI: Flutter/Dart (`shared_client` package), `tray_manager` for the tray, web views for login.
- `warp-cli`: `/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli`. Every command takes `-j` for JSON.
- Live status: `warp-cli -l -j status` streams one JSON line per change, e.g. `{"status":"Connected","reason":"NetworkHealthy"}`. No polling needed.
- `reason` is a bare name or a name with a payload: switching off gives `{"SettingsChanged":{"current":{…},"previous":{…}}}`, 7.9 KB, still on one line.
- Without `-l`, `-j` output is pretty-printed over several lines.
- A failed command exits 1 and prints `{"code":"WarpNotConnected","error":"WARP is not connected."}` on stderr. `tunnel stats` does this while disconnected.
- `always_on` in `settings list` is the position of the switch (source `user_set`), not an organization policy.
- Control: `connect`, `disconnect`, `mode <warp|doh|warp+doh|dot|warp+dot|proxy|tunnel_only>`, `vnet`, `override local-network`.
- Info: `-j tunnel stats` (protocol, endpoint, latency, loss, bytes), `-j registration show` (account type `team` or consumer, organization), `-j settings list` (35 keys).
- An organization can lock the switch: read `switch_locked` and `allow_mode_switch` before showing a control.
- Consumer-only commands (trusted Wi-Fi, families, tunnel protocol) do not apply to `team` accounts.
- First registration and Access re-auth need the browser flow; `warp-cli` does not cover them.
- `override unlock <CODE>` takes the code only as an argument, so the app does not offer it: arguments show up in `ps`.
- While an admin override runs, `override show` gives `{"set": true, "ends_in_secs": N}` and `settings list` reports `switch_locked: false`. When it ends, `switch_locked` is `true` again. In the one end recorded the tunnel was off, the lock brought it up, and statuses followed; with the tunnel already up, do not count on a status.
- The status stream also carries objects with no `status` key when settings change. The parser skips them.

## Build

A Swift package, no Xcode project. Commands are in [README.md](README.md).
`swift build` stamps the binary with the deployment target as its SDK (26.0) instead of the installed SDK (`xcrun vtool -show-build`).
`Scripts/bundle.sh` restamps it; run the app through that script, not the bare binary.

SwiftFormat and SwiftLint are pinned in `mise.toml` and run by the pre-commit hook and the hooks in `.claude/`.
Before a commit: `mise exec -- swiftformat .` and `mise exec -- swiftlint lint --strict`.

## Process rules

- `ChildProcess` is the only place that creates a `Process`.
- Read pipes with `readabilityHandler`, never `FileHandle.bytes`: all `bytes` reads in a process queue behind one another, so the long-lived status stream would stall every command.
- Live dependencies (`.live`) are created in `NativeCowApp` only.

## Constraints

- Not sandboxed: it spawns a binary inside another app bundle. No Mac App Store.
- Minimum macOS 26.
- No Cloudflare logo or "WARP" in the app name or icon; describe compatibility in text only.
- `warp-cli` JSON is not a public contract. Parse it in one place, test against recorded fixtures, survive unknown fields and values.
