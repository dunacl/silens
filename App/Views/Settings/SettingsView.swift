import AppKit
import Preferences
import TapEngine
import SwiftUI

/// Settings window (spec F6). Changes apply immediately; there is no Save button.
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            GeneralSettingsView(preferences: model.preferences)
                .tabItem { Label("General", systemImage: "gearshape") }
            AppsSettingsView(model: model)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
            AppearanceSettingsView(preferences: model.preferences)
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            PermissionsSettingsView(permission: model.engineStatus.permission)
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
            AboutSettingsView(usesPreciseGrouping: model.usesPreciseGrouping)
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.silensStyle, model.preferences.value.style)
    }
}

/// One settings tab: cards (`.silensSurface()`) on a window background that follows the style (spec F7),
/// so the Settings window changes with Liquid Glass / Classic like the menu does.
struct SettingsPage<Content: View>: View {
    @Environment(\.silensStyle) private var style
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder var content: Content

    var body: some View {
        let page = VStack(alignment: .leading, spacing: 12) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        if #available(macOS 26, *), Theme.effectiveStyle(style, reduceTransparency: reduceTransparency) == .liquidGlass {
            GlassEffectContainer(spacing: 12) { page }
                .containerBackground(.ultraThinMaterial, for: .window)
        } else {
            page.containerBackground(Color(nsColor: .windowBackgroundColor), for: .window)
        }
    }
}

/// A label on the left, its control on the right — one row inside a card.
struct SettingsRow<Control: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var control: Control

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            control
        }
    }
}

/// Explanatory text under a card.
struct SettingsNote: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

struct GeneralSettingsView: View {
    @Bindable var preferences: PreferencesStore

    var body: some View {
        SettingsPage {
            VStack(spacing: 10) {
                SettingsRow(title: "Show recently active apps") {
                    Toggle("Show recently active apps", isOn: $preferences.value.showRecentApps)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                Divider()
                SettingsRow(title: "Keep them listed for") {
                    Picker("Keep them listed for", selection: $preferences.value.recentMinutes) {
                        ForEach(Preferences.recentMinuteChoices, id: \.self) { minutes in
                            Text("\(minutes) minutes").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .disabled(!preferences.value.showRecentApps)
            }
            .silensSurface()
            SettingsNote("Apps that played recently stay in the menu, so you can adjust them before they play again.")
        }
    }
}

struct AppearanceSettingsView: View {
    @Bindable var preferences: PreferencesStore
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        SettingsPage {
            VStack(spacing: 10) {
                SettingsRow(title: "Style") {
                    Picker("Style", selection: $preferences.value.style) {
                        Text("Liquid Glass").tag(AppearanceStyle.liquidGlass)
                        Text("Classic").tag(AppearanceStyle.classic)
                    }
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!Theme.isLiquidGlassAvailable)
                }
                Divider()
                SettingsRow(title: "Theme") {
                    Picker("Theme", selection: $preferences.value.theme) {
                        Text("System").tag(ThemeChoice.system)
                        Text("Light").tag(ThemeChoice.light)
                        Text("Dark").tag(ThemeChoice.dark)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .silensSurface()

            if !Theme.isLiquidGlassAvailable {
                SettingsNote("Liquid Glass requires macOS 26 or later. Classic is used.")
            } else if reduceTransparency && preferences.value.style == .liquidGlass {
                SettingsNote("Reduce Transparency is on in System Settings, so Classic is used.")
            }
        }
    }
}

struct PermissionsSettingsView: View {
    let permission: CapturePermission

    var body: some View {
        SettingsPage {
            VStack(spacing: 10) {
                SettingsRow(title: "System audio recording") {
                    switch permission {
                    case .granted:
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .likelyDenied:
                        Label("Probably not allowed", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    case .unknown:
                        Text("Not known yet")
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                HStack {
                    Spacer()
                    Button("Open Privacy & Security Settings…") { PrivacySettings.open() }
                    .silensButtonStyle()
                }
            }
            .silensSurface()
            SettingsNote("Silens asks for “System Audio Recording Only” permission the first time you change an app's volume. Audio is processed live on your Mac and is never recorded or sent anywhere.")
            SettingsNote("macOS doesn't let apps check this permission, so Silens infers it: it is known once an adjusted app plays sound.")
        }
    }
}

struct AboutSettingsView: View {
    let usesPreciseGrouping: Bool

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return String(localized: "Version \(short) (\(build))")
    }

    var body: some View {
        SettingsPage {
        VStack(spacing: 8) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text("Silens")
                .font(.title2.weight(.semibold))
            Text(version)
                .foregroundStyle(.secondary)
            Text("Per-app volume for macOS.")
            Text(usesPreciseGrouping
                 ? "App grouping: precise"
                 : "App grouping: basic (Safari and other WebKit apps may share one row)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .silensSurface()
        }
    }
}
