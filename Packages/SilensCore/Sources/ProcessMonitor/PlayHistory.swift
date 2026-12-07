import Foundation

/// When each app last played audio. Persisted by the app so "recently active" survives a relaunch (spec F1).
public struct PlayHistory: Sendable, Equatable, Codable {
    /// Longest "recently" window offered in Settings; older entries are useless.
    public static let maxAge: TimeInterval = 60 * 60

    public private(set) var lastPlayed: [AppIdentity: Date]

    public init(lastPlayed: [AppIdentity: Date] = [:]) {
        self.lastPlayed = lastPlayed
    }

    public mutating func markPlaying(_ ids: some Sequence<AppIdentity>, at date: Date) {
        for id in ids where (lastPlayed[id] ?? .distantPast) < date {
            lastPlayed[id] = date
        }
    }

    /// Drops entries older than `maxAge`.
    public func pruned(now: Date) -> PlayHistory {
        PlayHistory(lastPlayed: lastPlayed.filter { now.timeIntervalSince($0.value) <= Self.maxAge })
    }

    // Stored as a list of pairs: JSON dictionaries need string keys.
    private struct Entry: Codable {
        var app: AppIdentity
        var date: Date
    }

    public init(from decoder: Decoder) throws {
        let entries = try [Entry](from: decoder)
        lastPlayed = Dictionary(entries.map { ($0.app, $0.date) }, uniquingKeysWith: max)
    }

    public func encode(to encoder: Encoder) throws {
        try lastPlayed.map { Entry(app: $0.key, date: $0.value) }
            .sorted { $0.date < $1.date }
            .encode(to: encoder)
    }
}
