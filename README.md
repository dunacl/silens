<p align="center"><img src=".github/images/icon.png" width="128" height="128" alt="Silens app icon"></p>

# Silens

A menu-bar app for macOS 15+ with per-app volume, output-device switching and alert-sound volume —
built on Core Audio process taps, with **no** virtual audio driver, helper tool or root installer.

Status: feature-complete for 1.0. Phases 0–4 done (app list, output devices, per-app volume/mute/balance, Settings,
appearance, alert volume, open at login); Phase 5 hardening done (onboarding, debug log, sleep/wake and device edge
cases, app icon, Spanish review, VoiceOver). Before 1.0: version bump, clean-install check, a week of daily use.

## Screenshots

<p align="center">
  <img src=".github/images/menu-light.png" width="320" alt="The Silens menu in light mode: Firefox muted at 150 %, Vivaldi at 50 %, balance sliders, the output device and its volume">
  &nbsp;&nbsp;
  <img src=".github/images/menu-dark.png" width="320" alt="The same menu in dark mode">
</p>

<p align="center">
  <img src=".github/images/settings-general.png" width="480" alt="Settings, General tab: open at login, alert volume, recently active apps, debug log">
  &nbsp;&nbsp;
  <img src=".github/images/welcome.png" width="440" alt="The welcome window shown on first launch">
</p>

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
Or open `Silens.xcodeproj` in Xcode and run the **Silens** scheme.

## Layout
| Path | What |
| ---- | ---- |
| `App/` | SwiftUI app target: menu bar extra, Settings, theme, String Catalogs (en, es) |
| `Packages/SilensCore/` | Swift package with all non-UI code: `AudioHAL`, `ProcessMonitor`, `OutputDevices`, `TapEngine`, `SilensDSP` (C), `Preferences` |
| `Scripts/` | Tests, release build, CI helpers, soak test |
| `Spikes/` | Phase 0 experiments (not shipped; CI uses the spike CLI for an API smoke test) |

## Languages
English (development language) and Spanish. All user-facing text goes through `Localizable.xcstrings` / `InfoPlist.xcstrings`.

## License
Silens is free software, licensed under the [GNU General Public License v3.0](LICENSE).
