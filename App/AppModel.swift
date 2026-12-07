import AppKit
import CoreAudio
import Observation
import OutputDevices
import Preferences
import ProcessMonitor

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

    @ObservationIgnored private let processMonitor: ProcessMonitor
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var savedHistory = PlayHistory()
    @ObservationIgnored private let deviceMonitor = OutputDeviceMonitor()
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []

    static let historyKey = "playHistory"

    init(preferences: PreferencesStore = PreferencesStore(), defaults: UserDefaults = .standard) {
        self.preferences = preferences
        self.defaults = defaults
        // "Recently active" survives relaunches: restore when apps last played.
        let restored = defaults.data(forKey: Self.historyKey)
            .flatMap { try? JSONDecoder().decode(PlayHistory.self, from: $0) }?
            .pruned(now: Date()) ?? PlayHistory()
        savedHistory = restored
        processMonitor = ProcessMonitor(history: restored)
        start()
    }

    /// Apps shown in the menu: playing now, or recently (if enabled in Settings).
    var visibleApps: [AudioApp] {
        apps.filter { $0.isVisible(now: now, recentWindow: preferences.value.recentWindow) }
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

    // MARK: Wiring

    private func start() {
        tasks.append(Task { [processMonitor] in
            await processMonitor.start()
        })
        tasks.append(Task { [weak self, processMonitor] in
            for await apps in processMonitor.updates {
                self?.apps = apps
                await self?.saveHistory(processMonitor.playHistory)
            }
        })
        tasks.append(Task { [deviceMonitor] in
            await deviceMonitor.start()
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

        // Names and owners can change when apps launch or quit (e.g. a helper's owner appears).
        let center = NSWorkspace.shared.notificationCenter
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
