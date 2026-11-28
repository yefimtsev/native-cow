# NativeCow — UI Specification

Native macOS menu bar client (`MenuBarExtra`, macOS 13+) for the Cloudflare WARP daemon.
Daemon facts, `warp-cli` commands and legal/branding constraints live in [CLAUDE.md](../CLAUDE.md) and are not repeated here.

## 1. Design Decisions

- **Target account:** Zero Trust (`team`). Consumer-only controls (trusted Wi-Fi, families, tunnel protocol selector) are omitted.
- **Primary layout:** **Control Center popover** (`MenuBarExtra` with `.window` style, ~300 pt wide).
- **Decoupled view layer:** Connection state, org policy, telemetry, and auth flow live in an observable store independent of SwiftUI views. This lets us preview alternative layouts (strict `.menu` or minimal popover + Inspector window) against the same state before locking implementation.
- **Menu bar icon:** Monochrome template cow glyph only — no text suffix (no colo/latency text in the menu bar). A small colored attention dot is allowed exclusively for actionable failure states (re-auth required, daemon down).
- **Dynamic Zero Trust clutter control:** Controls that do not apply to the active profile are hidden, not disabled. Mode picker shows only if `allow_mode_switch == true`; Virtual Network (`vnet`) shows only if >1 network exists; `Local Network Override` stays out of the main popover (lives in Settings).
- **Notifications:** Native macOS notifications enabled by default for high-signal disruptions (Access session expired, daemon stopped unexpectedly), configurable in Settings.

---

## 2. Menu Bar Icon

Original monochrome template glyph (minimalist cow silhouette, 18×18 pt). Never uses Cloudflare branding or "WARP" iconography.

| State | Glyph | Attention dot |
|---|---|---|
| **Connected** | Solid template (100% opacity) | None |
| **Connecting** | Dashed / subtle pulse (static half-opacity when Reduce Motion is on) | None |
| **Disconnected** | Dimmed template (~38% opacity) | None |
| **Daemon not running** | Dimmed + diagonal slash | Red dot |
| **Switch locked (`switch_locked: true`)** | Solid template (same as Connected; lock shown in popover) | None |
| **Re-auth required** | Dimmed template (~65% opacity) | Amber dot |
| **Org auto-reconnect pending** | Dimmed template (~55% opacity) | Subtle info dot |

---

## 3. Popover Layout (`.window`, ~300 pt)

```text
┌────────────────────────────────────┐
│ ● Connected                [ ━━● ] │  ← Status badge + label + org subtitle; native Toggle
│   acme · Zero Trust                │
├────────────────────────────────────┤
│ [ Contextual Banner — if needed ]  │  ← Rendered ONLY in non-normal states (max 1 at a time)
├────────────────────────────────────┤
│ KBP · 11 ms        MASQUE · PQ ▾   │  ← Connected only; click expands inline details
├────────────────────────────────────┤
│ Mode              [ WARP+DoH ⌄ ]   │  ← Shown ONLY when allow_mode_switch == true
│ Virtual Network   [ default  ⌄ ]   │  ← Shown ONLY when >1 vnet exists
├────────────────────────────────────┤
│ Settings…                       ⌘, │  ← Menu-style rows, highlighted under the pointer
│ Quit NativeCow                  ⌘Q │
└────────────────────────────────────┘
```

### Section Rules

1. **Header row (always visible):**
   - Left: status badge (the glyph on a semantic colour), concise state title, muted `<organization> · Zero Trust` subtitle.
   - Right: native macOS `Toggle`. When `switch_locked == true` and connected or connecting, toggle stays **ON** and disabled. When daemon is down, toggle stays **OFF** and disabled. Until the first status has arrived the toggle is disabled. Turning off also waits until `settings list` has reported `switch_locked: false` or an override is running: a reply without the key does not count as permission.
2. **Contextual banner (conditional, at most one shown):**
   If multiple conditions apply simultaneously, highest priority wins:
   1. **Daemon not running / `warp-cli` missing** (destructive tint) — `Retry` + `Open Cloudflare WARP`.
   2. **Re-auth required** (warning tint) — `Sign In…` primary button.
   3. **An override running** (neutral tint, open lock) in any phase below the two above: the remaining time. Otherwise, while connected, **switch locked by org** (lock glyph) — `Open Cloudflare WARP`, where the override code is entered. NativeCow does not take the code itself: `warp-cli override unlock <CODE>` accepts it only as an argument, and arguments are visible to every local user in the process list.
   4. **Org auto-reconnect pending** (info tint) — live countdown if the daemon exposes remaining seconds, otherwise honest copy (`Org policy will reconnect automatically`) + `Connect Now`.
3. **Telemetry strip (Connected only):**
   - Collapsed (default): one row in the system font `COLO · <latency> ms` on left, `<protocol> · PQ` (if `post_quantum_enabled`) + disclosure chevron on right.
   - Expanded (on click): endpoint IP, estimated packet loss, bytes sent/received, seconds since last handshake.
   - Hidden when Disconnected or Daemon down so stale numbers never linger.
4. **Dynamic Zero Trust controls:**
   - `Mode`: rendered only when `settings.allow_mode_switch == true`.
   - `Virtual Network`: rendered only when `vnet` returns more than one network.
   - When neither applies (the common `team` case), this section collapses completely — zero empty space.
   - Both are hidden while the daemon is down or a sign-in is required: there is nobody to send the change to.
   - A choice is shown at once and stays until a round of reads that started after the last command says what the daemon made of it. It is kept apart from the daemon's own value, so a refused choice falls back to that value even if nothing can be read afterwards.
5. **Footer:**
   - Inset divider, then two menu-style rows: `Settings…` (`⌘,`) and `Quit NativeCow` (`⌘Q`).
6. **Look:**
   - Follows the system's own menu bar panels (Wi-Fi, Focus): inset separators, rows that highlight under the pointer, no custom materials on top of the window's.
7. **Native macOS behavior:**
   - `Esc` closes the popover.
   - Semantic colors (`primary`, `secondary`, system green/orange/red/blue) so Light, Dark, and Increase Contrast work automatically.

---

## 4. Required States Matrix

| # | State | Signal from `warp-cli` | Popover header | Contextual banner & action |
|---|---|---|---|---|
| 1 | **Connected** | `status: "Connected"` | Green dot, `Connected`, toggle ON | None; telemetry strip visible |
| 2 | **Connecting** | `status: "Connecting"` | Amber dot/spinner, `Connecting…`, transitional toggle | `Connecting to tunnel…` + `Cancel` (if unlocked) |
| 3 | **Disconnected** | `status: "Disconnected"` (manual, no pending auto-reconnect) | Gray dot, `Disconnected`, toggle OFF | None; telemetry hidden |
| 4 | **Daemon not running** | `warp-cli` IPC/socket error or binary missing | Red dot, `Daemon Stopped`, toggle OFF (disabled) | Destructive banner: `WARP daemon isn't running` + `Retry` / `Open Cloudflare WARP` |
| 5 | **Switch locked** | `settings.switch_locked == true` | Green dot, `Connected`, toggle ON (disabled) | Neutral banner with lock icon: `Locked by organization` + `Open Cloudflare WARP` (the code is entered there) |
| 6 | **Re-auth required** | `RegistrationMissing` / Access session expired status | Amber dot, `Sign-In Required`, toggle OFF | Warning banner: `Access session expired` + `Sign In…` |
| 7 | **Org auto-reconnect** | `Disconnected` with reason `Paused` (see note) | Gray/blue dot, `Paused`, toggle OFF | Info banner: countdown (if available) or `Org policy will reconnect automatically` + `Connect Now` |

Note on row 7: `always_on` is the position of the switch (source `user_set`), not an organization policy, so it cannot signal a pending reconnect.
The reason name `Paused` comes from the `warp-cli` binary and has not been observed live.
The organization's timer is `auto_connect` inside the `SettingsChanged` status payload; `settings list` does not expose it.

---

## 5. Browser Re-Auth Flow

`warp-cli` cannot execute the browser SSO flow itself, while the official `Cloudflare WARP.app` registers the `com.cloudflare.warp://` callback scheme (`Info.plist`).

**Default v1 flow (minimum friction, no Launch Services fragility):**
1. User clicks **Sign In…** in the re-auth banner (or notification action).
2. NativeCow reads `<organization>` from `warp-cli -j registration show` and opens `https://<organization>.cloudflareaccess.com/warp` in the default browser.
3. User completes SSO in the browser; the callback redirects to `com.cloudflare.warp://…`, briefly waking `Cloudflare WARP.app` so it delivers the token to the daemon.
4. NativeCow's `warp-cli -l -j status` stream observes `Connected`.
5. If **Auto-close Cloudflare WARP after sign-in** is enabled (ON by default) and NativeCow initiated the sign-in flow, NativeCow waits ~2 s for handshake stability and calls `NSRunningApplication.terminate()` on `com.cloudflare.1dot1dot1dot1.macos`.
   The close is skipped when the official app was already running before the sign-in, when the connection comes more than 10 minutes after it, when the user opens the official app through NativeCow, or when the tunnel drops or the daemon goes away during the 2 s. Only the instances running when the tunnel came up are terminated.
6. Fallback link in the banner while waiting: `Open Cloudflare WARP` (for orgs whose login URL differs or requires first-time registration).

*Deferred post-v1 experiment:* Registering `com.cloudflare.warp` directly on NativeCow and passing the callback URL to `warp-cli registration token <URL>`. Excluded from v1 because Cloudflare WARP updates reclaim the Launch Services handler.

---

## 6. macOS Notifications (`UserNotifications`)

Native notifications fire only on disruptive events, never on manual toggle actions:

- **Access session expired:** Title `Sign-in required`, body `<organization> session expired`, action button `Sign In…` (triggers Section 5 flow).
- **Daemon stopped unexpectedly:** Title `WARP daemon stopped`, body `Tunnel disconnected — service is not responding`.

Both notifications debounce transient wake-from-sleep / network-switch blips (~5 s grace period) and can be toggled independently in Settings.

---

## 7. Settings Window (`Settings` Scene)

One pane, no tabs: the window holds two switches and a read-only summary, which does not need a toolbar to navigate.

- **Launch at Login** (`SMAppService.mainApp`).
- **Browser sign-in:** toggle *Close Cloudflare WARP after signing in* (ON by default), with a line explaining why the official app appears.
- **Organization:** name and account type, then read-only rows from `warp-cli -j settings list`: `switch_locked`, `operation_mode`, `allow_mode_switch`, `allowed_to_leave`, split-tunnel mode and entry counts. `always_on` is not listed: it is the switch.
- **Client:** whether the daemon is answering, and the path of `warp-cli`.

Not built yet:

- **Notifications:** toggles for *Access sign-in required* and *Daemon stopped*.
- **Local Network Override:** button/status for `warp-cli override local-network` (kept out of the main popover).
- **`warp-cli` path:** optional custom path override.
- Live tunnel snapshot (endpoint, colo, protocol, TLS/PQ status, handshake age).
- **Copy Diagnostics:** copies a redacted JSON snapshot (strips account/device IDs, public keys, org name, and IPs unless user opts in) for troubleshooting.

---

## 8. Data Flow (No Polling)

- **Continuous stream:** Single managed `Process` running `warp-cli -l -j status` (auto-restarted with backoff if the daemon restarts). Drives the menu bar icon, state machine, and notifications.
- **On-demand reads:** Run `-j tunnel stats`, `-j settings list`, `-j registration show`, `-j vnet` and `-j override show` when the popover opens, on every status from the stream, and once when the command queue empties. One round of reads runs at a time; requests that arrive meanwhile share one follow-up round. A status is shown as soon as it arrives, without waiting for the reads.
- **Stale answers:** a round of reads is dropped whole if, while it ran, the tunnel stopped being up, the daemon went away or a command finished, or if a command is still running or waiting when it returns. Another round always follows: every status asks for one, and so does the command queue when it empties.
- **After a daemon restart** the lock and the override are unknown until read again.
- **Commands** run one at a time, in the order they were asked for. The one exception: a command that ran past its deadline and ignores SIGTERM may still be alive for the 2 s before SIGKILL while the next one starts.
- **Override countdown:** `override show` reports seconds left. They are turned into a moment when the reply is read; the banner counts down from it and the switch is locked again when it passes, without asking the daemon.
- **Bounded:** every `warp-cli` call other than the stream has 10 s to exit and close its output. A call that runs over, or whose task is cancelled, gets SIGTERM, and SIGKILL if it is still running 2 s later.
- **Errors:** the message of a failed command stays under the header until a command succeeds or the phase changes, including to "Daemon Stopped". An action that could not leave the popover (the official app is not installed) keeps it open so the message is seen.
- **Resilient decoding:** All JSON decoding lives in one parser module tested against recorded fixtures; unknown fields and enum cases degrade gracefully rather than crashing or blanking the UI.

---

## 9. Alternative Layouts (Reference)

Two alternatives were evaluated and rejected as the primary UI, but remain easy to preview against the decoupled state store:

- **Variant A (`MenuBarExtra(.menu)`):** Strict `NSMenu`. Rejected as primary because it cannot host a native `Toggle` or a live countdown banner without spawning extra dialogs.
- **Variant C (Minimal `.window` + floating Inspector `⌘I`):** Rejected as primary because glancing at `KBP · 11 ms · MASQUE` should not require opening a second window.
