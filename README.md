# AirSync macOS: multi-device fork (unofficial)

**This is an unofficial fork of AirSync by [sameerasw](https://github.com/sameerasw).** All credit for AirSync goes to him.

- Original Mac app: https://github.com/sameerasw/airsync-mac
- Original Android app: https://github.com/sameerasw/airsync-android
- Official website: https://sameerasw.com/AirSync

This fork is **not affiliated with or endorsed by the original author.** It is **source only**: no builds of any kind (no APK, no `.app`, no releases) are provided or should be redistributed. If you want the Plus/Pro features, buy/support them from the original author through the official website above, or compile the app yourself from source (upstream describes this under "Building Locally" below: select the `AirSync Self Compiled` scheme). The multi-device features of this fork sit behind the existing upstream Plus check, so builds that are not self-compiled still need the author's license. Upstream's `LICENSE` (MPL 2.0 plus Additional Terms) and `COMMERCIAL-EULA.txt` apply unchanged.

> **Note:** The features added in this fork were developed with AI assistance and have not been tested thoroughly. There may be unintended bugs, and support from the fork maintainer ([@tarun0](https://github.com/tarun0)) is not guaranteed.

## What this fork adds

Needs the matching Android fork for the multi-device parts. Items marked (Plus) are behind upstream's Plus check on the Mac.

- **Background clipboard capture on Android (root, optional, off by default)**: a small helper (`tools/clipbridge/ClipWatch.java`, shipped as `assets/clipwatch.dex`) is started through `su` and run with `app_process` as the `shell` uid (2000), which Android allows to read the clipboard in the background. It subscribes to clipboard changes and forwards each copied text over the existing WebSocket; no Accessibility service is needed. It requires root access for AirSync; without root the helper is not installed and the feature stays inactive (Accessibility service, tile and share sheet still work). Copies that came from the Mac are skipped so nothing is sent back.
- **Multi-device (Plus)**: one Mac hub with several Android phones/tablets connected at once. Clipboard fans out between all devices with origin/id de-duplication and echo protection, per-device clipboard toggle, Primary/Secondary roles with "Make primary", and a Devices settings area.
- **Per-device sections (Plus)**: notifications and apps per device in a 2/3/4-device grid; sidebar device cards with per-device ADB status and Mirror/Desktop pills.
- **Per-phone wireless ADB (Plus)**: serials resolved per phone via mDNS, auto-heal, tolerance for random wireless-debugging ports, and manual `IP[:port]` connect; scrcpy calls use each phone's explicit serial, with a double-launch guard and window raise.
- **Simultaneous mirrors (Plus)**: inline "Mirror Here" and native mirror per device, each with its own session and port, aspect-fit video and letterbox-aware click mapping; mirror window close controls.
- **Notification persistence and replay**: per-device notifications are stored on the Mac (24 h, cap 50) and survive restarts; Android replays its active notifications after reconnect (at most 30, flagged so no banners are raised).
- **Android reconnect and UI tweaks**: exponential reconnect backoff with jitter, optional Wi-Fi whitelist for reconnects, hide-when-idle media bar, shorter clipboard confirmation pill.
- **Fixes**: crash in the sections grid with no entries, notification dismiss (X) hit target, `macInfo` ack so secondary phones finish their handshake, clipboard JSON escaping on Android.

## Funding

Any funding or payment for AirSync belongs to the original author (see the upstream links and `.github/FUNDING.yml`). This fork does not solicit or accept payments, and has no affiliation with the author's paid Plus/Pro offering beyond the upstream licence terms.
## More information

Architecture, build instructions, operational gotchas, limits, testing notes, roadmap, upstream sync and licensing: [docs/MULTI_DEVICE.md](docs/MULTI_DEVICE.md).

---

## Original README (upstream)

 # AirSync macOS

 ### [Visit the website!](https://sameerasw.com/AirSync)

<video src="https://github.com/user-attachments/assets/4f9a5937-d9a7-435a-911d-4c726d977607" autoplay loop muted></video>

[AirSync demo](https://www.youtube.com/watch?v=HDv0Hu9z294?si=dgycryP1T8QvPJYa) | [Read Documentation and How-To](https://airsync.notion.site/) | [Help translating AirSync to your language on crowdin!](https://crwd.in/airsync/612ea64319db322fa1ed070574109c242534446)

<p align="center">
<!--   <img src="https://github.com/user-attachments/assets/8abdd977-6f8b-4037-b277-9457e65a6255" width="80%" /> -->
</p>

## Requirements
- Min : macOS 14.5
- Opt: scrcpy, adb & media-control installed from brew

> For Windows? I don't build for that platform but check this cool project out at [shrimqy/Sefirah](https://github.com/shrimqy/Sefirah)

## Building Locally
In XCode, select the `AirSync Self Compiled` Scheme. Then at the menu bar, select `Product -> Archive`. Once this process is finished, the organizer window will pop up. Select `Distribute`, then `Custom`. Select `Copy App`, then select the folder for output. `AirSync.app` will be located in that folder.

## Share menu
The macOS Share extension hands files to AirSync's existing Quick Share transfer. It uses the connected device when one is available, or opens device selection otherwise. Images and videos supplied as temporary data are copied to the existing app group's cache first. Text and web links are sent as text files. Cached copies older than 24 hours are removed on a later share.

The current file sender does not support folders. Enable the extension in System Settings → Extensions → Sharing. macOS and each sharing app control where AirSync appears in the Share menu, so its position cannot be forced.

For release signing, enable the existing `group.sameerasw.airsync-mac.widget` app group for the new Share extension identifier in the Apple Developer account. Sign the app and its extensions with the same team.

## Contributors <3

<a href="https://github.com/sameerasw/airsync-mac/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=sameerasw/airsync-mac" />
</a>

## Thanks!

- To you, seriously… <3

## Libraries used

- [dagronf/QRCode](https://github.com/dagronf/QRCode)
- [httpswift/swifter](https://github.com/httpswift/swifter)
- [sparkle-project/Sparkle](https://github.com/sparkle-project/Sparkle)
- [ungive/media-control](https://github.com/ungive/media-control)
- [tfmart/LottieUI](https://github.com/tfmart/LottieUI)
