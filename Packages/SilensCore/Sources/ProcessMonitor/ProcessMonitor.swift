import AudioHAL
import CoreAudio
import Darwin
import Foundation

/// Watches Core Audio process objects and publishes the grouped app list (spec F1).
///
/// Change sources:
/// - the system's process-object list (listener; fires when a process first uses audio or exits);
/// - `IsRunningOutput` of every **listed** process object, **polled** every `pollInterval`: the HAL does not notify
///   listeners when it changes (verified 2026-12-06 on macOS 27.2.1 — the value flips, no callback arrives).
///   Objects the grouping leaves out (system services, Silens, nothing stable to key on) are not polled: they can't
///   appear in the list. Each read is an IPC to coreaudiod (~75 µs there): all 32 objects of a typical system every
///   150 ms cost coreaudiod ~1.6 % of a core, around the clock (2026-12-14).
/// Process-list bursts are coalesced into one rescan after `debounce`. Target: list updated ≤ 250 ms.
public actor ProcessMonitor {
    public nonisolated let updates: AsyncStream<[AudioApp]>
    private let continuation: AsyncStream<[AudioApp]>.Continuation

    private let directory: AppDirectory
    private let debounce: Duration
    private let pollInterval: Duration
    private let excludedPID: pid_t
    private let excludedBundleID: String?

    private var history: PlayHistory
    /// Last-seen `IsRunningOutput` per listed process object, compared on every poll.
    private var runningState: [AudioObjectID: Bool] = [:]
    private var listWatcher: Task<Void, Never>?
    private var poller: Task<Void, Never>?
    private var pendingRescan: Task<Void, Never>?
    private(set) public var apps: [AudioApp] = []

    /// Whether the private responsibility function was found (diagnostics / About).
    public nonisolated var usesResponsibilitySPI: Bool { Responsibility.isAvailable }

    /// - Parameters:
    ///   - history: when apps last played, e.g. restored from the previous launch.
    ///   - excludingPID: never listed (Silens itself). Tests pass another value to observe their own process.
    ///   - excludingBundleID: never listed either: other running copies of Silens.
    public init(directory: AppDirectory = RunningAppsDirectory(), history: PlayHistory = PlayHistory(),
                debounce: Duration = .milliseconds(30), pollInterval: Duration = .milliseconds(150),
                excludingPID: pid_t = getpid(), excludingBundleID: String? = Bundle.main.bundleIdentifier) {
        self.directory = directory
        self.history = history
        self.debounce = debounce
        self.pollInterval = pollInterval
        self.excludedPID = excludingPID
        self.excludedBundleID = excludingBundleID
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Diagnostics/tests: how many process objects each poll reads.
    public var polledObjectCount: Int { runningState.count }

    /// Current play history (to persist across launches).
    public var playHistory: PlayHistory { history }

    /// Starts watching and publishes an initial list. Safe to call once.
    public func start() {
        guard listWatcher == nil else { return }
        if let changes = try? AudioObject.system.changes(of: .global(kAudioHardwarePropertyProcessObjectList)) {
            listWatcher = Task { [weak self] in
                for await _ in changes { await self?.scheduleRescan() }
            }
        }
        poller = Task { [weak self, pollInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pollInterval)
                await self?.poll()
            }
        }
        rescan()
    }

    public func stop() {
        listWatcher?.cancel()
        listWatcher = nil
        poller?.cancel()
        poller = nil
        pendingRescan?.cancel()
        continuation.finish()
    }

    /// Forces a rescan now (e.g. when an app launches or quits).
    public func refresh() { rescan() }

    /// Cheap check: one property read per listed process object; full rescan only if something changed.
    private func poll() {
        for (id, wasRunning) in runningState {
            let running = (try? AudioObject(id: id).isRunningOutput()) ?? false
            if running != wasRunning {
                rescan()
                return
            }
        }
    }

    private func scheduleRescan() {
        guard pendingRescan == nil else { return }
        pendingRescan = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            await self?.runPendingRescan()
        }
    }

    private func runPendingRescan() {
        pendingRescan = nil
        rescan()
    }

    private func rescan() {
        let raw = ProcessSnapshot.read()

        let now = Date()
        // Apps playing until this moment get `now`, so a long playback that just stopped counts as recent.
        history.markPlaying(apps.filter(\.isPlaying).map(\.id), at: now)
        let grouped = ProcessGrouper.group(raw, directory: directory, excludingPID: excludedPID,
                                           excludingBundleID: excludedBundleID, now: now,
                                           lastPlayed: history.lastPlayed)
        history.markPlaying(grouped.filter(\.isPlaying).map(\.id), at: now)
        let listed = Set(grouped.flatMap(\.processObjects))
        runningState = Dictionary(raw.filter { listed.contains($0.objectID) }.map { ($0.objectID, $0.isRunningOutput) },
                                  uniquingKeysWith: { $0 || $1 })
        apps = grouped
        continuation.yield(grouped)
    }
}
