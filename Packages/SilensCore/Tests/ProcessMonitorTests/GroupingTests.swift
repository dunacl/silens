import Darwin
import Foundation
import Testing
@testable import ProcessMonitor

/// A fake running-apps directory with an explicit process tree.
struct FakeDirectory: AppDirectory {
    var apps: [AppInfo]
    var parents: [pid_t: pid_t] = [:]

    func regularApp(pid: pid_t) -> AppInfo? { apps.first { $0.pid == pid } }
    func regularApps() -> [AppInfo] { apps }
    func parentPID(of pid: pid_t) -> pid_t? { parents[pid] }
}

private let safari = AppInfo(pid: 100, bundleID: "com.apple.Safari", name: "Safari", bundlePath: "/Applications/Safari.app")
private let vivaldi = AppInfo(pid: 200, bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", bundlePath: "/Applications/Vivaldi.app")
private let teams = AppInfo(pid: 300, bundleID: "com.microsoft.teams2", name: "Microsoft Teams", bundlePath: "/Applications/Microsoft Teams.app")
private let firefox = AppInfo(pid: 400, bundleID: "org.mozilla.firefox", name: "Firefox", bundlePath: "/Applications/Firefox.app")
private let silens = AppInfo(pid: 999, bundleID: "cl.hint.Silens", name: "Silens", bundlePath: "/Applications/Silens.app")

private func proc(_ object: UInt32, pid: pid_t, bundle: String = "", exe: String = "/Applications/X.app/Contents/MacOS/X",
                  parent: pid_t? = 1, responsible: pid_t? = nil, playing: Bool = false) -> RawProcess {
    RawProcess(objectID: object, pid: pid, bundleID: bundle, executablePath: exe, parentPID: parent,
               responsiblePID: responsible ?? pid, isRunningOutput: playing)
}

private let now = Date(timeIntervalSince1970: 1_000_000)

@Suite("Owner resolution (spike 10 cases)")
struct OwnerTests {
    let dir = FakeDirectory(apps: [safari, vivaldi, teams, firefox], parents: [201: 200, 202: 201, 301: 1])

    @Test func appItself() throws {
        let (app, source) = try #require(ProcessGrouper.owner(of: proc(1, pid: 400, bundle: "org.mozilla.firefox"), in: dir))
        #expect(app == firefox)
        #expect(source == .itself)
    }

    @Test func webKitGPUViaResponsiblePID() throws {
        // WebKit.GPU's parent is launchd; only the responsible PID links it to Safari.
        let gpu = proc(2, pid: 150, bundle: "com.apple.WebKit.GPU", exe: "/System/Library/Frameworks/WebKit.framework/GPU",
                       parent: 1, responsible: 100)
        let (app, source) = try #require(ProcessGrouper.owner(of: gpu, in: dir))
        #expect(app == safari)
        #expect(source == .responsible)
    }

    @Test func webKitGPUWithoutSPIIsUnownedSystemProcess() {
        // Fallback when the private function is unavailable: no owner, and it's a system process → hidden.
        let gpu = proc(2, pid: 150, bundle: "com.apple.WebKit.GPU", exe: "/System/Library/Frameworks/WebKit.framework/GPU",
                       parent: 1, responsible: 150)
        #expect(ProcessGrouper.owner(of: gpu, in: dir) == nil)
        #expect(ProcessGrouper.isSystemProcess(gpu))
    }

    @Test func helperViaParentChain() throws {
        let helper = proc(3, pid: 202, bundle: "com.vivaldi.Vivaldi.helper", parent: 201, responsible: 202)
        let (app, source) = try #require(ProcessGrouper.owner(of: helper, in: dir))
        #expect(app == vivaldi)
        #expect(source == .parent(hops: 1))
    }

    @Test func orphanHelperViaBundlePrefix() throws {
        let notif = proc(4, pid: 301, bundle: "com.microsoft.teams2.notificationcenter", parent: 1, responsible: 301)
        let (app, source) = try #require(ProcessGrouper.owner(of: notif, in: dir))
        #expect(app == teams)
        #expect(source == .bundlePrefix)
    }

    @Test func bundlePrefixNeedsADotBoundary() {
        // "com.vivaldi.VivaldiX" must not match "com.vivaldi.Vivaldi".
        let other = proc(5, pid: 500, bundle: "com.vivaldi.VivaldiX", parent: 1, responsible: 500)
        #expect(ProcessGrouper.owner(of: other, in: dir) == nil)
    }

    @Test func parentChainIsBounded() {
        var parents: [pid_t: pid_t] = [:]
        for p in pid_t(600)..<pid_t(700) { parents[p] = p + 1 }   // long chain, no app
        let d = FakeDirectory(apps: [], parents: parents)
        #expect(ProcessGrouper.owner(of: proc(6, pid: 600, parent: 601, responsible: 600), in: d) == nil)
    }
}

@Suite("Grouping")
struct GroupingTests {
    let dir = FakeDirectory(apps: [safari, vivaldi, firefox, silens], parents: [201: 200, 202: 200])

    @Test func helpersCollapseIntoOneRowPerApp() throws {
        let raw = [
            proc(10, pid: 200, bundle: "com.vivaldi.Vivaldi"),
            proc(12, pid: 202, bundle: "com.vivaldi.Vivaldi.helper", parent: 200, playing: true),
            proc(11, pid: 201, bundle: "com.vivaldi.Vivaldi.helper", parent: 200),
        ]
        let apps = ProcessGrouper.group(raw, directory: dir, excludingPID: 999, now: now)
        let v = try #require(apps.only)
        #expect(v.id == .bundleID("com.vivaldi.Vivaldi"))
        #expect(v.name == "Vivaldi")
        #expect(v.kind == .app)
        #expect(v.pid == 200)
        #expect(v.bundlePath == "/Applications/Vivaldi.app")
        #expect(v.processObjects == [10, 11, 12])   // sorted; the tap covers all of them
        #expect(v.isPlaying)
        #expect(v.lastPlayed == now)
    }

    @Test func silensItselfIsExcluded() {
        let raw = [proc(1, pid: 999, bundle: "cl.hint.Silens", playing: true)]
        #expect(ProcessGrouper.group(raw, directory: dir, excludingPID: 999, now: now).isEmpty)
    }

    @Test func silensHelperIsExcludedToo() {
        let d = FakeDirectory(apps: [silens], parents: [998: 999])
        let raw = [proc(1, pid: 998, bundle: "cl.hint.Silens.helper", parent: 999, playing: true)]
        #expect(ProcessGrouper.group(raw, directory: d, excludingPID: 999, now: now).isEmpty)
    }

    /// A second copy of Silens (debug build next to the installed one) plays through its aggregates: not listed.
    @Test func anotherCopyOfSilensIsExcluded() {
        let raw = [proc(1, pid: 555, bundle: "cl.hint.Silens", playing: true),
                   proc(2, pid: 777, bundle: "org.videolan.vlc", playing: true)]
        let apps = ProcessGrouper.group(raw, directory: dir, excludingPID: 999, excludingBundleID: "cl.hint.Silens", now: now)
        #expect(apps.map(\.id) == [.bundleID("org.videolan.vlc")])
    }

    @Test func systemSoundServerIsHidden() {
        let raw = [proc(1, pid: 998, bundle: "systemsoundserverd", exe: "/usr/sbin/systemsoundserverd", playing: true)]
        #expect(ProcessGrouper.group(raw, directory: dir, excludingPID: 999, now: now).isEmpty)
    }

    @Test func commandLineToolIsListedByExecutableName() throws {
        let raw = [proc(1, pid: 777, exe: "/usr/bin/afplay", parent: 50, responsible: 777, playing: true)]
        let a = try #require(ProcessGrouper.group(raw, directory: dir, excludingPID: 999, now: now).only)
        #expect(a.id == .path("/usr/bin/afplay"))
        #expect(a.name == "afplay")
        #expect(a.kind == .process)
        #expect(a.bundlePath == nil)
    }

    @Test func unreadablePathsDontMergeIntoOneRow() {
        // proc_pidpath failed for both: no stable identity, so neither is listed (not one shared `.path("")` row).
        let raw = [proc(1, pid: 701, exe: "", parent: 50, responsible: 701, playing: true),
                   proc(2, pid: 702, exe: "", parent: 50, responsible: 702, playing: true)]
        #expect(ProcessGrouper.group(raw, directory: dir, excludingPID: 999, now: now).isEmpty)
    }

    @Test func playingAppsSortFirstThenByName() {
        let raw = [
            proc(1, pid: 100, bundle: "com.apple.Safari"),
            proc(2, pid: 400, bundle: "org.mozilla.firefox", playing: true),
            proc(3, pid: 200, bundle: "com.vivaldi.Vivaldi"),
        ]
        let names = ProcessGrouper.group(raw, directory: dir, excludingPID: 999, now: now).map(\.name)
        #expect(names == ["Firefox", "Safari", "Vivaldi"])
    }

    @Test func lastPlayedIsCarriedOverWhileIdle() throws {
        let earlier = now.addingTimeInterval(-120)
        let raw = [proc(1, pid: 400, bundle: "org.mozilla.firefox", playing: false)]
        let a = try #require(ProcessGrouper.group(raw, directory: dir, excludingPID: 999, now: now,
                                                  lastPlayed: [.bundleID("org.mozilla.firefox"): earlier]).only)
        #expect(a.lastPlayed == earlier)
        #expect(!a.isPlaying)
    }
}

@Suite("Visibility (F1 recently-active)")
struct VisibilityTests {
    private func app(playing: Bool, lastPlayed: Date?) -> AudioApp {
        AudioApp(id: .bundleID("x"), name: "X", kind: .app, pid: 1, bundlePath: nil, processObjects: [1],
                 isPlaying: playing, lastPlayed: lastPlayed)
    }

    @Test func playingIsAlwaysVisible() {
        #expect(app(playing: true, lastPlayed: nil).isVisible(now: now, recentWindow: nil))
    }

    @Test func recentlyPlayedVisibleOnlyInsideWindow() {
        let a = app(playing: false, lastPlayed: now.addingTimeInterval(-300))
        #expect(a.isVisible(now: now, recentWindow: 600))
        #expect(!a.isVisible(now: now, recentWindow: 60))
        #expect(!a.isVisible(now: now, recentWindow: nil))   // recent apps turned off
    }

    @Test func neverPlayedIsHidden() {
        #expect(!app(playing: false, lastPlayed: nil).isVisible(now: now, recentWindow: 3600))
    }
}

extension Array {
    var only: Element? { count == 1 ? first : nil }
}
