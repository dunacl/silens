# Silens

A menu-bar app for macOS 15+ with per-app volume, output-device switching and alert-sound volume —
built on Core Audio process taps, with **no** virtual audio driver, helper tool or root installer.

Status: feature-complete for 1.0. Phases 0–4 done (app list, output devices, per-app volume/mute/balance, Settings,
appearance, alert volume, open at login); Phase 5 hardening done (onboarding, debug log, sleep/wake and device edge
cases, app icon, Spanish review, VoiceOver). Before 1.0: version bump, clean-install check, a week of daily use.

## Documentation
Full documentation is in [`docs/`](docs/README.md):
[architecture](docs/architecture.md) ·
[audio engine](docs/audio-engine.md) ·
[specification](docs/specification.md) ·
[Core Audio findings](docs/core-audio-findings.md) ·
[development](docs/development.md) ·
[security & privacy](docs/security-and-privacy.md).

## Install
Silens 1.0 is **not notarized** (no Apple Developer account yet), so macOS blocks it the first time:
1. Open the DMG and drag **Silens** to Applications.
2. Open Silens. macOS says it can't verify it: click **Done**.
3. Open System Settings → Privacy & Security, scroll to *Security*, click **Open Anyway** next to Silens, and confirm.
   (On macOS 15 and later, Control-click → Open no longer skips this step.)

Because the build is signed only ad hoc, macOS may ask again for "System Audio Recording" permission after each update.

## Requirements
- macOS 15.0 or later to run.
- Xcode 26 or later to build (macOS 26 SDK, Swift 6.2+).

## Build & test
```sh
make            # list every task
make build      # Debug app → build/debug
make run        # build and launch
make test       # unit tests + coverage (as in CI)
make test-live  # + live tap tests (needs audio output and the capture permission)
make check      # tests, build, launch check — what CI runs
make release    # release DMG → build/release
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

## License
Silens is free software, licensed under the [GNU General Public License v3.0](LICENSE).
