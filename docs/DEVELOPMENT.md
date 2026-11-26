# AirSync macOS (multi-device fork): development notes

Technical notes carried over from the fork's working log. See `docs/MULTI_DEVICE.md` for the overview and `docs/multi-device-clipboard.md` for the multi-device design.

## Features added in the manual-ADB / mirror-close work

### Manual wireless ADB

- Settings → Sync → Connection & ADB → **Manual wireless ADB**: enter `IP[:port]`
  (port defaults to 5555) and connect. Saved addresses persist and can be
  reconnected or removed.
- Manual connect runs `adb connect` directly, bypassing the ports reported by the
  Android app and mDNS. Useful when adbd was started outside Wireless Debugging
  (for example through `su`).
- Existing sessions created with `adb connect IP:5555` are adopted automatically
  at launch and during connection attempts.
- If the Android app reports no ADB ports, saved manual addresses are tried
  before the mDNS fallback.
- The same UI is available as "Connect manually instead" in the ADB pairing sheet.

Key code:
- `airsync-mac/Core/Util/CLI/ADBConnector.swift`
  (`normalizeAddress`, `connectManually`, `getWirelessDevices`,
  `adoptExistingWirelessConnection`, saved-address fallback)
- `airsync-mac/Core/AppState.swift` (`manualADBAddresses`, startup adoption)
- `airsync-mac/Screens/Settings/ManualADBConnectView.swift`
- `airsync-mac/Screens/Settings/SyncSettingsView.swift`
- `airsync-mac/Screens/Settings/ADBPairingSheetView.swift`

### Native mirror window close controls

- A dedicated **X** pill at the top of the floating side controls (above the
  Android power button) closes the mirror window and stops the session.
- The connecting/error screen ("Failed to start scrcpy server on device") now
  shows **Close** next to **Retry Connection**; the connecting state shows
  **Cancel**. `⌘W` also closes the focused mirror window.

Key code:
- `airsync-mac/Screens/Remote/SideControlBar.swift`
- `airsync-mac/Screens/Remote/SideControlWindowController.swift`
- `airsync-mac/Screens/Remote/ScrcpyBaseMirrorView.swift`

Note: the red power button sends the Android power key (screen off); it is not a
close button.

## Clipboard echo guard (local)

A copy made on the phone lands on the Mac pasteboard via `AppState.updateClipboardFromAndroid`.
The 2.5 s pasteboard monitor must never send that text back, or the phone re-sets its clipboard
and Samsung shows a second "Copied" toast.

- `updateClipboardFromAndroid` records `lastReceivedFromAndroidText`, and the monitor skips any
  text that arrived from Android (in addition to the existing `lastClipboardValue` /
  `lastClipboardChangeCount` guards).
- `BLETransportBridge.handleClipboard` used to write the pasteboard directly without touching
  those guards, so a BLE copy could bounce straight back. It now routes through
  `AppState.updateClipboardFromAndroid`.
- Verified on hardware: a phone copy produces one outbound `clipboardUpdate` and no
  `airsync`-sourced clipboard change comes back.

## Build and install

```bash
xcodebuild \
  -project AirSync.xcodeproj \
  -scheme "AirSync Self Compiled" \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/airsync-dd \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build

osascript -e 'tell application "AirSync" to quit'
ditto "/tmp/airsync-dd/Build/Products/Self Compiled/AirSync.app" /Applications/AirSync.app
open /Applications/AirSync.app
```

The `Self Compiled` configuration defines `SELF_COMPILED`, which enables plus
features and excludes the Sparkle updater.

## Known issues / next steps

- **scrcpy server start failure:** with adbd started manually on port 5555 via
  `su`, native mirroring can end on "Failed to start scrcpy server on device."
  The close/retry UI is in place, but the root cause (push/forward/app_process
  over that adbd) has not been diagnosed.
- **Android background clipboard:** the restriction is enforced in `system_server` and keyed on
  the calling UID, not on the SELinux domain. uid 0 is denied, but uid 2000 (`shell`) holds
  `READ_CLIPBOARD_IN_BACKGROUND` and can both observe changes and read the text with no app
  focused. The `airsync-android` fork uses that: a small `app_process` helper runs as uid 2000
  and forwards each copy over the WebSocket ("Background capture (root)" setting). No
  Accessibility service and no LSPosed/Zygisk module is required.
- **Widget version warning:** the build reports that the widget extension's
  `CFBundleVersion` (31) differs from the app's (33). This is pre-existing.


## Gotchas

Start adb from your own Terminal (Local Network permission), launch the app with `open`, never use "reset key" while testing, ad-hoc signing can reset Local Network approval.
