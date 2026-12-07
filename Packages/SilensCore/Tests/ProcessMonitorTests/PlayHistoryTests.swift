import Foundation
import Testing
@testable import ProcessMonitor

@Suite("Play history (recently active across relaunches)")
struct PlayHistoryTests {
    let t0 = Date(timeIntervalSince1970: 2_000_000)
    let safari = AppIdentity.bundleID("com.apple.Safari")
    let afplay = AppIdentity.path("/usr/bin/afplay")

    @Test func markPlayingNeverMovesBackwards() {
        var h = PlayHistory()
        h.markPlaying([safari], at: t0)
        h.markPlaying([safari], at: t0.addingTimeInterval(-60))
        #expect(h.lastPlayed[safari] == t0)
    }

    @Test func pruneDropsEntriesOlderThanAnHour() {
        var h = PlayHistory()
        h.markPlaying([safari], at: t0)
        h.markPlaying([afplay], at: t0.addingTimeInterval(3000))
        let pruned = h.pruned(now: t0.addingTimeInterval(4000))
        #expect(pruned.lastPlayed.keys.sorted { $0.description < $1.description } == [afplay])
    }

    @Test func codableRoundTrip() throws {
        var h = PlayHistory()
        h.markPlaying([safari], at: t0)
        h.markPlaying([afplay], at: t0.addingTimeInterval(5))
        let decoded = try JSONDecoder().decode(PlayHistory.self, from: JSONEncoder().encode(h))
        #expect(decoded == h)
    }

    @Test func restoredHistoryMakesIdleAppsRecent() throws {
        // After a relaunch: Safari is running but silent, and played 2 minutes ago in the previous session.
        let dir = FakeDirectory(apps: [AppInfo(pid: 100, bundleID: "com.apple.Safari", name: "Safari", bundlePath: nil)])
        let raw = [RawProcess(objectID: 1, pid: 100, bundleID: "com.apple.Safari", executablePath: "/Applications/Safari.app/S",
                              parentPID: 1, responsiblePID: 100, isRunningOutput: false)]
        let history = PlayHistory(lastPlayed: [safari: t0.addingTimeInterval(-120)])
        let app = try #require(ProcessGrouper.group(raw, directory: dir, excludingPID: 0, now: t0,
                                                    lastPlayed: history.lastPlayed).first)
        #expect(app.isVisible(now: t0, recentWindow: 600))
    }
}
