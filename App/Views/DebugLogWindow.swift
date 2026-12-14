import AppKit
import SwiftUI
import TapEngine

/// The debug log window: what `make log` shows (the engine's messages, subsystem `cl.hint.Silens`), live, since
/// Silens started. Opened from Settings → General → Debug log. Reads `LogBuffer` only while open.
struct DebugLogWindow: View {
    let model: AppModel

    static let id = "debug-log"

    @State private var lines: [LogLine] = []
    @State private var lastID = 0
    @State private var paused = false
    @State private var filter = ""

    private static let timeFormat: Date.FormatStyle = .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        .second(.twoDigits).secondFraction(.fractional(3))

    private var shown: [LogLine] {
        filter.isEmpty ? lines : lines.filter { $0.message.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { line in
                        row(line).id(line.id)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .overlay {
                if shown.isEmpty {
                    Text(lines.isEmpty ? "No messages yet. The engine logs when an adjusted app changes state."
                                       : "No messages match the filter.")
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .onChange(of: lines.last?.id) { _, last in
                if let last, !paused { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .font(.system(.callout, design: .monospaced))
        .frame(minWidth: 560, minHeight: 280)
        .toolbar {
            ToolbarItemGroup {
                TextField("Filter", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                Toggle(isOn: $paused) {
                    Label("Pause", systemImage: "pause")
                }
                .help(Text("Stop following new messages"))
                Button {
                    lines.removeAll()
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .help(Text("Clear the window (the log itself is kept)"))
                Button {
                    copy()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .help(Text("Copy the shown messages"))
            }
        }
        .task {
            // Poll while the window is open; the task ends with the window.
            while !Task.isCancelled {
                if !paused {
                    let new = LogBuffer.shared.lines(after: lastID)
                    if let last = new.last {
                        lines.append(contentsOf: new)
                        if lines.count > LogBuffer.capacity { lines.removeFirst(lines.count - LogBuffer.capacity) }
                        lastID = last.id
                    }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        .onAppear { model.isDebugLogOpen = true }
        .onDisappear { model.isDebugLogOpen = false }
    }

    private func row(_ line: LogLine) -> some View {
        Text(Self.format(line))
            .foregroundStyle(line.level == .error ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .fontWeight(line.level == .notice ? .semibold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Like `log stream --style compact`: time, level, category, message.
    private static func format(_ line: LogLine) -> String {
        let level = switch line.level {
        case .info: "I "
        case .notice: "N "
        case .error: "E "
        }
        return "\(line.date.formatted(timeFormat))  \(level) [\(line.category)] \(line.message)"
    }

    private func copy() {
        let text = shown.map(Self.format).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
