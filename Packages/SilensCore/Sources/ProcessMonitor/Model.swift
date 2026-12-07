import CoreAudio
import Darwin
import Foundation

/// Stable identity of a user-facing app, used as the key for per-app settings (Phase 3).
public enum AppIdentity: Sendable, Hashable, Codable, CustomStringConvertible {
    case bundleID(String)
    /// Executable or bundle path, for processes without a bundle identifier.
    case path(String)

    public var description: String {
        switch self {
        case .bundleID(let id): id
        case .path(let p): p
        }
    }
}

/// One row in the app list: a user-facing app and all of the Core Audio process objects that belong to it.
public struct AudioApp: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// A regular app (Dock app), possibly with helper processes.
        case app
        /// A process with no owning app (e.g. `afplay`).
        case process
    }

    public var id: AppIdentity
    public var name: String
    public var kind: Kind
    /// PID of the owning app (or of the process itself for `.process`).
    public var pid: pid_t
    /// Path of the app bundle, for its icon; `nil` for `.process`.
    public var bundlePath: String?
    /// Core Audio process objects in this group (sorted). A tap for this app covers all of them.
    public var processObjects: [AudioObjectID]
    /// True if any process in the group is running audio output right now.
    /// (An open output stream: can be true while silent — accepted for the indicator, see spec F1.)
    public var isPlaying: Bool
    /// Last time the group was seen playing, if ever (while this monitor ran).
    public var lastPlayed: Date?

    public init(id: AppIdentity, name: String, kind: Kind, pid: pid_t, bundlePath: String?,
                processObjects: [AudioObjectID], isPlaying: Bool, lastPlayed: Date? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.pid = pid
        self.bundlePath = bundlePath
        self.processObjects = processObjects
        self.isPlaying = isPlaying
        self.lastPlayed = lastPlayed
    }

    /// Visible in the menu: playing now, or (when enabled) played within `recentWindow`.
    public func isVisible(now: Date, recentWindow: TimeInterval?) -> Bool {
        if isPlaying { return true }
        guard let recentWindow, let lastPlayed else { return false }
        return now.timeIntervalSince(lastPlayed) <= recentWindow
    }
}

/// What Core Audio and the kernel tell us about one audio process object (input to grouping).
public struct RawProcess: Sendable, Hashable {
    public var objectID: AudioObjectID
    public var pid: pid_t
    public var bundleID: String
    public var executablePath: String
    public var parentPID: pid_t?
    public var responsiblePID: pid_t?
    public var isRunningOutput: Bool

    public init(objectID: AudioObjectID, pid: pid_t, bundleID: String, executablePath: String,
                parentPID: pid_t?, responsiblePID: pid_t?, isRunningOutput: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.executablePath = executablePath
        self.parentPID = parentPID
        self.responsiblePID = responsiblePID
        self.isRunningOutput = isRunningOutput
    }
}

/// A regular (Dock) app as reported by the running-applications directory.
public struct AppInfo: Sendable, Hashable {
    public var pid: pid_t
    public var bundleID: String?
    public var name: String
    public var bundlePath: String?

    public init(pid: pid_t, bundleID: String?, name: String, bundlePath: String?) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.bundlePath = bundlePath
    }
}
