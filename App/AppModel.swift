import AppKit
import CoreAudio
import Observation
import OutputDevices
import Preferences
import ProcessMonitor
import TapEngine

/// App state for the UI. Owns the monitors and turns their streams into observable state.
@MainActor
@Observable
final class AppModel {
    let preferences: PreferencesStore

    private(set) var apps: [AudioApp] = []
    private(set) var devices = DeviceSnapshot()
    private(set) var lastError: String?
    /// Ticks so "recently active" rows expire while the menu is open.
    private(set) var now = Date()
    /// Per-app volume (F2), persisted.
    private(set) var volumes: VolumeBook
    /// What the tap engine is doing per app, and the inferred capture permission.
    private(set) var engineStatus = EngineStatus()
    /// System alert volume (F4), 0…1; nil if it can't be read. Re-read whenever Silens comes forward.
    private(set) var alertVolume: Double?
    /// Launch at login (F5), as the system reports it.
    private(set) var launchAtLogin: LaunchAtLogin.State = .disabled
    /// Why the last launch-at-login change failed, shown in Settings.
    private(set) var launchAtLoginError: String?
    /// Whether the debug log window is open (set by the window itself; the Settings toggle follows it).
    var isDebugLogOpen = false

    @ObservationIgnored private let processMonitor: ProcessMonitor
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var savedHistory = PlayHistory()
    @ObservationIgnored private let deviceMonitor = OutputDeviceMonitor()
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var alertVolumeTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private let tapEngine: TapEngine
    /// One ordered channel into the engine: rapid slider moves must not overtake each other.
    @ObservationIgnored private let engineInput: AsyncStream<EngineInput>.Continuation
    @ObservationIgnored private let engineInputs: AsyncStream<EngineInput>

    private struct EngineInput: Sendable {
        var apps: [AudioApp]
        var volumes: VolumeBook
    }

    static let historyKey = "playHistory"
    static let volumesKey = "appVolumes"
    static let permissionKey = "capturePermissionGranted"

    init(preferences: PreferencesStore = PreferencesStore(), defaults: UserDefaults = .standard) {
        self.preferences = preferences
        self.defaults = defaults
        // "Recently active" survives relaunches: restore when apps last played.
        let restored = defaults.data(forKey: Self.historyKey)
            .flatMap { try? JSONDecoder().decode(PlayHistory.self, from: $0) }?
            .pruned(now: Date()) ?? PlayHistory()
        savedHistory = restored
        processMonitor = ProcessMonitor(history: restored)
        volumes = defaults.data(forKey: Self.volumesKey)
            .flatMap { try? JSONDecoder().decode(VolumeBook.self, from: $0) } ?? VolumeBook()
        tapEngine = TapEngine(permissionGranted: defaults.bool(forKey: Self.permissionKey))
        (engineInputs, engineInput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        start()
    }

    /// Apps shown in the menu: playing now, recently (if enabled in Settings), or adjusted by the user.
    var visibleApps: [AudioApp] {
        apps.filter {
            $0.isVisible(now: now, recentWindow: preferences.value.recentWindow) || volumes.entries[$0.id] != nil
        }
    }

    func volume(for id: AppIdentity) -> AppVolume { volumes[id] }

    func tapState(for id: AppIdentity) -> TapState? { engineStatus.states[id] }

    func setVolume(_ volume: AppVolume, for id: AppIdentity) {
        volumes[id] = volume
        volumesChanged()
    }

    func resetVolume(for id: AppIdentity) {
        volumes.reset(id)
        volumesChanged()
    }

    func resetAllVolumes() {
        volumes.resetAll()
        volumesChanged()
    }

    private func volumesChanged() {
        if let data = try? JSONEncoder().encode(volumes) { defaults.set(data, forKey: Self.volumesKey) }
        engineInput.yield(EngineInput(apps: apps, volumes: volumes))
    }

    /// Before quitting: every adjusted app gets its own audio back (fade, then taps destroyed).
    func shutdown() async {
        tasks.forEach { $0.cancel() }
        await tapEngine.shutdown()
    }

    var usesPreciseGrouping: Bool { processMonitor.usesResponsibilitySPI }

    // MARK: Actions

    func selectDevice(_ id: AudioObjectID) {
        Task {
            do {
                try await deviceMonitor.setDefaultDevice(id)
                lastError = nil
            } catch {
                lastError = String(localized: "Couldn't switch the output device.")
            }
        }
    }

    /// Slider updates arrive quickly; only the latest pending value matters.
    func setVolume(_ volume: Float) {
        devices.volume = volume   // immediate UI feedback; the monitor confirms with the real value
        volumeTask?.cancel()
        volumeTask = Task {
            guard !Task.isCancelled else { return }
            do {
                try await deviceMonitor.setVolume(volume)
            } catch {
                devices = await deviceMonitor.snapshot   // snap the slider back to the real value
            }
        }
    }

    // MARK: System settings (F4, F5)

    /// Both can change in System Settings while Silens runs: read them again when Silens comes forward.
    func refreshSystemSettings() {
        alertVolume = AlertVolume.get()
        launchAtLogin = LaunchAtLogin.state
    }

    /// Slider updates arrive quickly and each write takes a few ms: apply once the slider rests, then play the
    /// alert sound at the new level (as System Settings does).
    func setAlertVolume(_ volume: Double) {
        alertVolume = volume
        alertVolumeTask?.cancel()
        alertVolumeTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            if AlertVolume.set(volume) {
                NSSound.beep()
            } else {
                alertVolume = AlertVolume.get()   // snap back to the real value
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.set(enabled)
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = String(localized: "Couldn't change Open at login.")
        }
        launchAtLogin = LaunchAtLogin.state
    }

    // MARK: Wiring

    private func start() {
        tasks.append(Task { [processMonitor] in
            await processMonitor.start()
        })
        tasks.append(Task { [weak self, processMonitor] in
            for await apps in processMonitor.updates {
                guard let self else { return }
                self.apps = apps
                self.engineInput.yield(EngineInput(apps: apps, volumes: self.volumes))
                await self.saveHistory(processMonitor.playHistory)
            }
        })
        tasks.append(Task { [deviceMonitor] in
            await deviceMonitor.start()
        })
        tasks.append(Task { [tapEngine, engineInputs] in
            for await input in engineInputs {
                await tapEngine.apply(apps: input.apps, volumes: input.volumes)
            }
        })
        tasks.append(Task { [weak self, tapEngine] in
            for await status in tapEngine.status {
                guard let self else { return }
                self.engineStatus = status
                switch status.permission {
                case .granted: self.defaults.set(true, forKey: Self.permissionKey)
                case .likelyDenied: self.defaults.removeObject(forKey: Self.permissionKey)   // revoked since
                case .unknown: break
                }
            }
        })
        tasks.append(Task { [weak self, deviceMonitor] in
            for await snapshot in deviceMonitor.updates { self?.devices = snapshot }
        })
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.now = Date()
            }
        })

        refreshSystemSettings()
        workspaceObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSystemSettings() }
        })

        // Names and owners can change when apps launch or quit (e.g. a helper's owner appears).
        let center = NSWorkspace.shared.notificationCenter
        // Sleep, wake and fast user switching: devices can be reset meanwhile; the engine rebuilds after wake and
        // on returning to this user's session.
        let lifecycle: [(Notification.Name, @Sendable (TapEngine) async -> Void)] = [
            (NSWorkspace.willSleepNotification, { await $0.systemWillSleep() }),
            (NSWorkspace.didWakeNotification, { await $0.systemDidWake() }),
            (NSWorkspace.sessionDidResignActiveNotification, { await $0.sessionDidResignActive() }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { await $0.sessionDidBecomeActive() }),
        ]
        for (name, action) in lifecycle {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [tapEngine] _ in
                Task { await action(tapEngine) }
            })
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [processMonitor] _ in
                Task { await processMonitor.refresh() }
            })
        }

        Theme.apply(preferences.value.theme)
        observeTheme()
    }

    private func saveHistory(_ history: PlayHistory) {
        let pruned = history.pruned(now: Date())
        guard pruned != savedHistory, let data = try? JSONEncoder().encode(pruned) else { return }
        savedHistory = pruned
        defaults.set(data, forKey: Self.historyKey)
    }

    private func observeTheme() {
        withObservationTracking {
            _ = preferences.value.theme
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                Theme.apply(self.preferences.value.theme)
                self.observeTheme()
            }
        }
    }
}
