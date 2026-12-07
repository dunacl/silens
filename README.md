# Silens

A menu-bar app for macOS 15+ with per-app volume, output-device switching and alert-sound volume —
built on Core Audio process taps, with **no** virtual audio driver, helper tool or root installer.

Status: Phases 0–3 done (app list, output devices, per-app volume/mute/balance, Settings, appearance).
Next: Phase 4 — alert-sound volume and launch at login.

## Documentation
Full documentation is in [`docs/`](docs/README.md):
[architecture](docs/architecture.md) ·
[audio engine](docs/audio-engine.md) ·
[specification](docs/specification.md) ·
[Core Audio findings](docs/core-audio-findings.md) ·
[development](docs/development.md) ·
[security & privacy](docs/security-and-privacy.md).

## Requirements
- macOS 15.0 or later to run.
- Xcode 26 or later to build (macOS 26 SDK, Swift 6.2+).

## Build & test
```sh
Scripts/test-core.sh                                                           # unit tests + coverage
xcodebuild -project Silens.xcodeproj -scheme Silens -configuration Debug build # app
Scripts/build-release.sh                                                       # release DMG
```
Or open `Silens.xcodeproj` in Xcode and run the **Silens** scheme. Details: [docs/development.md](docs/development.md).

## Layout
| Path | What |
| ---- | ---- |
| `App/` | SwiftUI app target: menu bar extra, Settings, theme, String Catalogs (en, es) |
| `Packages/SilensCore/` | Swift package with all non-UI code: `AudioHAL`, `ProcessMonitor`, `OutputDevices`, `TapEngine`, `SilensDSP` (C), `Preferences` |
| `Scripts/` | Tests, release build, CI helpers, soak test |
| `Spikes/` | Phase 0 experiments (not shipped; CI uses the spike CLI for an API smoke test) |
| `docs/` | Documentation |

## Languages
English (development language) and Spanish. All user-facing text goes through `Localizable.xcstrings` / `InfoPlist.xcstrings`.
