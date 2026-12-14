import CoreAudio
import Darwin
import Foundation

/// Source of truth about running regular apps and process ancestry. Injected so grouping is unit-testable.
public protocol AppDirectory: Sendable {
    /// The regular (Dock) app with this PID, if it is one.
    func regularApp(pid: pid_t) -> AppInfo?
    /// All running regular apps.
    func regularApps() -> [AppInfo]
    /// Parent PID, if the process exists.
    func parentPID(of pid: pid_t) -> pid_t?
}

/// Turns raw Core Audio process objects into user-facing app rows (spec F1, decided in spike 10).
public enum ProcessGrouper {
    /// How an owner was found (for diagnostics and tests).
    public enum OwnerSource: Sendable, Equatable {
        case itself, responsible, parent(hops: Int), bundlePrefix
    }

    static let maxParentHops = 8

    /// Owner lookup order: the process itself → responsible PID (private SPI, when available) →
    /// parent chain → bundle-ID prefix of a running app (Electron/Chromium helpers).
    public static func owner(of p: RawProcess, in directory: AppDirectory) -> (AppInfo, OwnerSource)? {
        if let app = directory.regularApp(pid: p.pid) { return (app, .itself) }
        if let r = p.responsiblePID, r != p.pid, let app = directory.regularApp(pid: r) { return (app, .responsible) }

        var next = p.parentPID
        var hops = 0
        while let pid = next, pid > 1, hops < maxParentHops {
            if let app = directory.regularApp(pid: pid) { return (app, .parent(hops: hops)) }
            next = directory.parentPID(of: pid)
            hops += 1
        }

        if !p.bundleID.isEmpty {
            let match = directory.regularApps()
                .filter { app in app.bundleID.map { p.bundleID.hasPrefix($0 + ".") } ?? false }
                .max { ($0.bundleID?.count ?? 0) < ($1.bundleID?.count ?? 0) }   // most specific prefix
            if let match { return (match, .bundlePrefix) }
        }
        return nil
    }

    /// A path usable as an identity: `proc_pidpath` returns "" when it can't read a process's path.
    static func stablePath(_ path: String) -> String? { path.isEmpty ? nil : path }

    /// System processes without an owning app are never listed (alert sounds are F4's job, daemons aren't apps).

    public static func isSystemProcess(_ p: RawProcess) -> Bool {
        if p.bundleID.hasPrefix("com.apple.") { return true }
        let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"]
        return systemPrefixes.contains { p.executablePath.hasPrefix($0) }
    }

    /// Groups processes into apps. Excludes `excludingPID` (Silens itself), any app or process with the bundle ID
    /// `excludingBundleID` (another running copy of Silens, e.g. a debug build next to the installed one: it plays
    /// through its own aggregates and would list itself) and unowned system processes.
    /// `lastPlayed` carries history from the previous scan; groups playing now get `now`.
    public static func group(_ processes: [RawProcess], directory: AppDirectory, excludingPID: pid_t,
                             excludingBundleID: String? = nil, now: Date, lastPlayed: [AppIdentity: Date] = [:]) -> [AudioApp] {
        var groups: [AppIdentity: AudioApp] = [:]
        var order: [AppIdentity] = []

        for p in processes where p.pid != excludingPID {
            let identity: AppIdentity
            let name: String
            let kind: AudioApp.Kind
            let pid: pid_t
            let bundlePath: String?

            if let (app, _) = owner(of: p, in: directory) {
                if app.pid == excludingPID { continue }
                guard let id = app.bundleID.map(AppIdentity.bundleID)
                        ?? stablePath(app.bundlePath ?? p.executablePath).map(AppIdentity.path) else { continue }
                identity = id
                name = app.name
                kind = .app
                pid = app.pid
                bundlePath = app.bundlePath
            } else {
                if isSystemProcess(p) { continue }
                // No bundle ID and no readable path: nothing stable to key settings on (an empty path would merge
                // unrelated processes into one row and one saved setting). Not listed.
                guard let id = p.bundleID.isEmpty ? stablePath(p.executablePath).map(AppIdentity.path)
                                                  : .bundleID(p.bundleID) else { continue }
                identity = id
                let exeName = (p.executablePath as NSString).lastPathComponent
                name = exeName.isEmpty ? (p.bundleID.isEmpty ? "PID \(p.pid)" : p.bundleID) : exeName
                kind = .process
                pid = p.pid
                bundlePath = nil
            }

            if let excludingBundleID, identity == .bundleID(excludingBundleID) { continue }

            if var existing = groups[identity] {
                existing.processObjects.append(p.objectID)
                existing.isPlaying = existing.isPlaying || p.isRunningOutput
                groups[identity] = existing
            } else {
                groups[identity] = AudioApp(id: identity, name: name, kind: kind, pid: pid, bundlePath: bundlePath,
                                            processObjects: [p.objectID], isPlaying: p.isRunningOutput)
                order.append(identity)
            }
        }

        return order.compactMap { id -> AudioApp? in
            guard var app = groups[id] else { return nil }
            app.processObjects.sort()
            app.lastPlayed = app.isPlaying ? now : lastPlayed[id]
            return app
        }
        .sorted { ($0.isPlaying ? 0 : 1, $0.name.localizedLowercase) < ($1.isPlaying ? 0 : 1, $1.name.localizedLowercase) }
    }
}
