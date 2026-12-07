# Silens

A menu-bar app for macOS 15+ with per-app volume, output-device switching and alert-sound volume —
built on Core Audio process taps, with **no** virtual audio driver, helper tool or root installer.

Status: **Phase 1 (foundation)**. See [PLAN.md](PLAN.md) for the plan and [Spikes/FINDINGS.md](Spikes/FINDINGS.md) for the Phase 0 results.

## Requirements
- macOS 15.0 or later to run.
- Xcode 26 or later to build (macOS 26 SDK, Swift 6.2+).

## Build & test
```sh
# Core package tests (Swift Testing)
cd Packages/SilensCore && swift test

# App (Debug)
xcodebuild -project Silens.xcodeproj -scheme Silens -configuration Debug build

# Release DMG (ad-hoc signed unless SIGN_IDENTITY / TEAM_ID / NOTARY_PROFILE are set)
Scripts/build-release.sh
```
Or open `Silens.xcodeproj` in Xcode and run the **Silens** scheme.

## Layout
| Path | What |
| ---- | ---- |
| `App/` | SwiftUI app target (menu bar extra), String Catalogs (en, es), Info.plist |
| `Packages/SilensCore/` | Swift package: `AudioHAL` (typed Core Audio HAL wrapper) and, later, the other modules |
| `Scripts/build-release.sh` | Archive → sign (hardened runtime) → DMG → notarize (when configured) |
| `Spikes/` | Phase 0 throwaway experiments (not shipped) |

## Languages
English (development language) and Spanish. All user-facing text goes through `Localizable.xcstrings` / `InfoPlist.xcstrings`.

## CI & security

| Workflow | Runs on | What |
| -------- | ------- | ---- |
| `ci.yml` | push to `main`, PRs | Matrix **macOS 15 + macOS 26**: unit tests (JUnit + coverage artifacts), Debug build (warnings as errors), launch smoke test, Core Audio API smoke test (best effort). Then an ad-hoc release DMG + SHA-256. |
| `codeql.yml` | push, PRs, weekly | CodeQL `security-extended` for Swift and for the workflows themselves. |
| `release.yml` | tags `vX.Y.Z` | Tests → Developer ID signing (temporary keychain) → notarization (API key) → provenance attestation → **draft** release. |
| `dependabot.yml` | weekly | Updates the SHA-pinned actions (and Swift packages, if any are added). |

Built in: read-only default token, per-job permissions, actions pinned to commit SHAs, `persist-credentials: false`,
no `pull_request_target`, no event data interpolated into scripts, signing secrets only in the protected `release` environment.

Local equivalents: `Scripts/test-core.sh`, `Scripts/smoke-launch.sh <app>`, `Scripts/ci-api-smoke.sh`, `Scripts/build-release.sh`.

### When creating the GitHub repository
1. **Private** repo; push `main`.
2. Settings → Actions → General: workflow permissions **Read repository contents**; don't allow Actions to create/approve PRs;
   require approval for workflows from outside collaborators.
3. Settings → Code security: enable **Dependabot alerts + security updates**, **secret scanning + push protection**, **code scanning** (the CodeQL workflow).
4. Branch protection / ruleset on `main`: require PRs, the `Test & build (macos-15)`, `Test & build (macos-26)` and CodeQL checks; block force pushes.
5. Environment **`release`**: required reviewer(s), deployment restricted to tags `v*`; add the secrets and variables listed in `release.yml`.
6. Tag protection / ruleset for `v*` tags (only maintainers can create them).
