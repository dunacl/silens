import Testing
@testable import TapEngine

@Suite("Log buffer")
struct LogBufferTests {
    @Test func readsOnFromAPosition() {
        let buffer = LogBuffer()
        buffer.append(.info, category: "T", "one")
        buffer.append(.error, category: "T", "two")
        let all = buffer.lines(after: 0)
        #expect(all.map(\.message) == ["one", "two"])
        #expect(all.map(\.level) == [.info, .error])
        #expect(buffer.lines(after: all[0].id).map(\.message) == ["two"])
        #expect(buffer.lines(after: all[1].id).isEmpty)
    }

    @Test func keepsOnlyTheNewestLines() {
        let buffer = LogBuffer()
        for i in 1...(LogBuffer.capacity + 5) { buffer.append(.info, category: "T", "\(i)") }
        let all = buffer.lines(after: 0)
        #expect(all.count == LogBuffer.capacity)
        #expect(all.first?.message == "6")
        #expect(all.last?.message == "\(LogBuffer.capacity + 5)")
        // A reader that fell behind the dropped lines gets what is left, in order.
        #expect(buffer.lines(after: 2).first?.message == "6")
    }

    @Test func engineLogFeedsTheSharedBuffer() {
        let before = LogBuffer.shared.lines(after: 0).last?.id ?? 0
        EngineLog(category: "Test").notice("hello from the test")
        let new = LogBuffer.shared.lines(after: before)
        #expect(new.contains { $0.message == "hello from the test" && $0.category == "Test" && $0.level == .notice })
    }
}
