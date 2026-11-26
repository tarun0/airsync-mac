# Multi-device (clipboard hub, device sections, per-phone ADB and mirror)

## Status (2026-11-26)

Everything below is built and was exercised on hardware with two Android devices (a phone and a tablet) connected at once.
Multi-device is Plus-gated by design; `SELF_COMPILED` builds have every Pro/Plus feature on.

### Phase 1: clipboard hub and echo hardening
- Mac is the hub. Clipboard payloads carry `origin` (stable per-install id), `id` (uuid) and `ts`.
  The Mac applies a phone's copy to its pasteboard and relays it to every other phone, excluding
  the origin session. Old peers ignore the extra keys.
- Echo hardening: `SeenRing` (origin/text/id with a short TTL) on the Mac; pasteboard apply happens
  on main with a `changeCount` marker (fixes the apply/monitor race); origin exclusion on relay.
  Android drops own-origin, echoed and same-text updates before apply, history and toast.
- Secondary sessions get a `macInfo` ack so the phone handshake completes (was a bug: secondaries
  never finished connecting).

### Phase 2: device list, toggle, Make primary
- Connected-phones list with a per-device clipboard toggle and "Make primary". First phone to
  connect is primary; Make primary retargets the single-device features (see Primary vs Secondary).

### Per-phone wireless ADB (`MultiDeviceADB`)
- Refresh runs `adb devices -l` plus `adb mdns services`; mDNS serials are matched to phones by IP
  (phone names no longer contain the model). Among all candidate entries it picks the best live one.
- Auto-heal: if a phone has no live entry it connects using the mDNS endpoint. "Connect ADB" uses
  the mDNS port (Wireless Debugging picks a random port; `ip:5555` is tried first, legacy reported
  ports are the fallback).
- 2-miss debounce: a phone is only marked ADB-disconnected after two consecutive refresh misses
  (altdb ports change randomly). Phones being mirrored are kept, and starting a mirror marks the
  phone connected.
- Every scrcpy/adb call for a phone passes its own explicit `--serial`/`-s`.

### Per-device sections UI
- `DeviceStore` holds per-device notifications, apps and status frames. Secondary frames are routed
  per device instead of being dropped; actions go out via `sendMessage(to:)`.
- Devices settings area; per-device Mirror/Desktop pills; mini-phone connection popover (includes
  a QuickShare toggle for secondaries).
- Sidebar-aware headers: when the sidebar is open, section headers are title-only and the ADB
  status, Connect ADB and Mirror/Desktop pills live in the sidebar device cards. Window/sidebar
  title is "Devices" when more than one phone is connected.
- Notification hit-testing fix: the X / eye-slash circle used to fall through to the card tap and
  open the app; fixed with `contentShape`.

### Mirroring
- scrcpy: per-phone double-launch guard; window is raised to the front on launch and on repeat
  attempts. Blanket `pkill scrcpy` removed.
- Native "Android Mirror" and "Mirror Here" per device via `NativeMirrorSessions`: each session has
  its own port, scid, clients and decoder, so several inline mirrors run simultaneously (e.g. one
  per phone). Aspect-fit video viewport with letterbox-aware touch mapping.

### Notification persistence and replay
- Mac stores per-device notifications in
  `~/Library/Application Support/airsync-mac/Notifications/<deviceId>.json` (24 h, cap 50).
- Android replays its active notifications after `macInfo` (flagged `replay:true`, at most 30,
  oldest first; Android commit 568fff6). The Mac stores replayed items without raising banners.

### Primary vs Secondary
Primary-only: macOS notification banners, media control, calls, file browser, remote control, wake,
QuickShare send, and the single-device ADB target. Secondary phones get everything else per device:
clipboard, notifications (list only), apps, status, ADB, scrcpy and native mirror.

### Known limits
- Desktop mode (native desktop session) is one global session.
- One native mirror per phone.
- Secondary notifications do not raise macOS banners (list only).
- Per-device encryption keys are not done (one shared key).
- QuickShare send is primary-only.
- BLE clipboard stays single-peer.

### Operational gotchas
- macOS Local Network permission blocks adb servers spawned by agents or unsigned launches
  ("No route to host"). Start the server from your own Terminal: `adb kill-server && adb
  start-server`, then `adb connect <ip>:<port>`.
- Launch AirSync with `open /Applications/AirSync.app`, never from a terminal/script.
- altdb uses a random port plus mDNS; stray adb servers on port 5039 can confuse things (kill them).
- Ad-hoc re-signing after each install can reset the Local Network permission; re-approve.
- Do not press "reset key" in the Mac app while testing (breaks pairing for all phones).
- Keep `alwaysKillAdbBeforeConnect` false.

### Build and install (Mac)
```bash
cd "<path-to>/airsync-mac"
xcodebuild -project AirSync.xcodeproj -scheme "AirSync Self Compiled" \
  -destination 'platform=macOS' -derivedDataPath /tmp/airsync-dd \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
osascript -e 'tell application "AirSync" to quit'
ditto "/tmp/airsync-dd/Build/Products/Self Compiled/AirSync.app" /Applications/AirSync.app
codesign --force --deep --sign - /Applications/AirSync.app
open /Applications/AirSync.app
```
Android is built with Gradle (`./gradlew assembleDebug`) and installed to the phones separately.

### Branches
- This is the `release/multi-device` line, based on upstream `sameerasw/airsync-mac` / `sameerasw/airsync-android`.

### Next ideas
Per-device encryption keys; per-phone QuickShare send; banners for secondary notifications;
Windows client; "extensions" framework (feasibility first).

## Original design (kept for reference; the hub model above is what was built)

Original design status (see Status above): Written for review; another agent may verify the claims below against
the code before any of it is built.

Goal: one clipboard shared across Android phone + Android tablet + Mac (and later more devices).
A copy on any device lands on every other connected device, exactly once, with no echo back to
the origin.

Repos involved:

- This repo: `airsync-mac` (Mac app, Swift). Local commits on top of upstream
  `c96af26` (4.2.0): `cc14ebf` (manual ADB + mirror close), `4a8f9b7` (handoff), plus a
  clipboard echo-guard patch (see “Already fixed” at the end).
- Android: `<path-to>/airsync-android` (fork of `sameerasw/airsync-android`
  at `7bcb7ea` + local patches). Its own copy of this plan with Android-side detail:
  `docs/multi-device-clipboard.md` in that repo.

## What the Mac does today

- `Core/WebSocket/WebSocketServer.swift:19-20` — the server keeps `activeSessions: [WebSocketSession]`
  and a `primarySessionID: ObjectIdentifier?`. The first session to connect becomes primary
  (`:226-227`); if it drops, `primarySessionID` is cleared (`:238-241`).
- `Core/WebSocket/WebSocketServer+Handlers.swift:19` — **all non-`.device` messages from a
  non-primary session are dropped**. So a second Android device could connect and complete the
  handshake but its `clipboardUpdate`/notification/media frames would be ignored.
- `Core/WebSocket/WebSocketServer+Outgoing.swift:23-41` — `sendToFirstAvailable` writes only to
  `primarySessionID`; `sendClipboardUpdate` (`:261-275`) uses it, then falls back to BLE.
- `Core/WebSocket/WebSocketServer.swift:26` — **one** `symmetricKey` for the whole server, set
  during key exchange (`:268`, `:273`, `:290`). A second device pairing would overwrite the key
  used for the first device's session.
- `Core/AppState.swift` — one `device` (`ConnectedDevice?`), one set of clipboard guards
  (`lastClipboardValue`, `lastClipboardChangeCount`, `lastReceivedFromAndroidText`), one
  clipboard monitor timer (`startClipboardMonitoring`, `:1527-1547`, polls every 2.5 s) and one
  apply path (`updateClipboardFromAndroid`, `:1564-1592`).
- `Core/BLE/BLETransportBridge.swift` — BLE is 1:1 with a single Mac; it cannot broadcast.

## What Android does today

- `utils/WebSocketUtil.kt` — one `webSocket` field (`:34`), one `isConnected` flag (`:39`), one
  `sendMessage()` (`:574`). No per-device sessions.
- `utils/ClipboardSyncManager.kt` — `lastSentText` / `lastReceivedText` single values;
  `syncTextToDesktop()` is the only outbound clipboard path.
- `utils/RootClipboardBridge.kt` (local fork) — background capture as uid 2000; forwards each
  copy through `syncTextToDesktop()`.
- `data/local/DataStoreManager.kt` persists one `lastConnectedDevice`;
  `domain/model/ConnectedDevice.kt` has name/IP/port but no stable device id.

## Protocol change (backward compatible)

`clipboardUpdate.data` gains optional fields:

```json
{ "type": "clipboardUpdate",
  "data": { "text": "...", "origin": "<deviceId>", "id": "<uuid>", "ts": 1795629600 } }
```

Old peers ignore unknown JSON keys, so mixed versions keep working in single-device mode.
`origin` must be a stable per-install id (Android: new DataStore key; Mac: existing install id).
`id` is used only for loop fencing; `ts` (epoch seconds) resolves simultaneous copies
(last-writer-wins).

## Topology — decide before coding

1. **Hub (recommended first).** The Mac is already the server: it applies a remote copy locally
   and relays it to every other connected device, never to `origin`. Android devices stay clients.
   No loop risk, smallest Android change. Limitation: phone↔tablet sync only while the Mac is up.
2. **Mesh.** Every device connects to every peer and forwards to all except `origin`, with a
   seen-set (`id` + short TTL) to stop loops. Works without the Mac, but needs peer discovery
   between two phones, per-session encryption, and careful fencing on both platforms.

## Mac work items (hub model)

1. **Per-session identity and keys.**
   - Keep the device id from the handshake per session (`WebSocketServer+Handlers.swift:114`
     already reads `dict["id"]`), and store it on the session instead of a single global.
   - Replace the single `symmetricKey` with a per-session key map; `encryptData` must use the key
     of the session being written to. This is the main blocker for a second device.
2. **Relax the primary-only gate.** `WebSocketServer+Handlers.swift:19` must accept
   `clipboardUpdate` (and later other sync frames) from any authenticated session. Decide
   explicitly which message types stay primary-only (ADB/mirroring/remote control likely do).
3. **Broadcast.** Add `broadcast(message:excluding:)` over `activeSessions`, encrypting per
   session. Change `sendClipboardUpdate` to broadcast (keep `sendToFirstAvailable` for status,
   media and device-specific frames).
4. **AppState.** `device` → `devices: [ConnectedDevice]` keyed by id; per-device name for
   notifications. Clipboard dedupe becomes an `(origin, text, ts)` seen-ring (e.g. 10 s TTL)
   instead of three single scalars, so a copy from the phone cannot bounce off the tablet.
   `updateClipboardFromAndroid(_ text:origin:)` takes the origin and records it.
5. **Relay.** On receiving a `clipboardUpdate` where `origin != self`: apply locally, then
   broadcast to all sessions except the origin session (hub relay). Never relay a text that was
   just applied from the pasteboard monitor (`lastReceivedFromAndroidText` already covers that
   for the local echo).
6. **UI.** Connected-devices list (menu bar + settings) with a per-device clipboard toggle; label
   incoming clipboard notifications with the source device.
7. **BLE.** Keep BLE clipboard as an optional single-peer fallback; exclude it from the
   multi-device path (no broadcast, no per-device keys).

## Android work items (hub model)

- `WebSocketUtil`: map `deviceId -> session`, `sendTo(deviceId, msg)`, `broadcast(msg)`; keep
  `isConnected()` meaning "any session alive" so existing callers do not change.
- `ClipboardSyncManager`: dedupe on `(origin, text)` with TTL; ignore `origin == self`; never
  rebroadcast text that arrived from another device (the hub does the fan-out).
- Outbound payload: add `origin`, `id`, `ts`.
- `ConnectedDevice`: add a stable `id`; persist a list, not just `lastConnectedDevice`.
- UI: pick target device (or all) for the tile/share sheet; decide whether multi-device is
  Plus-gated.

## Testing checklist

- Phone copy → tablet + Mac receive it once; nothing bounces back to the phone.
- Mac copy → both Android devices receive it once.
- Tablet copy while the Mac is the hub → phone gets it via relay.
- Simultaneous copies within one second → all devices converge on the higher `ts`, no loop.
- Kill the Mac mid-copy → sessions re-establish, no duplicate application on reconnect.
- Mixed versions (old Android + new Mac) → old client stays single-device, no duplicates.
- Second device connects while the first is streaming → first device's encryption keeps working
  (per-session key test).

## Open questions

- Is multi-device a Plus/trial feature, or free? (The app already gates some features.)
- Should a link arriving from another Android device still show “Continue browsing” on the
  receiver, or only for copies that originated on the Mac?
- Clipboard images: the current path is text-only (`ClipData` text / NSPasteboard string). Multi-
  device makes large payload fan-out more expensive; confirm text-only scope.

## Already fixed in this fork (context for the reviewer)

Before this note, the clipboard echo was investigated end-to-end:

- WebSocket path was already guarded in `updateClipboardFromAndroid` via
  `lastClipboardValue` + `lastClipboardChangeCount`.
- `BLETransportBridge.handleClipboard` used to write the pasteboard directly, without updating
  those guards, so the 2.5 s monitor could send the text straight back. It now calls
  `AppState.shared.updateClipboardFromAndroid(text)`.
- Added `lastReceivedFromAndroidText`; `startClipboardMonitoring` skips any text that arrived
  from the phone, regardless of change counts.
- Verified on hardware: a phone copy produced `Text shared to desktop: …` and nothing came back
  (no `airsync`-sourced clipboard change on the phone).
