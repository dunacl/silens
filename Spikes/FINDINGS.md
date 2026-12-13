# Phase 0 — Spike findings

Test machine: MacBook Pro (Apple Silicon), **macOS 27.2.1**, Xcode 27.2, Swift 6.4.2. No Developer ID identity (ad-hoc signing).
macOS 15 (the deployment target) still needs a separate run on a 15.x machine or VM.

Tool: `Spikes/` package → `swift build`, then `.build/debug/spike <command>`; `Scripts/run-as-app.sh <command>` runs it as
`SilensSpike.app` (hardened runtime, own TCC identity).

| #  | Spike                     | Status          | Result |
| -- | ------------------------- | --------------- | ------ |
| 1  | Single-app tap round-trip | ✅ passed        | Firefox → aggregate (WH-1000XM4) → gain 0.5/1.0/0.2/1.6, pan L/R: all audible as expected, no crackles/dropouts. Start/end clicks fixed (see below). **30-min soak (2026-12-06, by ear)**: Firefox at 0.7, handoff, drift comp on — clean, no clicks/crackles/dropouts/echo. Log not captured (file missing), so overload count unknown. |
| 2  | Latency                   | ✅ accepted (estimate) | Accepted 2026-12-06 without loopback measurement. Estimated added latency from device properties = aggregate input path: **≈ 11 ms** (AIR 192 4), **27–30 ms** (MacBook speakers, WH-1000XM4). No A/V-sync complaints in spikes 1, 9 (video). Re-measure only if users report lip-sync issues. |
| 3  | Device change             | ✅ passed (by ear) | WH-1000XM4 ↔ MacBook speakers (+ others) while tapped at 0.5: audio resumed at 0.5 on each new device, no full-volume leak, no long silence, normal audio after exit. Rebuild timings not captured; spike 4 shows 34–370 ms per rebuild. |
| 4  | Sample-rate change        | ✅ passed        | MacBook speakers 48 → 44.1 → 96 → 48 kHz mid-stream: sounded right after each change. Change → audio back ≤ ~750 ms. See below. |
| 5  | Scale                     | ✅ passed        | 46 audio process objects, 5 tapped at once: Silens side 0.1 % of a core per tap; coreaudiod +7 % of one core (≈ 0.4 % of total CPU on 18 cores). No overloads. See below. |
| 6  | Crash / hang safety       | ✅ passed (by ear) | `kill -9` while tapped at 0.3: Firefox back to normal volume quickly (private taps die with the process). `kill -STOP`: tapped app silent while frozen (expected, documented limitation), resumes at 0.3 on `kill -CONT`, normal after exit. Nothing stuck. |
| 7  | UI sounds                 | ✅ answered      | `osascript -e beep` plays from **`systemsoundserverd`** (single long-lived process, no bundle ID shown) → tapping it for an independent alert volume is plausible. `afplay` appears as its own process with no bundle ID (path fallback needed). |
| 8  | Permissions / entitlements| ✅ answered      | As `SilensSpike.app` (ad-hoc, **hardened runtime, no entitlements**): capture works once granted → `com.apple.security.device.audio-input` **not needed**. Prompt + Settings section recorded (below). **Sandboxed: works** with only `com.apple.security.app-sandbox` (corrected 2026-12-06, see below). |
| 9  | Protected content         | ✅ passed        | Apple TV app (2026-12-06), tapped at 0.3 (1 process object, `com.apple.TV`): captured −10…−25 dBFS, output exactly −10.4 dB lower, heard "a bit quiet". Audio is **not** blocked or silenced. Title was an **Apple TV+ show (FairPlay-protected)**, confirmed by the user → DRM audio is tappable. Netflix/Disney+ in Safari untested. |
| 10 | Helper processes          | ✅ passed        | Vivaldi (3 objects: main + 2 helpers) and Safari (WebKit.GPU via responsible PID) stayed at 0.3 across new tabs / closed tabs (by ear). In-place tap update: new process joined in **4.2 ms**, captured level confirmed it. See below. |
| 11 | Clock drift               | ✅ closed (decision) | Both soak runs: Firefox and aggregate on the MacBook speakers → one clock, drift impossible (on: 30 min clean by ear; off: 42 s, 0 overloads). **Decided 2026-12-06**: drift compensation always on; each app's aggregate uses the device that app plays to (no cross-clock path in normal use); "app pinned to another device" checked in Phase 3. |
| 12 | Permission detection      | ✅ answered      | Denied: tap + aggregate creation **succeed**, IOProc runs, input is digital silence (−inf). Granted: −4.8 dBFS. → Detect only via silence while another process plays; undeterminable otherwise. Previously: From the terminal: GRANTED (terminal already holds the permission; no prompt). Must re-run as `.app` with permission denied / not asked. |

## Details (2026-12-04)

### Output devices (spike 2, F3)
| Device | Format | Output latency (props) | Virtual main volume |
| ------ | ------ | ---------------------- | ------------------- |
| MacBook Pro speakers | 48 kHz 2 ch | 27.3 ms | yes |
| WH-1000XM4 (Bluetooth, headset/HFP mode while Teams holds the mic) | **16 kHz 1 ch** | 30.0 ms | yes |
| AIR 192 4 (USB) | 48 kHz 2 ch | 11.2 ms | **no** |
| ASUS VG27W (DisplayPort) | 48 kHz 2 ch | 24.5 ms | **no** |

- Confirms the plan: two of four devices have no settable volume → the master slider must hide.
- Bluetooth headsets can drop to **mono 16 kHz**: the render path must handle 1-channel output (fixed in the spike: L+R mixdown).
- The aggregate delivers tap input already **resampled to the output rate** (320 in / 320 out frames per callback at 16 kHz while the tap format is 48 kHz).
- First aggregate creation on the Bluetooth device took **3.8 s** (cold); the next one took **15 ms**. Watch this in spike 3 (device change target ≤ 1 s).

### Helper-process grouping (spike 10)
- **Parent PID is not enough**: `com.apple.WebKit.GPU` (audio for Safari / any WebKit app) has PPID 1.
- **Responsible PID resolves it**: `responsibility_get_pid_responsible_for_pid` (private libsystem SPI, `dlsym`) maps WebKit.GPU → Outlook,
  Teams helpers → Teams, Vivaldi helpers → Vivaldi. Note the symbol name: `responsibility_get_pid_for_pid` does not exist.
- Bundle-ID prefix also groups Electron/Chromium helpers (`com.microsoft.teams2.*`, `com.vivaldi.Vivaldi.helper`).
- **Decided 2026-12-04**: use the private function with fallback — responsible PID (`dlsym`, if present) → parent chain → bundle-ID prefix;
  without it, WebKit.GPU stays ungrouped (shown as "WebKit"). Each WebKit app gets its own WebKit.GPU process, so grouping is per app.
- **Browsers (2026-12-06, by ear)**: Vivaldi tapped as 3 process objects (main + 2 `.helper`), Safari as 1 `com.apple.WebKit.GPU` (owner found via
  responsible PID). Playing, opening a second tab with a video and closing the first: everything stayed at 0.3 the whole time.
  **No process-list change happened** — new tabs reuse the existing audio processes (Chromium audio service / one WebKit.GPU per app).
  Firefox plays from its main process (no helpers).
- **In-place update (2026-12-06)**: tapped one `afplay` (−57 dBFS noise), started a second (−27 dBFS) → poll found it, `kAudioTapPropertyDescription`
  set with the new process list: **noErr in 4.2 ms**; captured level rose −57 → −27 dBFS within the next second, no rebuild, no overload.
  Not verified by ear: that the joining process is also muted (no doubled audio). Expected from `mutedWhenTapped`; check once in Phase 3.

### Silent streams (context for F1's indicator)
- Teams `modulehost` shows output **and** input running while idle — the "playing" indicator will show for Teams; accepted per F1.

### Gain smoothing & start/exit clicks (spike 1, 2026-12-04)
- First run (per-buffer linear ramp ≈ 7 ms, hard start/exit): clean gain/pan changes, but **clicks at start and end**.
- After switching to a **one-pole smoother (τ ≈ 15 ms, per sample)**, all three start/exit modes were reported clean:
  `hard` (mute at tap creation, tear down directly), `fade` (replay fades in from 0), `handoff`.
- Likely cause of the first clicks: level jumps (1.0 → 0.5 in one short buffer at start; right-only pan → full stereo at exit).
- `handoff` works: changing `muteBehavior` on a live tap via `kAudioTapPropertyDescription` returns noErr and takes effect.
  **Adopted for the app**: create tap unmuted, start replay at 0, after ~0.3 s set muted + fade in; on exit, unmute + fade out (~120 ms), then destroy.

### Sample-rate changes (spike 4, 2026-12-04)
- The rate-change notification arrives **~380 ms after** the change (consistent across 3 changes). During that window the old aggregate keeps running.
- Rebuild: 34 ms (→ 44.1 kHz), ~350 ms (→ 96 kHz, → 48 kHz). Worst case change → correct audio ≈ 750 ms.
- **One change fires several notifications** (up to 3). Without coalescing this caused a second, 371 ms rebuild.
  Fix (adopted): remember the rate the aggregate was built for; ignore notifications where the rate hasn't changed.
- Bluetooth WH-1000XM4 supports only 16 kHz / 44.1 kHz, but **setting 96 kHz / 48 kHz returned no error** and audio sounded wrong.
  Silens never sets device rates, so this only matters for test design; validate against `kAudioDevicePropertyAvailableNominalSampleRates`.

### Load (spike 5, 2026-12-04)
- Setup: 6 `afplay` processes playing near-silent noise (−57 dBFS); 5 tapped simultaneously (one `spike` process each, gain 1.0, 30 s) on MacBook speakers, 48 kHz / 512 frames.
- `spike` processes: **0.1 % of one core each** (`top`). All five: 93–94 callbacks/s (= 48000/512), 0 overloads, 0 frame mismatches.
- coreaudiod: **4.8–5.1 %** of one core with the 6 processes untapped → **~12 %** with 5 tapped: about **+1.4 % of a core per tap**.
- Spike bug found on the way: with stdin at EOF (background run), `FileHandle.readabilityHandler` fires in a loop → 91 % CPU per process.
  Fixed (clear the handler on empty read). Lesson for the app: no stdin, but beware any always-readable source on a run loop.
- Not yet measured: a single process owning 5 aggregates (the real app shape), and Instruments allocation check on the IO thread (Phase 3).

### Permissions as an app (spikes 8 & 12, 2026-12-04)
- Run through LaunchServices as `SilensSpike.app` (own TCC identity). First run: prompt shown, user **denied**; second run after enabling in System Settings: granted.
- Denied ⇒ no error anywhere (`AudioHardwareCreateProcessTap`, `AudioHardwareCreateAggregateDevice`, `AudioDeviceStart` all noErr; 751 callbacks), input = **digital silence**.
- First (prompting) run: main thread stalled ~1.5 s (latency report delayed) — likely while the prompt was up. The app's first tap must not block the UI.
- Output was the AIR 192 4 (has inputs): aggregate input had **2 streams** (device input + tap). Spike reads the last one as the tap; the denied run's silence supports that. Explicit check (play into the AIR input while tapping a silent app) moved to Phase 3.

### App Sandbox (spike 8, 2026-12-06) — CORRECTED
- `SANDBOX=1 Scripts/run-as-app.sh probe` signs with `com.apple.security.app-sandbox`.
- First two sandboxed runs showed 0 callbacks and were wrongly read as "sandbox blocks the IOProc". Both had **nothing playing**
  ("some other process running output: false"); see "IOProc idles" below — that, not the sandbox, explains 0 callbacks.
- Re-run with Firefox playing: sandbox + `device.audio-input` → captured (−12.0 dBFS, 470 callbacks); **sandbox only** → captured (−12.6 dBFS, 470 callbacks).
- **Conclusion: taps + private aggregates work in the App Sandbox with no extra entitlement.** An App Store build is technically possible
  (the private responsibility function from spike 10 would still have to go).
- Side observation: in today's app runs, aggregate start on the **idle MacBook speakers took 2.6–3.2 s** (vs 13–20 ms on 2026-12-04 and on the
  AIR 192). Same cold-start pattern as the first Bluetooth aggregate (3.8 s). → The app must create taps/aggregates off the main thread and
  never block the UI on them (already in the concurrency model: `TapEngine` actor).

### Permission prompt (spike 8, 2026-12-06, macOS 27.2.1, Spanish UI)
- After `tccutil reset AudioCapture cl.hint.Silens.spike`, the prompt reads: **"SilensSpike.app solicita acceso para grabar el audio del sistema."**
  followed by our `NSAudioCaptureUsageDescription` **verbatim** ("Silens spike: tap app audio to test per-app volume."); buttons "No permitir" / "Permitir".
- System Settings lists the app under Privacy & Security → *Grabación de audio del sistema y pantalla* → **"Sólo grabación de audio del sistema"**
  (System Audio Recording Only) — not the screen-recording group.
- **The prompt is raised when the aggregate starts, and that call blocks until the user answers**: tap creation 46 ms (no prompt);
  "aggregate … started in **34767 ms**" = time the prompt was on screen. → first tap strictly off the main thread; UI shows a "waiting for permission" state.
- Usage-description text is user-facing copy → write it carefully and localize it (`InfoPlist.strings`).

### IOProc idles while the tapped processes are silent (2026-12-06)
- Tapping idle Safari (WebKit.GPU, not running output): aggregate "started" in 8.7 ms, then **0 callbacks/s** for the whole run.
- Drift-off soak log: 0 callbacks/s for the first 22 s, then 94/s once Firefox played — same effect.
- Once running, the IOProc keeps running through silence (afplay test: 94/s with −inf input after playback ended).
- Consequences:
  - Good: an adjusted-but-idle app costs ~nothing (no IO cycles).
  - Permission inference (§4 of the plan) only works while a **tapped** process is playing; 0 callbacks means "unknown", not "denied".
  - Phase 3 check: when an idle tapped app starts playing, no lost first buffer / click / unmuted blip at playback start.

### Mute pop (`spike poptest <bundle-id> [variant]`, 2026-12-13)
- Symptom: dry, static-like pop on every mute and unmute of an adjusted app (VLC → AIR 192 4).
- Probe: creating/destroying an aggregate on the AIR changes nothing on the device (buffer 512, rate, streams; no stop/restart).
- By ear, app muted throughout, silent replay: (1) aggregate create/destroy, no mute changes ✔ silent; (2) `CATapMuted` ↔
  `mutedWhenTapped` with the aggregate running ✘ pop every switch; (3) the shipped sequence ✘; (4) the same with 100 ms
  between steps ✘ smaller pop.
- → Switching a tap's mute behaviour while the app plays leaks a few ms of the direct output. Mute is now a replay gain of 0.
