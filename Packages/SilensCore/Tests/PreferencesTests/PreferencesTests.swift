import Foundation
import Testing
@testable import Preferences

@Suite("Preferences")
struct PreferencesTests {
    @Test func defaults() {
        let p = Preferences()
        #expect(p.style == .liquidGlass)
        #expect(p.theme == .system)
        #expect(p.showRecentApps)
        #expect(p.recentMinutes == 10)
        #expect(p.recentWindow == 600)
    }

    @Test func roundTrip() throws {
        var p = Preferences()
        p.style = .classic
        p.theme = .dark
        p.showRecentApps = false
        p.recentMinutes = 30
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(p))
        #expect(decoded == p)
        #expect(decoded.recentWindow == nil)
    }

    @Test func missingKeysFallBackToDefaults() throws {
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(#"{"theme":"light"}"#.utf8))
        #expect(decoded.theme == .light)
        #expect(decoded.style == .liquidGlass)
        #expect(decoded.recentMinutes == 10)
    }

    @Test func unknownValuesFallBackToDefaults() throws {
        let json = #"{"style":"holographic","theme":42,"recentMinutes":7,"futureField":true}"#
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(decoded.style == .liquidGlass)
        #expect(decoded.theme == .system)
        #expect(decoded.recentMinutes == 10)   // 7 isn't an offered choice
    }

    @Test func olderSchemaIsUpgraded() throws {
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(#"{"schemaVersion":0}"#.utf8))
        #expect(decoded.schemaVersion == Preferences.currentSchemaVersion)
    }
}

@Suite("PreferencesStore")
@MainActor
struct PreferencesStoreTests {
    private func freshDefaults() -> (UserDefaults, String) {
        let suite = "cl.hint.Silens.tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    @Test func persistsAcrossInstances() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PreferencesStore(defaults: defaults)
        #expect(store.value == Preferences())
        store.value.theme = .dark
        store.value.style = .classic

        let reloaded = PreferencesStore(defaults: defaults)
        #expect(reloaded.value.theme == .dark)
        #expect(reloaded.value.style == .classic)
    }

    @Test func corruptDataFallsBackToDefaults() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: PreferencesStore.defaultsKey)
        #expect(PreferencesStore(defaults: defaults).value == Preferences())
    }
}
