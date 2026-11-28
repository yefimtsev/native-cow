# NativeCow

Native macOS menu bar app (SwiftUI `MenuBarExtra`) that replaces the official Cloudflare WARP GUI.
The tunnel itself stays with Cloudflare: the Rust daemon and the Swift Packet Tunnel extension.
NativeCow only talks to the daemon through `warp-cli`.

## Facts about the client (WARP 2026.8.2115.0)

- Official GUI: Flutter/Dart (`shared_client` package), `tray_manager` for the tray, web views for login.
- `warp-cli`: `/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli`. Every command takes `-j` for JSON.
- Live status: `warp-cli -l -j status` streams one JSON line per change, e.g. `{"status":"Connected","reason":"NetworkHealthy"}`. No polling needed.
- Control: `connect`, `disconnect`, `mode <warp|doh|warp+doh|dot|warp+dot|proxy|tunnel_only>`, `vnet`, `override local-network`.
- Info: `-j tunnel stats` (protocol, endpoint, latency, loss, bytes), `-j registration show` (account type `team` or consumer, organization), `-j settings list` (35 keys).
- An organization can lock the switch: read `switch_locked` and `allow_mode_switch` before showing a control.
- Consumer-only commands (trusted Wi-Fi, families, tunnel protocol) do not apply to `team` accounts.
- First registration and Access re-auth need the browser flow; `warp-cli` does not cover them.

## Constraints

- Not sandboxed: it spawns a binary inside another app bundle. No Mac App Store.
- Minimum macOS 13 (`MenuBarExtra`).
- No Cloudflare logo or "WARP" in the app name or icon; describe compatibility in text only.
- `warp-cli` JSON is not a public contract. Parse it in one place, test against recorded fixtures, survive unknown fields and values.

## Prior art

- `Egoushka/warp-swiftbar`: SwiftBar bash plugin, polls every 10 s. Closest feature set.
- Raycast `cloudflare-warp` extension: toggle, virtual network, MDM profile. No menu bar icon.
