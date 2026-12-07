import AppKit
import AudioHAL
import CoreAudio
import Darwin

// MARK: Responsible PID (private SPI, decided 2026-12-04 — see spec F1)

private typealias ResponsibilityFn = @convention(c) (pid_t) -> pid_t

/// `responsibility_get_pid_responsible_for_pid` from libsystem (libquarantine), looked up at runtime.
/// Never linked: if a future macOS removes it, grouping falls back to the public signals.
enum Responsibility {
    private static let fn: ResponsibilityFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(sym, to: ResponsibilityFn.self)
    }()

    static var isAvailable: Bool { fn != nil }

    static func responsiblePID(for pid: pid_t) -> pid_t? {
        guard let fn else { return nil }
        let r = fn(pid)
        return r > 0 ? r : nil
    }
}

// MARK: Kernel process info

enum ProcInfo {
    static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    static func executablePath(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

// MARK: Live app directory

/// `NSRunningApplication`-backed directory. Its properties are documented as thread-safe (atomic) to read.
public struct RunningAppsDirectory: AppDirectory {
    public init() {}

    private static func info(_ app: NSRunningApplication) -> AppInfo? {
        guard app.activationPolicy == .regular else { return nil }
        return AppInfo(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                       name: app.localizedName ?? app.bundleIdentifier ?? "PID \(app.processIdentifier)",
                       bundlePath: app.bundleURL?.path)
    }

    public func regularApp(pid: pid_t) -> AppInfo? {
        NSRunningApplication(processIdentifier: pid).flatMap(Self.info)
    }

    public func regularApps() -> [AppInfo] {
        NSWorkspace.shared.runningApplications.compactMap(Self.info)
    }

    public func parentPID(of pid: pid_t) -> pid_t? { ProcInfo.parentPID(pid) }
}

// MARK: Core Audio snapshot

enum ProcessSnapshot {
    /// Reads every process object. Objects that vanish mid-read are skipped.
    static func read() -> [RawProcess] {
        guard let objects = try? AudioObject.system.processObjects() else { return [] }
        return objects.compactMap { object in
            guard let pid = try? object.pid() else { return nil }
            return RawProcess(objectID: object.id, pid: pid,
                              bundleID: (try? object.bundleID()) ?? "",
                              executablePath: ProcInfo.executablePath(pid),
                              parentPID: ProcInfo.parentPID(pid),
                              responsiblePID: Responsibility.responsiblePID(for: pid),
                              isRunningOutput: (try? object.isRunningOutput()) ?? false)
        }
    }
}
