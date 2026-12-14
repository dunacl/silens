#if DEBUG
import AppKit
import Preferences
import SwiftUI

/// Debug only: `Silens --snapshot-dir <dir>` renders the menu in every style × theme to PNGs and quits.
/// Lets us check the Theme layer without screen-recording permission (renders inside our own process).
@MainActor
enum Snapshots {
    static func runIfRequested(model: AppModel) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot-dir"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))   // let the monitors publish
            // If afplay is playing (see the snapshot instructions), show it adjusted: 50 %, balance right.
            let adjusted = model.visibleApps.first { $0.name == "afplay" }
            if let adjusted { model.setVolume(.init(gain: 0.5, pan: 0.4), for: adjusted.id) }
            try? await Task.sleep(for: .milliseconds(800))
            for style in AppearanceStyle.allCases {
                for theme in [ThemeChoice.light, .dark] {
                    render(model: model, style: style, theme: theme,
                           to: dir.appendingPathComponent("menu-\(style.rawValue)-\(theme.rawValue).png"))
                }
            }
            for theme in [ThemeChoice.light, .dark] {
                renderView(GeneralSettingsView(model: model).environment(\.silensStyle, .classic).frame(width: 480),
                           theme: theme, to: dir.appendingPathComponent("settings-general-classic-\(theme.rawValue).png"))
                renderView(AppearanceSettingsView(preferences: model.preferences).environment(\.silensStyle, .classic).frame(width: 480),
                           theme: theme, to: dir.appendingPathComponent("settings-appearance-classic-\(theme.rawValue).png"))
                renderView(AppsSettingsView(model: model).environment(\.silensStyle, .classic).frame(width: 480),
                           theme: theme, to: dir.appendingPathComponent("settings-apps-classic-\(theme.rawValue).png"))
                renderView(PermissionsSettingsView(permission: .granted).environment(\.silensStyle, .classic).frame(width: 480),
                           theme: theme, to: dir.appendingPathComponent("settings-permissions-classic-\(theme.rawValue).png"))
                renderView(AboutSettingsView(model: model).environment(\.silensStyle, .classic).frame(width: 480),
                           theme: theme, to: dir.appendingPathComponent("settings-about-classic-\(theme.rawValue).png"))
            }
            for theme in [ThemeChoice.light, .dark] {
                renderView(WelcomeView(model: model), theme: theme,
                           to: dir.appendingPathComponent("welcome-\(theme.rawValue).png"))
                renderView(VStack(alignment: .leading, spacing: 12) { PermissionPendingHint(); PermissionBanner() }
                               .padding().frame(width: 320),
                           theme: theme, to: dir.appendingPathComponent("permission-states-\(theme.rawValue).png"))
            }
            // Live propagation: one hosted view, flip the stored preference, snapshot after each change.
            let original = model.preferences.value.style
            let live = LiveHost(model: model)
            for style in [AppearanceStyle.classic, .liquidGlass, .classic] {
                model.preferences.value.style = style
                try? await Task.sleep(for: .milliseconds(300))
                live.snapshot(to: dir.appendingPathComponent("live-\(style.rawValue)-\(Int(Date().timeIntervalSince1970 * 1000) % 100000).png"))
            }
            model.preferences.value.style = original
            if let adjusted { model.resetVolume(for: adjusted.id) }
            // Not `terminate`: its quit handler waits for work that needs the main actor, which this task holds
            // (deadlock). Release every adjusted app directly, then exit.
            await model.shutdown()
            exit(0)
        }
    }

    @MainActor final class LiveHost {
        let host: NSHostingView<MenuView>
        let window: NSWindow
        init(model: AppModel) {
            host = NSHostingView(rootView: MenuView(model: model))
            host.appearance = NSAppearance(named: .darkAqua)
            window = NSWindow(contentRect: NSRect(origin: .init(x: 200, y: 200), size: host.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
        }
        func snapshot(to url: URL) {
            host.layoutSubtreeIfNeeded()
            Snapshots.writePNG(of: host, to: url)
        }
    }

    private static func render(model: AppModel, style: AppearanceStyle, theme: ThemeChoice, to url: URL) {
        renderView(MenuView(model: model, styleOverride: style), theme: theme, to: url)
    }

    /// PNG at 2× (Retina) whatever the window's screen: sharp in the README and in reviews.
    static func writePNG(of view: NSView, to url: URL, scale: CGFloat = 2) {
        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
                                         pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = bounds.size   // points: the view draws at `scale` pixels per point
        view.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func renderView(_ root: some View, theme: ThemeChoice, to url: URL) {
        let host = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .init(x: 200, y: 200), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = host.appearance
        window.backgroundColor = .clear
        window.isOpaque = false
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        host.display()
        writePNG(of: host, to: url)
        window.orderOut(nil)
    }
}
#endif
