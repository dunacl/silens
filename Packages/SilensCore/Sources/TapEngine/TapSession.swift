import AudioHAL
import CoreAudio
import ProcessMonitor
import SilensDSP

/// One adjusted app: its tap, maybe an aggregate, and the DSP state. Confined to the engine's queue.
///
/// Phases and transitions (spec F2):
///
///     (none) ──mute──▶ muteOnly ◀──fade done── muting ◀──mute── active
///        │                │  ▲                                  ▲  │
///        │ gain/pan       │  └────────────── mute ──────┐       │  │ unity
///        ▼                ▼ gain/pan (reuse muted tap)  │       │  ▼
///     handoff ──audio seen / 0.3 s──▶ active ───────────┘   releasing ──fade done──▶ (none)
///
/// Handoff: the tap starts **unmuted** with the replay at gain 0, so the app keeps playing by itself; it is
/// switched to `mutedWhenTapped` while the replay fades in only once the tap has proven it receives audio
/// (or, when permission is already known to be granted, after 0.3 s). Without permission the tap only sees
/// digital silence — muting then would silence the app, so it never happens.
///
/// A remembered permission can be stale (revoked since). Until a tap has delivered audio in this run, an active
/// session keeps checking: if the app plays but the tap stays digitally silent for `deniedAfter`, the session
/// falls back to a handoff (tap unmuted: the app is heard again) and reports silent playback.
final class TapSession {
    enum Phase: Equatable {
        case muteOnly
        case handoff(since: ContinuousClock.Instant, playingSilentSince: ContinuousClock.Instant?)
        case active
        case muting(until: ContinuousClock.Instant)
        case releasing(until: ContinuousClock.Instant)
        /// The app quit (macOS 26+): tap kept, always muted, no aggregate. A relaunch rejoins the tap by itself
        /// and starts silent instead of loud; Silens then rebuilds and fades in.
        case dormant(since: ContinuousClock.Instant)
        /// Mute from untapped: a tap's mute only takes effect once the tap has been started inside an aggregate
        /// (listening test 2026-12-06, spike `mutetest`: created-muted ✘, switched-to-muted ✘, primed ✔). Run a silent
        /// aggregate until the IOProc has called back, then drop it; `CATapMuted` then holds without a reader.
        case priming(since: ContinuousClock.Instant)
    }

    static let primeDuration: Duration = .milliseconds(100)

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

    private init(identity: AppIdentity, tap: ProcessTap, phase: Phase, desired: AppVolume) {
        self.identity = identity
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
        case .muteOnly: .muted
        case .handoff: .waitingForAudio
        case .active: desired.muted ? .muted : .active
        case .muting: .muted
        case .releasing: .releasing
        case .dormant: .muted
        case .priming: .muted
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

    static func mute(_ identity: AppIdentity, processes: [AudioObjectID], desired: AppVolume,
                     now: ContinuousClock.Instant) throws(TapError) -> TapSession {
        let session = TapSession(identity: identity, tap: try ProcessTap(processes: processes, mute: .muted),
                                 phase: .priming(since: now), desired: desired)
        silens_dsp_set_current_gain(session.dsp.pointer, 0)
        silens_dsp_set_gain(session.dsp.pointer, 0)      // the priming aggregate plays nothing
        try session.buildAggregate()
        return session
    }

    static func handoff(_ identity: AppIdentity, processes: [AudioObjectID], desired: AppVolume,
                        now: ContinuousClock.Instant) throws(TapError) -> TapSession {
        let session = TapSession(identity: identity, tap: try ProcessTap(processes: processes, mute: .unmuted),
                                 phase: .handoff(since: now, playingSilentSince: nil), desired: desired)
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

        case (.priming, .untapped):
            return false
        case (.priming, .muteOnly):
            break
        case (.priming, .full):
            // Already inside a running aggregate: let it read the tap and fade the replay in.
            try tap.setMute(.mutedWhenTapped)
            setParameters(volume)
            enterActive()

        case (.dormant, .untapped):
            return false
        case (.dormant, .muteOnly):
            phase = .muteOnly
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
        case (.handoff, .muteOnly):
            try tap.setMute(.muted)
            dropAggregate()
            phase = .muteOnly
        case (.handoff, .full):
            silens_dsp_set_pan(dsp.pointer, volume.pan)   // gain stays 0 until the handoff completes

        case (.muteOnly, .untapped):
            return false
        case (.muteOnly, .muteOnly):
            break
        case (.muteOnly, .full):
            // The tap already mutes the app: wrap it in an aggregate and fade the replay in.
            silens_dsp_set_current_gain(dsp.pointer, 0)
            setParameters(volume)
            try buildAggregate()
            try tap.setMute(.mutedWhenTapped)   // now read by the aggregate
            enterActive()

        case (.active, .untapped), (.muting, .untapped):
            try tap.setMute(.unmuted)                 // the app's own audio returns…
            silens_dsp_set_gain(dsp.pointer, 0)       // …while the replay fades out
            phase = .releasing(until: now + Self.fadeOut)
        case (.active, .muteOnly):
            silens_dsp_set_gain(dsp.pointer, 0)       // smooth mute, then drop the aggregate
            phase = .muting(until: now + Self.fadeOut)
        case (.active, .full):
            setParameters(volume)
        case (.muting, .full):
            setParameters(volume)
            enterActive()
        case (.muting, .muteOnly):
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
                try completeHandoff()
            } else if permissionGranted && now - since >= Self.handoffDelay {
                try completeHandoff()
            } else if DeviceLookup.isRunningOutput(tap.processes) {
                let start = silentSince ?? now
                if now - start >= Self.deniedAfter { onSilentPlayback() }
                phase = .handoff(since: since, playingSilentSince: start)
            } else {
                phase = .handoff(since: since, playingSilentSince: nil)
            }
        case .priming(let since) where now - since >= Self.primeDuration && silens_dsp_callbacks(dsp.pointer) > 0:
            dropAggregate()   // the tap stays muted (CATapMuted) from now on
            phase = .muteOnly
        case .muting(let until) where now >= until:
            try tap.setMute(.muted)   // stays muted without a reader
            dropAggregate()
            phase = .muteOnly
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
                    // The remembered permission is stale: give the app its own audio back.
                    engineLog.notice("\(self.identity.description, privacy: .public): tap silent while playing, unmuting")
                    onSilentPlayback()
                    try tap.setMute(.unmuted)
                    try enterHandoff(now: now, buildingAggregate: false)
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
        case .handoff, .muting, .releasing, .priming: true
        case .muteOnly, .active: aggregate != nil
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

    private func completeHandoff() throws(TapError) {
        if desired.mode == .muteOnly {
            try tap.setMute(.muted)
            dropAggregate()
            phase = .muteOnly
        } else {
            try tap.setMute(.mutedWhenTapped)
            setParameters(desired)   // replay fades in from 0 while the app's direct output is muted
            enterActive()
        }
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
        aggregate = try TapAggregate(output: device, tap: tap, dsp: dsp)
    }

    private func dropAggregate() {
        aggregate?.destroy()
        aggregate = nil
    }
}
