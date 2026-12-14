import AudioHAL
import CoreAudio
import ProcessMonitor
import SilensDSP

/// One adjusted app: its tap, its aggregate (while the app runs) and the DSP state. Confined to the engine's queue.
///
/// Phases and transitions (spec F2):
///
///     (none) ──gain/pan/mute──▶ handoff ──audio seen / 0.3 s──▶ active ──100 %──▶ restoring ──fade──▶ releasing ──fade──▶ (none)
///                                                               ▲  │ app quits (macOS 26+)
///                                                   relaunch    │  ▼
///                                                               dormant
///
/// **Mute is a gain of 0 inside `active`**: the aggregate keeps running and the replay fades out and back in. A tap's
/// mute behaviour is never switched to mute or unmute: every switch of `kAudioTapPropertyDescription` while the app
/// plays lets a few milliseconds of its direct output through, a dry pop against silence (spike `poptest`,
/// 2026-12-13). Switches happen only where the app is audible anyway (handoff, release) or gone (dormant).
///
/// Handoff: the tap starts **unmuted** with the replay at gain 0, so the app keeps playing by itself; it is
/// switched to `mutedWhenTapped` once the tap has proven it receives audio (or after 0.3 s when permission is known to
/// be granted, or when the app is to be muted — a silent tap mutes it just as well). Without permission the tap only
/// sees digital silence — muting a gain-adjusted app then would silence it, so that never happens.
///
/// A remembered permission can be stale (revoked since). Until a tap has delivered audio in this run, an active
/// session keeps checking: if the app plays but the tap stays digitally silent for `deniedAfter`, the session
/// falls back to a handoff (tap unmuted: the app is heard again) and reports silent playback. A muted app stays muted.
final class TapSession {
    enum Phase: Equatable {
        case handoff(since: ContinuousClock.Instant, playingSilentSince: ContinuousClock.Instant?)
        case active
        /// Back to 100 %: the replay fades to unity first, so the hand-back happens at the app's own level.
        case restoring(until: ContinuousClock.Instant)
        case releasing(until: ContinuousClock.Instant)
        /// The app quit (macOS 26+): tap kept, always muted, no aggregate. A relaunch rejoins the tap by itself
        /// and starts silent instead of loud; Silens then rebuilds and fades in.
        case dormant(since: ContinuousClock.Instant)
    }

    static let dormantLifetime: Duration = .seconds(30 * 60)

    static let handoffDelay: Duration = .milliseconds(300)
    static let fadeOut: Duration = .milliseconds(120)
    /// How long a tapped app may play while the tap sees only digital silence before we suspect denied permission.
    static let deniedAfter: Duration = .seconds(3)

    let identity: AppIdentity
    private(set) var phase: Phase
    private(set) var tap: ProcessTap
    private(set) var aggregate: TapAggregate?
    let dsp: DSPHandle
    var desired: AppVolume
    /// Active but unverified: when the app started playing while the tap delivered only silence.
    private var activeSilentSince: ContinuousClock.Instant?
    /// Passed to every aggregate this session builds: its IO stopped abnormally.
    private let onIOStopped: @Sendable () -> Void

    private init(identity: AppIdentity, tap: ProcessTap, phase: Phase, desired: AppVolume,
                 onIOStopped: @escaping @Sendable () -> Void) {
        self.identity = identity
        self.onIOStopped = onIOStopped
        self.tap = tap
        self.phase = phase
        self.desired = desired
        dsp = DSPHandle(pointer: silens_dsp_create(48_000))
    }

    deinit {
        aggregate?.destroy()   // IOProc first, then the DSP state it reads
        tap.destroy()
        silens_dsp_destroy(dsp.pointer)
    }

    var processes: [AudioObjectID] { tap.processes }
    var outputDeviceID: AudioObjectID? { aggregate?.outputDeviceID }
    var sampleRate: Double? { aggregate?.sampleRate }

    var state: TapState {
        switch phase {
        case .handoff: .waitingForAudio
        case .active: desired.muted ? .muted : .active
        case .restoring, .releasing: .releasing
        case .dormant: .muted
        }
    }

    var canGoDormant: Bool { tap.restoresProcesses }

    /// The app's processes are gone: keep a muted tap waiting for the relaunch.
    func goDormant(now: ContinuousClock.Instant) throws(TapError) {
        try tap.setMute(.muted)
        dropAggregate()
        phase = .dormant(since: now)
    }

    func isExpired(now: ContinuousClock.Instant) -> Bool {
        if case .dormant(let since) = phase { return now - since >= Self.dormantLifetime }
        return false
    }

    // MARK: Creation

    /// Every adjustment, mute included, starts with a handoff: the app is only muted at the tap once the replay
    /// can take over (or, for mute, once the tap has run — its mute only holds after it was read in an aggregate).
    static func handoff(_ identity: AppIdentity, processes: [AudioObjectID], desired: AppVolume,
                        now: ContinuousClock.Instant,
                        onIOStopped: @escaping @Sendable () -> Void = {}) throws(TapError) -> TapSession {
        let session = TapSession(identity: identity, tap: try ProcessTap(processes: processes, mute: .unmuted),
                                 phase: .handoff(since: now, playingSilentSince: nil), desired: desired,
                                 onIOStopped: onIOStopped)
        silens_dsp_set_current_gain(session.dsp.pointer, 0)
        silens_dsp_set_gain(session.dsp.pointer, 0)      // replay silent until the tap mutes the app
        silens_dsp_set_pan(session.dsp.pointer, desired.pan)
        try session.buildAggregate()                    // the session's deinit cleans up on failure
        return session
    }

    // MARK: Transitions (all synchronous; timed steps are deadlines checked by `tick`)

    /// Applies a new desired setting. Returns false if the session should be dropped (back to untapped now).
    /// `permissionGranted`: whether muting an app is known to be safe (its tap will deliver real audio).
    func apply(_ volume: AppVolume, permissionGranted: Bool, now: ContinuousClock.Instant) throws(TapError) -> Bool {
        desired = volume
        switch (phase, volume.mode) {
        case (.releasing, _):
            return true   // finish the release first; the engine re-creates afterwards if needed

        case (.dormant, .untapped):
            return false
        case (.dormant, .full) where volume.muted:
            // Relaunched and muted: the restored tap already mutes it, and reading it keeps it muted. No mute
            // switch (it would pop); the replay stays silent.
            silens_dsp_set_current_gain(dsp.pointer, 0)
            setParameters(volume)
            try buildAggregate()
            enterActive()
        case (.dormant, .full) where permissionGranted:
            // Relaunched: the restored tap kept it silent; replay fades in. (If the permission turns out to be
            // stale, the active-phase check falls back to a handoff.)
            silens_dsp_set_current_gain(dsp.pointer, 0)
            setParameters(volume)
            try buildAggregate()
            try tap.setMute(.mutedWhenTapped)
            enterActive()
        case (.dormant, .full):
            // Permission unknown or likely denied: muting could silence the app. Prove the tap first.
            try tap.setMute(.unmuted)
            try enterHandoff(now: now, buildingAggregate: true)

        case (.handoff, .untapped):
            return false  // the app was never muted: dropping the tap is seamless
        case (.handoff, .full):
            silens_dsp_set_pan(dsp.pointer, volume.pan)   // gain stays 0 until the handoff completes

        case (.active, .untapped):
            silens_dsp_set_gain(dsp.pointer, 1)       // fade to the app's own level, then hand it back
            phase = .restoring(until: now + Self.fadeOut)
        case (.active, .full):
            setParameters(volume)                     // mute and unmute too: a fade, nothing else
        case (.restoring, .full):
            setParameters(volume)
            enterActive()
        case (.restoring, .untapped):
            break
        }
        return true
    }

    /// Advances timed phases. Returns false when the session is finished and should be dropped.
    /// `permissionGranted`: known or remembered; `verifyAudio`: no tap has delivered audio in this run yet, so an
    /// active session must still prove its tap works. `onAudio` reports audio seen; `onSilentPlayback` reports an app
    /// playing while its tap delivers only silence (permission likely denied).
    func tick(now: ContinuousClock.Instant, permissionGranted: Bool, verifyAudio: Bool, onAudio: () -> Void,
              onSilentPlayback: () -> Void) throws(TapError) -> Bool {
        switch phase {
        case .handoff(let since, let silentSince):
            if silens_dsp_take_signal_seen(dsp.pointer) {
                onAudio()
                try completeHandoff(tapHasAudio: true)
            } else if (permissionGranted || desired.muted) && now - since >= Self.handoffDelay {
                try completeHandoff(tapHasAudio: false)
            } else if DeviceLookup.isRunningOutput(tap.processes) {
                let start = silentSince ?? now
                if now - start >= Self.deniedAfter { onSilentPlayback() }
                phase = .handoff(since: since, playingSilentSince: start)
            } else {
                phase = .handoff(since: since, playingSilentSince: nil)
            }
        case .restoring(let until) where now >= until:
            try tap.setMute(.unmuted)                 // the app's own audio returns…
            silens_dsp_set_gain(dsp.pointer, 0)       // …while the replay fades out
            phase = .releasing(until: now + Self.fadeOut)
        case .releasing(let until) where now >= until:
            return false
        case .active where verifyAudio && aggregate != nil:
            if silens_dsp_take_signal_seen(dsp.pointer) {
                activeSilentSince = nil
                onAudio()
            } else if DeviceLookup.isRunningOutput(tap.processes) {
                let start = activeSilentSince ?? now
                activeSilentSince = start
                if now - start >= Self.deniedAfter {
                    onSilentPlayback()
                    // The remembered permission is stale: give the app its own audio back — unless it is muted,
                    // which a silent tap does just as well.
                    if !desired.muted {
                        engineLog.notice("\(self.identity.description): tap silent while playing, unmuting")
                        try tap.setMute(.unmuted)
                        try enterHandoff(now: now, buildingAggregate: false)
                    }
                }
            } else {
                activeSilentSince = nil
            }
        default:
            if aggregate != nil, silens_dsp_take_signal_seen(dsp.pointer) { onAudio() }
        }
        return true
    }

    var needsTicks: Bool {
        switch phase {
        case .handoff, .restoring, .releasing: true
        case .active: aggregate != nil
        case .dormant: false
        }
    }

    func update(processes: [AudioObjectID]) throws(TapError) {
        try tap.update(processes: processes)
    }

    /// Rebuilds the aggregate on another device or after a sample-rate change. The tap (and the app's mute) stays.
    func rebuild() throws(TapError) {
        guard aggregate != nil else { return }
        dropAggregate()
        silens_dsp_set_current_gain(dsp.pointer, 0)   // fade back in: no click after the gap
        try buildAggregate()
    }

    /// Teardown start (Silens quitting): the app's own audio returns while the replay fades out. The engine destroys
    /// the session after `fadeOut`.
    func beginRelease() {
        try? tap.setMute(.unmuted)
        silens_dsp_set_gain(dsp.pointer, 0)
    }

    // MARK: Helpers

    /// The tap takes over: from now on the app is heard only through the replay. A muted app with a tap that
    /// carries its audio fades out from its own level instead of stopping dead.
    private func completeHandoff(tapHasAudio: Bool) throws(TapError) {
        try tap.setMute(.mutedWhenTapped)
        if desired.muted && tapHasAudio { silens_dsp_set_current_gain(dsp.pointer, 1) }
        setParameters(desired)   // replay fades to the target while the app's direct output is muted
        enterActive()
    }

    private func enterActive() {
        activeSilentSince = nil
        phase = .active
    }

    /// Replay silent, app heard directly (the caller has unmuted the tap); wait for real tap audio.
    private func enterHandoff(now: ContinuousClock.Instant, buildingAggregate: Bool) throws(TapError) {
        silens_dsp_set_current_gain(dsp.pointer, 0)
        silens_dsp_set_gain(dsp.pointer, 0)
        silens_dsp_set_pan(dsp.pointer, desired.pan)
        _ = silens_dsp_take_signal_seen(dsp.pointer)
        if buildingAggregate { try buildAggregate() }
        activeSilentSince = nil
        phase = .handoff(since: now, playingSilentSince: nil)
    }

    private func setParameters(_ v: AppVolume) {
        silens_dsp_set_gain(dsp.pointer, v.muted ? 0 : v.gain)
        silens_dsp_set_pan(dsp.pointer, v.pan)
    }

    private func buildAggregate() throws(TapError) {
        guard let device = DeviceLookup.outputDevice(for: tap.processes) else {
            throw TapError(operation: "find output device", status: -1)
        }
        aggregate = try TapAggregate(output: device, tap: tap, dsp: dsp, onIOStopped: onIOStopped)
    }

    private func dropAggregate() {
        aggregate?.destroy()
        aggregate = nil
    }
}
