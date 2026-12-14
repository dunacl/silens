import Foundation
import OSLog
import Synchronization

/// One engine log message, as kept for the in-app debug log window.
public struct LogLine: Sendable, Identifiable, Equatable {
    public enum Level: String, Sendable { case info, notice, error }

    /// Increasing; also the position to read on from (`LogBuffer.lines(after:)`).
    public let id: Int
    public let date: Date
    public let level: Level
    public let category: String
    public let message: String
}

/// The last `capacity` engine log messages since launch, in memory, for the debug log window (Settings → General).
/// Reading the unified log back in-process (`OSLogStore`) takes ~0.9 s per read and grows with the log
/// (2026-12-14), too slow for a live view, so messages are kept here as they are logged. Thread-safe; never touched
/// on the IO thread (nothing is logged there).
public final class LogBuffer: Sendable {
    public static let shared = LogBuffer()
    public static let capacity = 5_000

    private struct State {
        var lines: [LogLine] = []
        var nextID = 1
    }
    private let state = Mutex(State())

    func append(_ level: LogLine.Level, category: String, _ message: String) {
        state.withLock { s in
            s.lines.append(LogLine(id: s.nextID, date: Date(), level: level, category: category, message: message))
            s.nextID += 1
            if s.lines.count > Self.capacity { s.lines.removeFirst(s.lines.count - Self.capacity) }
        }
    }

    /// Lines newer than `id` (0: everything kept).
    public func lines(after id: Int) -> [LogLine] {
        state.withLock { s in
            guard let last = s.lines.last, last.id > id else { return [] }
            guard let start = s.lines.firstIndex(where: { $0.id > id }) else { return [] }
            return Array(s.lines[start...])
        }
    }
}

/// The engine's log: the unified log (`make log`: subsystem `cl.hint.Silens`) plus `LogBuffer`. Messages contain
/// no personal data (app identities, device names, states), so they are logged public.
struct EngineLog: Sendable {
    let category: String
    private let logger: Logger

    init(category: String) {
        self.category = category
        logger = Logger(subsystem: "cl.hint.Silens", category: category)
    }

    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        LogBuffer.shared.append(.info, category: category, message)
    }

    func notice(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        LogBuffer.shared.append(.notice, category: category, message)
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        LogBuffer.shared.append(.error, category: category, message)
    }
}
