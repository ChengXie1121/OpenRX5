<p align="center">
  <img src="ios/RX5App/RX5App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" alt="OpenRX5 app icon">
</p>

<h1 align="center">OpenRX5</h1>

<p align="center">
  An open-source iOS app and reverse-engineered WiFi protocol for the <b>SNJ RX5</b> motorcycle dashcam.
</p>

<p align="center"><b>English</b> | <a href="README.zh-TW.md">繁體中文</a></p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-iOS%2016%2B-black">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5.9-orange">
  <img alt="Dependencies" src="https://img.shields.io/badge/dependencies-none-brightgreen">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-blue">
</p>

> [!IMPORTANT]
> OpenRX5 is an unofficial project. It is not affiliated with or endorsed by the dashcam manufacturer.
> The protocol was documented for interoperability. This repository contains **no** vendor APKs, native
> libraries or decompiled source code.

---

## Why

The RX5 ships with an Android-first companion app. OpenRX5 is a small, auditable iPhone client that does the
things you actually need at the roadside: connect, look through the cameras, find a clip, download it and save
it to Photos. Every command it can send to the recorder is listed in one closed Swift enum, so you can check
exactly what it does to your device.

## Features

| Tab | What it does |
|---|---|
| **Connect** | One-tap join of the recorder's open WiFi (SSID prefix `SNJRX`) via `NEHotspotConfiguration`, or use an already-joined network. After a heartbeat, checks the recorder's identity (cmd 8005) before sending any other command. |
| **Live** | MJPEG live view over a raw `NWConnection` (port 8192). Switch between front, rear and two picture-in-picture layouts, plus an app-composed front-over-rear split. Pauses automatically while downloading. |
| **Videos** | Clip list with front (A) and rear (B) paired into one event, thumbnails decoded from the first 256 KB, sort and filter by camera, date or locked (G-sensor) clips. |
| **Downloads** | Resumable downloads with size checks, on-device TS → MP4 remux, playback, save to Photos (add-only permission). |
| **Settings** | Reads the recorder's status. Seven recording settings can be changed (see *Safety model*). |

## Safety model

The app treats the recorder as something you do not want to break.

- **Closed command sets.** Reads go through `ReadCommand`, writes through `WriteCommand` (both in `RX5Kit`).
  Anything not in those enums cannot be sent. Time, resolution, WDR, delete, format and firmware commands are
  deliberately absent.
- **Writes are limited and verified.** Allowed writes: live-view layout (3028), start/stop recording (2001),
  back to recording mode (3001) and seven settings: loop length (2003, never "off"), G-sensor (2011), audio
  (2007), date stamp (2008), boot record (2012), motion detect (2006), auto power-off (3007). Each value is
  checked against an allow-list. Settings are written with *stop recording → write → read back → resume
  recording*, because the recorder silently ignores them while recording.
- **No sensitive reads.** Command 3029 returns the WiFi passphrase; the app never sends it.
- **File access is constrained.** Download URLs are built only from paths reported by the clip list
  (`A:\Novatek\…\*.TS`, no query string). The directory HTML page, which contains delete links, is never
  fetched. HTTP redirects are refused.
- **Download integrity.** Received size must equal both the clip list size and the HEAD `Content-Length`.
  Remuxing writes to a temporary file and only moves it into place on success; existing MP4s are never
  overwritten.

## Repository layout

```
.
├── PROTOCOL.md          WiFi protocol: commands, responses, device-verified results (section 0)
├── ios/
│   ├── RX5Kit/          Swift package: protocol, file transfer queue, MJPEG, MPEG-TS demux, MP4 remux
│   └── RX5App/          SwiftUI app
├── tools/               Python probes used to verify the protocol on a real device (run from a phone shell)
└── fixtures/            Real recorder responses captured in the field (passphrase masked, no camera snapshots)
```

## Protocol at a glance

The RX5 behaves like a Novatek-based recorder:

| Item | Value |
|---|---|
| Recorder IP | `192.168.1.254` (open WiFi, SSID starts with `SNJRX`) |
| Command API | `GET /?custom=1&cmd=<id>[&par=<n>]`, XML responses |
| Live view | MJPEG on port `8192` |
| Clip list | cmd 3015, files under `A:\Novatek\`, front `A` / rear `B` |
| Media | MPEG-TS, H.264 1920×1080, AAC 32 kHz mono |

Full details, including which claims were verified on the device and which come only from static analysis,
are in [`PROTOCOL.md`](PROTOCOL.md) (written in Traditional Chinese).

## Build

Requirements: Xcode 27, iOS 16+, iPhone only. No third-party dependencies.

```bash
# Library tests (macOS)
cd ios/RX5Kit && swift test

# App, simulator build (compiles only; the simulator cannot join the recorder's WiFi)
xcodebuild -project ios/RX5App/RX5App.xcodeproj -scheme RX5App \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

To run on a phone, open `ios/RX5App/RX5App.xcodeproj`, pick your own signing team and bundle ID, and run.
One-tap connect needs the Hotspot Configuration entitlement (paid developer account). With a free personal
team, see [`ios/README.md`](ios/README.md) for the override build and connect through iOS Settings instead.

### Tests that need a real recording

Media tests that decode real footage are **skipped** when these files are absent:

- `ios/RX5Kit/Tests/RX5KitTests/Fixtures/020A_head_2MB.ts`: the first 2 MB of a front-camera clip
  (`head -c 2097152 <clip>.TS`)
- `samples/2026_1116_080736_020A.TS` and `samples/2026_1116_080736_019B.TS`: full front and rear clips

Drop your own RX5 recordings there to run the full suite. Without them: 135 tests, 14 skipped, 0 failures.

## Status

Personal project, built against a real RX5. Every write command the app can send, and the
stop → write → read back → resume sequence for the seven settings, was first verified on the device with the
probe scripts in `tools/` (see `PROTOCOL.md` section 0). Not supported: setting the clock, deleting clips on
the recorder, firmware.

Issues and pull requests are welcome, especially results from other RX5 firmware versions or other
Novatek-based recorders.

## License

[MIT](LICENSE)
