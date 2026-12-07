import AppKit
import CoreAudio
import Darwin

/// One Core Audio process object, plus what we can learn about who owns it.
struct AudioProc: Hashable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let isRunningOutput: Bool
    let isRunningInput: Bool
    let parentPID: pid_t?
    let responsiblePID: pid_t?
    let owner: Owner?

    struct Owner: Hashable {
        let pid: pid_t
        let bundleID: String
        let name: String
        let via: String // how we found it: self / responsible / parent / bundle-prefix
    }
}

private typealias ResponsibilityFn = @convention(c) (pid_t) -> pid_t
/// Private libsystem SPI, probed here only to evaluate it as a grouping signal (spike 10).
private let responsibilityFn: ResponsibilityFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(sym, to: ResponsibilityFn.self)
}()

func parentPID(_ pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(info.pbi_ppid)
}

func executablePath(_ pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 4096)
    let n = proc_pidpath(pid, &buf, UInt32(buf.count))
    return n > 0 ? String(cString: buf) : ""
}

private func regularApp(_ pid: pid_t) -> NSRunningApplication? {
    guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return nil }
    return app
}

private func owner(pid: pid_t, bundleID: String, responsible: pid_t?) -> AudioProc.Owner? {
    func make(_ app: NSRunningApplication, _ via: String) -> AudioProc.Owner {
        .init(pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "?", via: via)
    }
    if let app = regularApp(pid) { return make(app, "self") }
    if let r = responsible, r != pid, let app = regularApp(r) { return make(app, "responsible") }
    var p = parentPID(pid)
    var hops = 0
    while let cur = p, cur > 1, hops < 8 {
        if let app = regularApp(cur) { return make(app, "parent+\(hops)") }
        p = parentPID(cur); hops += 1
    }
    if !bundleID.isEmpty {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let app = apps.first(where: { a in a.bundleIdentifier.map { bundleID.hasPrefix($0 + ".") } ?? false }) {
            return make(app, "bundle-prefix")
        }
    }
    return nil
}

func listAudioProcesses() throws -> [AudioProc] {
    let ids = try getArray(systemObject, addr(kAudioHardwarePropertyProcessObjectList), AudioObjectID(0))
    return ids.compactMap { id in
        guard let pid = try? getValue(id, addr(kAudioProcessPropertyPID), pid_t(0)) else { return nil }
        let bundleID = (try? getString(id, addr(kAudioProcessPropertyBundleID))) ?? ""
        let out = (try? getValue(id, addr(kAudioProcessPropertyIsRunningOutput), UInt32(0))) ?? 0
        let inp = (try? getValue(id, addr(kAudioProcessPropertyIsRunningInput), UInt32(0))) ?? 0
        let resp = responsibilityFn?(pid)
        return AudioProc(objectID: id, pid: pid, bundleID: bundleID, isRunningOutput: out != 0, isRunningInput: inp != 0,
                         parentPID: parentPID(pid), responsiblePID: resp, owner: owner(pid: pid, bundleID: bundleID, responsible: resp))
    }
}

/// All process objects belonging to the app with this bundle ID (helpers included), or to this PID.
func processObjects(matching target: String, in procs: [AudioProc]) -> [AudioProc] {
    if let pid = pid_t(target) { return procs.filter { $0.pid == pid } }
    if target.hasPrefix("exe:") {   // spike-only: match by executable name, e.g. exe:afplay
        let name = String(target.dropFirst(4))
        return procs.filter { ($0.pid != getpid()) && (executablePath($0.pid) as NSString).lastPathComponent == name }
    }
    return procs.filter { $0.owner?.bundleID == target || $0.bundleID == target }
}

func printProcessTable(_ procs: [AudioProc]) {
    print("OBJ   PID     PPID    RESP    OUT IN  BUNDLE ID                                  OWNER (via)")
    for p in procs.sorted(by: { ($0.owner?.name ?? "~", $0.pid) < ($1.owner?.name ?? "~", $1.pid) }) {
        let bundle = p.bundleID.isEmpty ? "(" + (executablePath(p.pid) as NSString).lastPathComponent + ")" : p.bundleID
        let own = p.owner.map { "\($0.name) [\($0.bundleID)] (\($0.via))" } ?? "-"
        func col(_ s: String, _ w: Int) -> String { s.padding(toLength: w, withPad: " ", startingAt: 0) }
        print(col(String(p.objectID), 6) + col(String(p.pid), 8)
              + col(p.parentPID.map { String($0) } ?? "-", 8) + col(p.responsiblePID.map { String($0) } ?? "-", 8)
              + (p.isRunningOutput ? "●   " : "·   ") + (p.isRunningInput ? "●   " : "·   ")
              + col(bundle, 43) + own)
    }
}
