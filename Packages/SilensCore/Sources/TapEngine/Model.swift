import Foundation
import ProcessMonitor

/// What the user set for one app (spec F2).
public struct AppVolume: Codable, Sendable, Equatable {
    public static let gainRange: ClosedRange<Float> = 0...2
    public static let unity = AppVolume()

    /// 0 … 1 (attenuate) … 2 (boost, soft-limited).
    public var gain: Float {
        didSet { gain = Self.clampGain(gain) }
    }
    public var muted: Bool
    /// −1 (left) … 0 (centre) … +1 (right).
    public var pan: Float {
        didSet { pan = Self.clampPan(pan) }
    }

    public init(gain: Float = 1, muted: Bool = false, pan: Float = 0) {
        self.gain = Self.clampGain(gain)
        self.muted = muted
        self.pan = Self.clampPan(pan)
    }

    /// How the engine realises this setting.
    public enum Mode: Sendable, Equatable {
        /// 100 %, centred, unmuted: not tapped at all (zero overhead, zero added latency).
        case untapped
        /// Gain, pan and/or mute: tap + private aggregate + IOProc. Mute is a replay gain of 0, so muting and
        /// unmuting are fades with nothing else changing (a tap mute switch pops: docs/core-audio-findings.md).
        case full
    }

    public var mode: Mode {
        if muted { return .full }
        if abs(gain - 1) < 0.001 && abs(pan) < 0.001 { return .untapped }
        return .full
    }

    private static func clampGain(_ g: Float) -> Float { g.isNaN ? 1 : min(max(g, gainRange.lowerBound), gainRange.upperBound) }
    private static func clampPan(_ p: Float) -> Float { p.isNaN ? 0 : min(max(p, -1), 1) }

    private enum CodingKeys: String, CodingKey { case gain, muted, pan }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(gain: (try? c.decodeIfPresent(Float.self, forKey: .gain)) ?? 1,
                  muted: (try? c.decodeIfPresent(Bool.self, forKey: .muted)) ?? false,
                  pan: (try? c.decodeIfPresent(Float.self, forKey: .pan)) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gain, forKey: .gain)
        try c.encode(muted, forKey: .muted)
        try c.encode(pan, forKey: .pan)
    }
}

/// Per-app settings, keyed by app identity (bundle ID or path). Persists across app and Silens restarts.
/// Only non-default entries are stored, so "reset" is just removal.
public struct VolumeBook: Codable, Sendable, Equatable {
    public private(set) var entries: [AppIdentity: AppVolume] = [:]

    public init(_ entries: [AppIdentity: AppVolume] = [:]) {
        for (id, v) in entries { self[id] = v }
    }

    public subscript(id: AppIdentity) -> AppVolume {
        get { entries[id] ?? .unity }
        set { entries[id] = newValue == .unity ? nil : newValue }
    }

    public mutating func reset(_ id: AppIdentity) { entries[id] = nil }
    public mutating func resetAll() { entries.removeAll() }

    // JSON dictionaries need string keys: stored as a list of pairs.
    private struct Entry: Codable {
        var app: AppIdentity
        var volume: AppVolume
    }

    public init(from decoder: Decoder) throws {
        let list = try [Entry](from: decoder)
        self.init(Dictionary(list.map { ($0.app, $0.volume) }, uniquingKeysWith: { _, last in last }))
    }

    public func encode(to encoder: Encoder) throws {
        try entries.map { Entry(app: $0.key, volume: $0.value) }
            .sorted { $0.app.description < $1.app.description }
            .encode(to: encoder)
    }
}

/// What the engine is doing for one app, for the UI.
public enum TapState: Sendable, Equatable {
    /// Creating the tap/aggregate (the first one can wait on the permission prompt).
    case starting
    /// Tap running, app still playing at its own volume until the tap proves it receives audio (permission).
    case waitingForAudio
    /// Gain/pan applied.
    case active
    /// Muted by a tap.
    case muted
    /// Handing the app back (fade-out).
    case releasing
    /// Couldn't tap; retried later.
    case failed(String)
}

/// Whether "System Audio Recording Only" is granted. It can't be queried (docs/security-and-privacy.md): it's inferred from tap input.
public enum CapturePermission: Sendable, Equatable {
    /// No evidence yet (nothing tapped while playing).
    case unknown
    /// A tap delivered real audio.
    case granted
    /// A tapped app has been playing for a while and the tap only delivers digital silence.
    case likelyDenied
}

public struct EngineStatus: Sendable, Equatable {
    public var states: [AppIdentity: TapState] = [:]
    public var permission: CapturePermission = .unknown

    public init(states: [AppIdentity: TapState] = [:], permission: CapturePermission = .unknown) {
        self.states = states
        self.permission = permission
    }
}
