import AppKit
import SwiftUI

/// Whether the menu is on screen. The window of a `.window`-style `MenuBarExtra` stays alive while the menu is closed,
/// and SwiftUI keeps running its animations there: the playing rows' waveform symbol effects cost ≈ 12 % of a core
/// with the menu closed (Time Profiler, 2026-12-13). Animations run only while this is true.
private struct MenuIsVisibleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var menuIsVisible: Bool {
        get { self[MenuIsVisibleKey.self] }
        set { self[MenuIsVisibleKey.self] = newValue }
    }
}

/// Reports whether the window hosting it is visible on screen (occlusion state), now and on every change.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView(onChange: onChange) }
    func updateNSView(_ view: ReaderView, context: Context) { view.onChange = onChange }

    final class ReaderView: NSView {
        var onChange: (Bool) -> Void
        private var observer: NSObjectProtocol?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if let window {
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
            }
            // Not during SwiftUI's view update.
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private func report() {
            onChange(window?.occlusionState.contains(.visible) ?? false)
        }
    }
}
