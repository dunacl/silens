import Foundation
import ProcessMonitor
import Testing
@testable import TapEngine

@Suite("AppVolume")
struct AppVolumeTests {
    @Test func modes() {
        #expect(AppVolume().mode == .untapped)
        #expect(AppVolume(gain: 0.5).mode == .full)
        #expect(AppVolume(gain: 1.5).mode == .full)
        #expect(AppVolume(pan: -0.3).mode == .full)
        #expect(AppVolume(gain: 0.5, muted: true).mode == .full)
        #expect(AppVolume(muted: true).mode == .full)      // mute is a replay gain of 0
        #expect(AppVolume(gain: 1.0004).mode == .untapped)   // slider jitter around 100 % stays untapped
    }

    @Test func clampsAndRejectsNaN() {
        var v = AppVolume(gain: 9, pan: -4)
        #expect(v.gain == 2 && v.pan == -1)
        v.gain = .nan
        v.pan = .nan
        #expect(v.gain == 1 && v.pan == 0)
        v.gain = -1
        #expect(v.gain == 0)
    }

    @Test func tolerantDecoding() throws {
        let v = try JSONDecoder().decode(AppVolume.self, from: Data(#"{"gain":7,"pan":"left"}"#.utf8))
        #expect(v == AppVolume(gain: 2, muted: false, pan: 0))
    }
}

@Suite("VolumeBook")
struct VolumeBookTests {
    let firefox = AppIdentity.bundleID("org.mozilla.firefox")
    let afplay = AppIdentity.path("/usr/bin/afplay")

    @Test func unknownAppsAreAtUnity() {
        #expect(VolumeBook()[firefox] == .unity)
    }

    @Test func storesOnlyNonDefaultEntries() {
        var book = VolumeBook()
        book[firefox] = AppVolume(gain: 0.3)
        book[afplay] = AppVolume(gain: 0.5)
        book[afplay] = .unity                 // back to default → removed
        #expect(book.entries.count == 1)
        book.reset(firefox)
        #expect(book.entries.isEmpty)
    }

    @Test func roundTrip() throws {
        var book = VolumeBook()
        book[firefox] = AppVolume(gain: 1.7, pan: 0.2)
        book[afplay] = AppVolume(muted: true)
        let decoded = try JSONDecoder().decode(VolumeBook.self, from: JSONEncoder().encode(book))
        #expect(decoded == book)
    }
}
