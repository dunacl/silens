import AppKit
import Preferences
import SwiftUI

/// The single place that knows about Liquid Glass vs Classic (spec F7). Views use `.silensSurface()` and
/// `SilensPanel`, never `glassEffect` directly.
enum Theme {
    static var isLiquidGlassAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// The style actually drawn: Liquid Glass only on macOS 26+ and when Reduce Transparency is off.
    static func effectiveStyle(_ requested: AppearanceStyle, reduceTransparency: Bool) -> AppearanceStyle {
        guard requested == .liquidGlass, isLiquidGlassAvailable, !reduceTransparency else { return .classic }
        return .liquidGlass
    }

    /// Applies the light/dark choice app-wide (menu panel, Settings, alerts). `nil` follows the system.
    @MainActor
    static func apply(_ theme: ThemeChoice) {
        NSApplication.shared.appearance = switch theme {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

private struct SilensStyleKey: EnvironmentKey {
    static let defaultValue: AppearanceStyle = .liquidGlass
}

extension EnvironmentValues {
    /// The style the user requested; surfaces resolve the effective style themselves.
    var silensStyle: AppearanceStyle {
        get { self[SilensStyleKey.self] }
        set { self[SilensStyleKey.self] = newValue }
    }
}

/// A grouped section: a glass card on Liquid Glass; an opaque box with a hairline border on Classic.
private struct SurfaceModifier: ViewModifier {
    @Environment(\.silensStyle) private var style
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let padded = content.padding(10).frame(maxWidth: .infinity, alignment: .leading)
        if #available(macOS 26, *), Theme.effectiveStyle(style, reduceTransparency: reduceTransparency) == .liquidGlass {
            padded.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius + 4, style: .continuous))
        } else {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            padded
                .background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        }
    }
}

/// Buttons: glass on Liquid Glass, standard bordered on Classic.
private struct ButtonStyleModifier: ViewModifier {
    @Environment(\.silensStyle) private var style
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(macOS 26, *), Theme.effectiveStyle(style, reduceTransparency: reduceTransparency) == .liquidGlass {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func silensSurface(cornerRadius: CGFloat = 12) -> some View {
        modifier(SurfaceModifier(cornerRadius: cornerRadius))
    }

    func silensButtonStyle() -> some View {
        modifier(ButtonStyleModifier())
    }
}

/// Root of the menu panel. Liquid Glass: transparent over the system glass panel, surfaces grouped in a
/// `GlassEffectContainer` so they blend. Classic: an opaque window background, like pre-Tahoe menus.
struct SilensPanel<Content: View>: View {
    @Environment(\.silensStyle) private var style
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *), Theme.effectiveStyle(style, reduceTransparency: reduceTransparency) == .liquidGlass {
            GlassEffectContainer(spacing: 10) { content.padding(12) }
        } else {
            content
                .padding(12)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        }
    }
}
