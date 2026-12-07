import Foundation
import Observation

/// Window/panel style (spec F7).
public enum AppearanceStyle: String, Codable, CaseIterable, Sendable {
    case liquidGlass
    case classic
}

/// Light/dark choice (spec F7).
public enum ThemeChoice: String, Codable, CaseIterable, Sendable {
    case system, light, dark
}

/// Everything the user can change in Settings. Persisted as JSON in UserDefaults.
/// Decoding is tolerant: missing or unknown values fall back to defaults, so adding a field never loses settings.
public struct Preferences: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion = Preferences.currentSchemaVersion
    public var style: AppearanceStyle = .liquidGlass
    public var theme: ThemeChoice = .system
    /// F1: also list apps that played recently, so they can be pre-adjusted.
    public var showRecentApps = true
    /// F1: how long "recently" lasts.
    public var recentMinutes = 10

    public static let recentMinuteChoices = [5, 10, 30, 60]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, style, theme, showRecentApps, recentMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? d.schemaVersion
        style = (try? c.decodeIfPresent(AppearanceStyle.self, forKey: .style)) ?? d.style
        theme = (try? c.decodeIfPresent(ThemeChoice.self, forKey: .theme)) ?? d.theme
        showRecentApps = (try? c.decodeIfPresent(Bool.self, forKey: .showRecentApps)) ?? d.showRecentApps
        let minutes = (try? c.decodeIfPresent(Int.self, forKey: .recentMinutes)) ?? d.recentMinutes
        recentMinutes = Self.recentMinuteChoices.contains(minutes) ? minutes : d.recentMinutes
        schemaVersion = Self.currentSchemaVersion
    }

    public var recentWindow: TimeInterval? { showRecentApps ? TimeInterval(recentMinutes * 60) : nil }
}

/// Observable, persisted preferences for the UI.
@MainActor
@Observable
public final class PreferencesStore {
    public static let defaultsKey = "preferences"

    public var value: Preferences {
        didSet { if value != oldValue { save() } }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(Preferences.self, from: data) {
            value = decoded
        } else {
            value = Preferences()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
