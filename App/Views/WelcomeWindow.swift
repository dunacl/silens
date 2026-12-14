import AppKit
import SwiftUI

/// First-launch welcome (Phase 5 onboarding): where Silens lives, the one permission it asks for and why, and
/// "Open at login". Shown once; reopened from Settings → About.
@MainActor
enum Welcome {
    static let shownKey = "welcomeShown"
    private static var window: NSWindow?

    static func showIfFirstLaunch(model: AppModel, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: shownKey) else { return }
        defaults.set(true, forKey: shownKey)
        show(model: model)
    }

    static func show(model: AppModel) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate()
            return
        }
        let controller = NSHostingController(rootView: WelcomeView(model: model) { close() })
        let window = NSWindow(contentViewController: controller)
        window.title = String(localized: "Welcome to Silens")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()   // menu-bar-only apps don't come forward on their own
    }

    static func close() {
        window?.close()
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

            point("speaker.wave.2",
                  "Silens lives in the menu bar.",
                  "Click its speaker icon to set each app's volume and balance, mute it, or choose the output device.")
            point("lock.shield",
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

    private func point(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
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
