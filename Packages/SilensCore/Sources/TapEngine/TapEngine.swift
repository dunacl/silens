import AudioHAL
import CoreAudio
import Dispatch
import Foundation
import ProcessMonitor

/// Applies per-app volume by tapping apps (spec F2; docs/audio-engine.md).
///
/// Reconciles *desired* (the apps that exist × the user's `VolumeBook`) with *actual* (sessions).
/// Runs on its own serial dispatch queue (custom executor): Core Audio creation calls block — a cold aggregate start
/// takes up to ~4 s, the first one waits on the permission prompt — and must not block Swift's cooperative pool.
/// Transitions never `await` midway, so actor reentrancy can't interleave two changes to one session.
public actor TapEngine {
    private let queue = DispatchSerialQueue(label: "cl.hint.Silens.TapEngine", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public nonisolated let status: AsyncStream<EngineStatus>
    private let continuation: AsyncStream<EngineStatus>.Continuation

    private var sessions: [AppIdentity: TapSession] = [:]
    private var apps: [AppIdentity: AudioApp] = [:]
    private var volumes = VolumeBook()
    private var failures: [AppIdentity: (message: String, at: ContinuousClock.Instant)] = [:]
    private var starting: Set<AppIdentity> = []
    private var permission: CapturePermission
    /// A tap delivered real audio in this run. Until then a remembered `.granted` may be stale (revoked since).
    private var permissionVerified = false
    private var shuttingDown = false
    private var lastPublished: EngineStatus?

    private var ticker: Task<Void, Never>?
    private var deviceWatchers: [Task<Void, Never>] = []
    private var rateWatchers: [AudioObjectID: Task<Void, Never>] = [:]
    /// Per adjusted app: the process objects watched for `kAudioProcessPropertyDevices` changes (the app switching
    /// its own output device), and the watching tasks.
    private var appDeviceWatchers: [AppIdentity: (objects: [AudioObjectID], tasks: [Task<Void, Never>])] = [:]

    static let retryAfter: Duration = .seconds(5)
    /// After wake or a return to this user session, devices settle before aggregates are rebuilt.
    static let settleAfterWake: Duration = .seconds(1)
    /// At most one rebuild per app this often after its IO stopped abnormally (no rebuild loops).
    static let ioStopRebuildInterval: Duration = .seconds(2)
    private var lastIOStopRebuild: [AppIdentity: ContinuousClock.Instant] = [:]

    /// - Parameter permissionGranted: remembered from a previous launch (a tap once delivered audio).
    ///   Lets the handoff finish after 0.3 s instead of waiting for the app's first sound.
    public init(permissionGranted: Bool = false) {
        permission = permissionGranted ? .granted : .unknown
        (status, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: Public API

    /// Sets the world: the apps that currently exist and the user's settings. Cheap when nothing structural changes
    /// (slider drags only update the kernel's atomics).
    public func apply(apps: [AudioApp], volumes: VolumeBook) {
        guard !shuttingDown else { return }
        self.apps = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.volumes = volumes
        startWatchingDevicesIfNeeded()
        reconcile()
    }

    // MARK: Sleep, wake and user sessions

    /// The Mac is going to sleep. Logged only: the HAL stops all IO by itself.
    public func systemWillSleep() {
        engineLog.notice("system going to sleep")
    }

    /// The Mac woke: devices may have been reset or re-enumerated (USB), so every aggregate is rebuilt once
    /// devices have settled. Costs adjusted apps a short fade-in right after wake.
    public func systemDidWake() async {
        engineLog.notice("system woke")
        try? await Task.sleep(for: Self.settleAfterWake)
        rebuildAll(reason: "after wake")
    }

    /// Fast user switching: another user's session is now on screen. Logged only.
    public func sessionDidResignActive() {
        engineLog.notice("user session inactive (another user is active)")
    }

    /// Back to this user's session: rebuild every aggregate, as after wake.
    public func sessionDidBecomeActive() async {
        engineLog.notice("user session active again")
        try? await Task.sleep(for: Self.settleAfterWake)
        rebuildAll(reason: "after returning to this user session")
    }

    private func rebuildAll(reason: String) {
        guard !shuttingDown else { return }
        let now = ContinuousClock.now
        let rebuilding = sessions.filter { $0.value.outputDeviceID != nil }
        engineLog.notice("\(reason): rebuilding \(rebuilding.count) aggregate(s)")
        for (id, session) in rebuilding {
            do { try session.rebuild() } catch { fail(id, error, now: now) }
        }
        updateWatchers()
        publish()
    }

    /// An aggregate's IO stopped abnormally: rebuild that app's aggregate (on the device it now plays to).
    private func ioStopped(_ id: AppIdentity) {
        guard !shuttingDown, let session = sessions[id], session.outputDeviceID != nil else { return }
        let now = ContinuousClock.now
        if let last = lastIOStopRebuild[id], now - last < Self.ioStopRebuildInterval { return }
        lastIOStopRebuild[id] = now
        engineLog.notice("\(id.description): IO stopped, rebuilding")
        do { try session.rebuild() } catch { fail(id, error, now: now) }
        updateWatchers()
        publish()
    }

    /// Releases every app (Silens quitting): apps get their own audio back while the replay fades out, then every
    /// tap and aggregate is destroyed. Later `apply` calls are ignored.
    public func shutdown() async {
        guard !shuttingDown else { return }
        shuttingDown = true
        ticker?.cancel()
        ticker = nil
        for session in sessions.values { session.beginRelease() }
        if !sessions.isEmpty { try? await Task.sleep(for: TapSession.fadeOut) }
        sessions.removeAll()   // deinit: IOProc and aggregate first, then the tap
        for t in deviceWatchers + Array(rateWatchers.values) + appDeviceWatchers.values.flatMap(\.tasks) { t.cancel() }
        appDeviceWatchers.removeAll()
        deviceWatchers.removeAll()
        rateWatchers.removeAll()
        publish()
        continuation.finish()
    }

    public var currentStatus: EngineStatus { makeStatus() }

    /// Diagnostics/tests: whether the app's session currently runs an aggregate (every live session does; dormant ones don't).
    public func hasAggregate(_ id: AppIdentity) -> Bool { sessions[id]?.outputDeviceID != nil }

    /// Diagnostics/tests: the output device the app's aggregate plays to, if it has one.
    public func aggregateOutputDevice(_ id: AppIdentity) -> AudioObjectID? { sessions[id]?.outputDeviceID }

    /// Tests: the tap's mute behaviour. Muting and unmuting must never change it (a switch pops).
    func tapMuteBehavior(_ id: AppIdentity) -> CATapMuteBehavior? { sessions[id]?.tap.mute }

    /// Tests: the app's aggregate device, to tell a rebuilt aggregate from the old one.
    func aggregateObjectID(_ id: AppIdentity) -> AudioObjectID? { sessions[id]?.aggregate?.id }

    /// Diagnostics/tests: the sample rate the app's aggregate was built at, if it has one.
    public func aggregateSampleRate(_ id: AppIdentity) -> Double? { sessions[id]?.sampleRate }

    // MARK: Reconcile

    private func reconcile() {
        let now = ContinuousClock.now

        // A failure only matters while the app runs and still wants a tap (else: stale badge, endless retries).
        for id in failures.keys where apps[id] == nil || volumes[id].mode == .untapped { failures[id] = nil }

        // Apps that are gone (all processes exited): keep a muted tap for the relaunch where the OS supports it
        // (macOS 26+); otherwise drop the session — nothing is playing.
        for (id, session) in sessions where apps[id] == nil {
            if case .dormant = session.phase {
                if session.isExpired(now: now) || volumes[id].mode == .untapped { sessions[id] = nil }
                continue
            }
            // Dormant taps keep the relaunched app muted: only safe when its tap will deliver audio (or it's muted anyway).
            let volume = volumes[id]
            if session.canGoDormant, volume.mode == .full, volume.muted || permission == .granted {
                do { try session.goDormant(now: now) } catch { sessions[id] = nil }
            } else {
                sessions[id] = nil
            }
        }

        for (id, app) in apps {
            let volume = volumes[id]
            do {
                if let session = sessions[id] {
                    if case .releasing = session.phase {} else { try session.update(processes: app.processObjects) }
                    if !(try session.apply(volume, permissionGranted: permission == .granted, now: now)) {
                        sessions[id] = nil
                    }
                    failures[id] = nil
                } else if volume.mode != .untapped, !app.processObjects.isEmpty, canRetry(id, now: now) {
                    create(id, app: app, volume: volume, now: now)
                }
            } catch {
                fail(id, error, now: now)
            }
        }
        // Settings removed for a running app (reset): handled above via `.unity`.
        updateWatchers()
        scheduleTicks()
        publish()
    }

    private func create(_ id: AppIdentity, app: AudioApp, volume: AppVolume, now: ContinuousClock.Instant) {
        starting.insert(id)
        publish()   // show "starting" before a call that may block on the permission prompt
        defer { starting.remove(id) }
        do {
            if volume.mode == .full {
                sessions[id] = try TapSession.handoff(id, processes: app.processObjects, desired: volume, now: now,
                                                      onIOStopped: { [weak self] in Task { await self?.ioStopped(id) } })
            }
            failures[id] = nil
        } catch {
            fail(id, error, now: now)
        }
    }

    private func fail(_ id: AppIdentity, _ error: TapError, now: ContinuousClock.Instant) {
        engineLog.error("\(id.description): \(error.description)")
        sessions[id] = nil
        failures[id] = (error.description, now)
    }

    private func canRetry(_ id: AppIdentity, now: ContinuousClock.Instant) -> Bool {
        guard let f = failures[id] else { return true }
        return now - f.at >= Self.retryAfter
    }

    // MARK: Ticks (handoff, fades, permission inference, retries)

    private func scheduleTicks() {
        let needed = sessions.values.contains(where: \.needsTicks) || !failures.isEmpty
        if needed, ticker == nil {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                    await self?.tick()
                }
            }
        } else if !needed {
            ticker?.cancel()
            ticker = nil
        }
    }

    private func tick() {
        let now = ContinuousClock.now
        var changed = false
        for (id, session) in sessions {
            do {
                let before = session.state
                let keep = try session.tick(
                    now: now, permissionGranted: permission == .granted, verifyAudio: !permissionVerified,
                    onAudio: { [self] in
                        permissionVerified = true
                        if permission != .granted { permission = .granted; changed = true }
                    },
                    onSilentPlayback: { [self] in
                        // Also downgrades a remembered (unverified) grant: the user may have revoked it.
                        if !permissionVerified, permission != .likelyDenied { permission = .likelyDenied; changed = true }
                    })
                if !keep { sessions[id] = nil; changed = true }
                if session.state != before { changed = true }
            } catch {
                fail(id, error, now: now)
                changed = true
            }
        }
        if !failures.isEmpty {
            // Retry failed apps after the back-off.
            if failures.contains(where: { now - $0.value.at >= Self.retryAfter }) {
                reconcile()
                return
            }
        }
        if changed {
            // A finished release may need a new session (e.g. the user changed the volume mid-fade).
            reconcile()
        } else {
            scheduleTicks()
        }
    }

    // MARK: Devices

    private func startWatchingDevicesIfNeeded() {
        guard deviceWatchers.isEmpty else { return }
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            guard let changes = try? AudioObject.system.changes(of: .global(selector)) else { continue }
            deviceWatchers.append(Task { [weak self] in
                for await _ in changes {
                    try? await Task.sleep(for: .milliseconds(30))   // coalesce bursts
                    await self?.devicesChanged()
                }
            })
        }
    }

    /// Default output changed or a device appeared/disappeared: move aggregates to the device each app now uses.
    private func devicesChanged() {
        let now = ContinuousClock.now
        for (id, session) in sessions {
            guard let current = session.outputDeviceID else { continue }
            let wanted = DeviceLookup.outputDevice(for: session.processes)?.id
            let alive = (try? AudioObject.system.devices().contains { $0.id == current }) ?? false
            guard wanted != current || !alive else { continue }
            engineLog.notice("\(id.description): output device changed, rebuilding")
            do { try session.rebuild() } catch { fail(id, error, now: now) }
        }
        updateWatchers()
        publish()
    }

    /// Rebuild when a device we play to changes sample rate. One change fires up to 3 notifications (spike 4):
    /// rebuild only if the rate differs from what the aggregate was built for.
    private func updateWatchers() {
        updateAppDeviceWatchers()
        let inUse = Set(sessions.values.compactMap(\.outputDeviceID))
        for (device, task) in rateWatchers where !inUse.contains(device) {
            task.cancel()
            rateWatchers[device] = nil
        }
        for device in inUse where rateWatchers[device] == nil {
            guard let changes = try? AudioObject(id: device).changes(of: .global(kAudioDevicePropertyNominalSampleRate))
            else { continue }
            rateWatchers[device] = Task { [weak self] in
                for await _ in changes {
                    try? await Task.sleep(for: .milliseconds(30))
                    await self?.rateChanged(device)
                }
            }
        }
    }

    /// An app can switch its own output device (VLC: Audio → Audio Device) without the default changing. Its
    /// process objects notify `kAudioProcessPropertyDevices` on every start, stop and switch (2026-12-14, probe), so
    /// each adjusted app's objects are watched and its aggregate follows the app.
    private func updateAppDeviceWatchers() {
        for (id, watch) in appDeviceWatchers where sessions[id]?.processes != watch.objects {
            watch.tasks.forEach { $0.cancel() }
            appDeviceWatchers[id] = nil
        }
        for (id, session) in sessions where appDeviceWatchers[id] == nil {
            let tasks = session.processes.compactMap { object -> Task<Void, Never>? in
                guard let changes = try? AudioObject(id: object).changes(of: .output(kAudioProcessPropertyDevices))
                else { return nil }
                return Task { [weak self] in
                    for await _ in changes {
                        try? await Task.sleep(for: .milliseconds(30))   // coalesce stop + start
                        await self?.appDeviceChanged(id)
                    }
                }
            }
            appDeviceWatchers[id] = (session.processes, tasks)
        }
    }

    /// Rebuild on the device the app now plays to. An app that stopped playing reports no device: keep the
    /// aggregate where it is (pausing on a non-default device must not move it to the default and back).
    private func appDeviceChanged(_ id: AppIdentity) {
        guard !shuttingDown, let session = sessions[id], let current = session.outputDeviceID,
              let playing = DeviceLookup.playingDevice(for: session.processes), playing.id != current else { return }
        engineLog.notice("\(id.description): app switched to \((try? playing.name()) ?? "?"), rebuilding")
        do { try session.rebuild() } catch { fail(id, error, now: .now) }
        updateWatchers()
        publish()
    }

    private func rateChanged(_ device: AudioObjectID) {
        let now = ContinuousClock.now
        guard let rate = try? AudioObject(id: device).nominalSampleRate() else { return }
        for (id, session) in sessions where session.outputDeviceID == device && session.sampleRate != rate {
            engineLog.notice("\(id.description): sample rate → \(rate) Hz, rebuilding")
            do { try session.rebuild() } catch { fail(id, error, now: now) }
        }
        publish()
    }

    // MARK: Status

    private func makeStatus() -> EngineStatus {
        var states: [AppIdentity: TapState] = [:]
        for (id, f) in failures { states[id] = .failed(f.message) }
        for (id, s) in sessions { states[id] = s.state }
        for id in starting { states[id] = .starting }
        return EngineStatus(states: states, permission: permission)
    }

    private func publish() {
        let s = makeStatus()
        guard s != lastPublished else { return }
        for (id, state) in s.states where lastPublished?.states[id] != state {
            engineLog.info("\(id.description) → \(String(describing: state))")
        }
        for id in (lastPublished?.states.keys).map(Set.init) ?? [] where s.states[id] == nil {
            engineLog.info("\(id.description) → untapped")
        }
        if s.permission != lastPublished?.permission {
            engineLog.notice("capture permission: \(String(describing: s.permission))")
        }
        lastPublished = s
        continuation.yield(s)
    }
}
