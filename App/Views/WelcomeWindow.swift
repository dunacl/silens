import AppKit
import SwiftUI

/// First-launch welcome (Phase 5 onboarding): where Silens lives, the one permission it asks for and why, and
/// "Open at login". Shown until dismissed once; reopened from Settings → About.
@MainActor
enum Welcome {
    static let shownKey = "welcomeShown"
    private static var window: NSWindow?
    private static var observers: [NSObjectProtocol] = []

    /// Recorded as seen only when dismissed (Get Started or the close button): a welcome that never came to the
    /// front shows again next launch.
    static func showIfFirstLaunch(model: AppModel) {
        guard !UserDefaults.standard.bool(forKey: shownKey) else { return }
        show(model: model)
    }

    static func show(model: AppModel) {
        if let window {
            bringToFront(window)
            return
        }
        let controller = NSHostingController(rootView: WelcomeView(model: model) { close() })
        let window = NSWindow(contentViewController: controller)
        window.title = String(localized: "Welcome to Silens")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { dismissed() }
            },
            // Floating until the user clicks it, then an ordinary window.
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) {
                [weak window] _ in
                MainActor.assumeIsolated { window?.level = .normal }
            },
        ]
        bringToFront(window)
    }

    /// Since macOS 14 activation is only a request, and a menu-bar-only app launched from Terminal or at login is
    /// usually refused: the window opened behind everything (seen 2026-12-14), and `orderFrontRegardless` alone still
    /// leaves it under the active app's window. It floats until clicked.
    private static func bringToFront(_ window: NSWindow) {
        if !window.isKeyWindow { window.level = .floating }
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    static func close() {
        window?.close()   // → willClose → dismissed()
    }

    private static func dismissed() {
        UserDefaults.standard.set(true, forKey: shownKey)
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        window = nil
    }
}

struct WelcomeView: View {
    let model: AppModel
    var onDone: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text("Welcome to Silens")
                    .font(.title2.weight(.semibold))
            }

            point(Image("MenuBarIcon"),
                  "Silens lives in the menu bar.",
                  "Click its wave icon in the menu bar to set each app's volume and balance, mute it, or choose the output device.")
            point(Image(systemName: "lock.shield"),
                  "One permission, asked once.",
                  "The first time you change an app's volume, macOS asks you to allow Silens to record system audio. Silens needs it to change other apps' volume. Audio is processed live on your Mac and is never recorded or sent anywhere.")

            Toggle("Open Silens at login", isOn: Binding(
                get: { model.launchAtLogin != .disabled },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button("Get Started", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private func point(_ icon: Image, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Permission not known yet and an adjusted app waits for its first sound: say what happens next.
struct PermissionPendingHint: View {
    var body: some View {
        Label {
            Text("Changes apply when the app plays sound. The first time, macOS asks you to allow Silens to record system audio.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
