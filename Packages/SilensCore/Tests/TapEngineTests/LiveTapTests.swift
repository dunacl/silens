import AudioHAL
import CoreAudio
import Foundation
import ProcessMonitor
import Testing
@testable import TapEngine

extension LiveCoreAudio {
    @Suite("Live TapEngine", .enabled(if: liveTapsEnabled, "set SILENS_LIVE_TAP_TESTS=1 (needs audio + permission)"), .serialized)
    struct LiveTapTests {
        @Test(.timeLimit(.minutes(1)))
        func fullLifecycle() async throws {
            let player = try LivePlayer()
            let app = try await liveApp(for: player.process.processIdentifier)
            let engine = TapEngine()
            var book = VolumeBook()

            // Handoff → active once the tap delivers audio (this also proves permission).
            book[app.id] = AppVolume(gain: 0.5)
            let t0 = ContinuousClock.now
            await engine.apply(apps: [app], volumes: book)
            let becameActive = await waitForState(engine, app.id) { $0 == .active }
            let stateAfterHandoff = await engine.currentStatus.states[app.id]
            #expect(becameActive, "never became active: \(String(describing: stateAfterHandoff))")
            print("handoff → active after \(ContinuousClock.now - t0)")
            #expect(await engine.currentStatus.permission == .granted)

            // Mute and unmute are fades: the aggregate keeps running and the tap's mute behaviour never changes
            // (a switch lets a few ms of the app through: a pop, spike `poptest`).
            let tapMute = await engine.tapMuteBehavior(app.id)
            book[app.id].muted = true
            await engine.apply(apps: [app], volumes: book)
            #expect(await engine.currentStatus.states[app.id] == .muted)
            #expect(await engine.hasAggregate(app.id))
            #expect(await engine.tapMuteBehavior(app.id) == tapMute)

            book[app.id].muted = false
            book[app.id].gain = 1.5
            await engine.apply(apps: [app], volumes: book)
            #expect(await engine.currentStatus.states[app.id] == .active)
            #expect(await engine.tapMuteBehavior(app.id) == tapMute)

            // Back to 100 %: fade to unity, hand back, fade the replay out, then no session at all.
            book.reset(app.id)
            await engine.apply(apps: [app], volumes: book)
            #expect(await waitForState(engine, app.id) { $0 == nil })

            await engine.shutdown()
        }

        @Test(.timeLimit(.minutes(1)))
        func muteFromUntappedHandsOffThenEndsWithTheApp() async throws {
            let player = try LivePlayer()
            let app = try await liveApp(for: player.process.processIdentifier)
            let engine = TapEngine()
            var book = VolumeBook()
            book[app.id] = AppVolume(muted: true)
            await engine.apply(apps: [app], volumes: book)
            // Like any adjustment: handoff (app audible), then the tap takes over and the replay fades out.
            #expect(await waitForState(engine, app.id) { $0 == .muted })
            #expect(await engine.hasAggregate(app.id))
            #expect(await engine.tapMuteBehavior(app.id) == .mutedWhenTapped)

            // The app quits → its row disappears → the session goes away.
            player.process.terminate()
            await engine.apply(apps: [], volumes: book)
            #expect(await engine.currentStatus.states[app.id] == nil)
            await engine.shutdown()
        }

        /// spec F2 known limitation: an adjusted app relaunches loud until Silens re-taps it. Measures the gap.
        @Test(.timeLimit(.minutes(1)))
        func relaunchGap() async throws {
            let engine = TapEngine(permissionGranted: true)
            var book = VolumeBook()
            book[.path("/usr/bin/afplay")] = AppVolume(gain: 0.5)
            for round in 1...3 {
                let player = try LivePlayer()
                let t0 = ContinuousClock.now
                let app = try await liveApp(for: player.process.processIdentifier)
                let seen = ContinuousClock.now - t0
                await engine.apply(apps: [app], volumes: book)
                let created = ContinuousClock.now - t0
                #expect(await waitForState(engine, app.id) { $0 == .active })
                let active = ContinuousClock.now - t0
                print("relaunch \(round): running-output seen \(seen), tap+aggregate ready \(created), muted+replaying \(active)")
                player.process.terminate()
                await engine.apply(apps: [], volumes: book)
            }
            await engine.shutdown()
        }

        /// Phase 5: after wake (and on returning to this user session) every aggregate is rebuilt, and the app stays
        /// adjusted. The real sleep is checked by ear (docs/hardware-checks.md).
        @Test(.timeLimit(.minutes(1)))
        func wakeRebuildsEveryAggregate() async throws {
            let player = try LivePlayer()
            let app = try await liveApp(for: player.process.processIdentifier)
            let engine = TapEngine(permissionGranted: true)
            var book = VolumeBook()
            book[app.id] = AppVolume(gain: 0.5)
            await engine.apply(apps: [app], volumes: book)
            #expect(await waitForState(engine, app.id) { $0 == .active })
            let before = try #require(await engine.aggregateObjectID(app.id))

            await engine.systemDidWake()
            let after = try #require(await engine.aggregateObjectID(app.id))
            #expect(after != before)
            #expect(await engine.currentStatus.states[app.id] == .active)

            await engine.sessionDidBecomeActive()
            #expect(await engine.aggregateObjectID(app.id) != after)
            #expect(await engine.currentStatus.states[app.id] == .active)
            await engine.shutdown()
        }

        @Test func untouchedAppsAreNeverTapped() async throws {
            let player = try LivePlayer()
            let app = try await liveApp(for: player.process.processIdentifier)
            let engine = TapEngine()
            await engine.apply(apps: [app], volumes: VolumeBook())
            #expect(await engine.currentStatus.states.isEmpty)
            await engine.shutdown()
        }
    }
}
