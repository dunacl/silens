import AppKit
import SwiftUI

@main
struct SilensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        AppDelegate.model = model
        #if DEBUG
        Snapshots.runIfRequested(model: model)
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image("MenuBarIcon")   // the app icon's wave, as a template image (tinted for light/dark menu bars)
                .accessibilityLabel(Text("Silens"))
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
        }

        // Settings → General → Debug log. Never opens by itself (at launch or restored from last time).
        Window("Silens Debug Log", id: DebugLogWindow.id) {
            DebugLogWindow(model: model)
        }
        .defaultSize(width: 760, height: 420)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

/// Quitting releases every adjusted app first, so none is left muted or cut off mid-sound.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if CommandLine.arguments.contains("--snapshot-dir") { return }
        #endif
        if let model = Self.model { Welcome.showIfFirstLaunch(model: model) }
    }
    /// Upper bound on the wait: the engine's queue can be blocked (e.g. by the capture-permission prompt).
    static let shutdownTimeout: Duration = .seconds(1)
    private var terminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true
        var replied = false
        let reply = {
            guard !replied else { return }
            replied = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await model.shutdown()
            reply()
        }
        Task {
            try? await Task.sleep(for: Self.shutdownTimeout)
            reply()
        }
        return .terminateLater
    }
}
