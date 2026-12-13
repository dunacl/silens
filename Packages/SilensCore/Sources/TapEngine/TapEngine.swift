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

    static let retryAfter: Duration = .seconds(5)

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
        for t in deviceWatchers + Array(rateWatchers.values) { t.cancel() }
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
        updateRateWatchers()
        scheduleTicks()
        publish()
    }

    private func create(_ id: AppIdentity, app: AudioApp, volume: AppVolume, now: ContinuousClock.Instant) {
        starting.insert(id)
        publish()   // show "starting" before a call that may block on the permission prompt
        defer { starting.remove(id) }
        do {
            if volume.mode == .full {
                sessions[id] = try TapSession.handoff(id, processes: app.processObjects, desired: volume, now: now)
            }
            failures[id] = nil
        } catch {
            fail(id, error, now: now)
        }
    }

    private func fail(_ id: AppIdentity, _ error: TapError, now: ContinuousClock.Instant) {
        engineLog.error("\(id.description, privacy: .public): \(error.description, privacy: .public)")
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
            engineLog.notice("\(id.description, privacy: .public): output device changed, rebuilding")
            do { try session.rebuild() } catch { fail(id, error, now: now) }
        }
        updateRateWatchers()
        publish()
    }

    /// Rebuild when a device we play to changes sample rate. One change fires up to 3 notifications (spike 4):
    /// rebuild only if the rate differs from what the aggregate was built for.
    private func updateRateWatchers() {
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

    private func rateChanged(_ device: AudioObjectID) {
        let now = ContinuousClock.now
        guard let rate = try? AudioObject(id: device).nominalSampleRate() else { return }
        for (id, session) in sessions where session.outputDeviceID == device && session.sampleRate != rate {
            engineLog.notice("\(id.description, privacy: .public): sample rate → \(rate, privacy: .public) Hz, rebuilding")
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
            engineLog.info("\(id.description, privacy: .public) → \(String(describing: state), privacy: .public)")
        }
        for id in (lastPublished?.states.keys).map(Set.init) ?? [] where s.states[id] == nil {
            engineLog.info("\(id.description, privacy: .public) → untapped")
        }
        if s.permission != lastPublished?.permission {
            engineLog.notice("capture permission: \(String(describing: s.permission), privacy: .public)")
        }
        lastPublished = s
        continuation.yield(s)
    }
}
