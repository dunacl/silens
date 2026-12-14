import AppKit
import Preferences
import TapEngine
import SwiftUI

/// Settings window (spec F6). Changes apply immediately; there is no Save button.
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            GeneralSettingsView(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            AppsSettingsView(model: model)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
            AppearanceSettingsView(preferences: model.preferences)
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            PermissionsSettingsView(permission: model.engineStatus.permission)
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
            AboutSettingsView(model: model)
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.silensStyle, model.preferences.value.style)
        .onAppear { model.refreshSystemSettings() }   // F4/F5 may have changed in System Settings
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
    let model: AppModel
    @Bindable private var preferences: PreferencesStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    init(model: AppModel) {
        self.model = model
        preferences = model.preferences
    }

    var body: some View {
        SettingsPage {
            VStack(spacing: 10) {
                SettingsRow(title: "Open at login") {
                    Toggle("Open at login", isOn: Binding(
                        get: { model.launchAtLogin != .disabled },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
                if model.launchAtLogin == .requiresApproval {
                    Divider()
                    HStack {
                        Text("Allow Silens in System Settings → General → Login Items & Extensions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Open Login Items Settings…") { LaunchAtLogin.openSystemSettings() }
                            .silensButtonStyle()
                    }
                }
                if let error = model.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .silensSurface()

            VStack(spacing: 10) {
                SettingsRow(title: "Alert volume") {
                    if let volume = model.alertVolume {
                        HStack(spacing: 6) {
                            Image(systemName: "speaker.fill")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Slider(value: Binding(get: { volume }, set: { model.setAlertVolume($0) }), in: 0...1)
                                .frame(width: 180)
                                .accessibilityLabel(Text("Alert volume"))
                                .accessibilityValue(Text(volume, format: .percent.precision(.fractionLength(0))))
                            Image(systemName: "speaker.wave.3.fill")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    } else {
                        Text("Not available")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .silensSurface()
            SettingsNote("How loud alerts and interface sounds play, relative to the output volume. The same setting as Alert volume in System Settings → Sound.")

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

            VStack(spacing: 10) {
                SettingsRow(title: "Debug log") {
                    Toggle("Debug log", isOn: Binding(
                        get: { model.isDebugLogOpen },
                        set: { show in
                            if show {
                                openWindow(id: DebugLogWindow.id)
                                NSApplication.shared.activate()   // menu-bar-only apps don't come forward on their own
                            } else {
                                dismissWindow(id: DebugLogWindow.id)
                            }
                        }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
            }
            .silensSurface()
            SettingsNote("Shows what Silens' audio engine is doing, live, in a separate window: useful when reporting a problem. Nothing is recorded or sent anywhere.")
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
    /// A name, not translated: only the label around it is.
    static let mainContributor = "Jorge Valencia"

    let model: AppModel
    private var usesPreciseGrouping: Bool { model.usesPreciseGrouping }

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
            Text("Main contributor: \(Self.mainContributor)")
                .foregroundStyle(.secondary)
            Text(usesPreciseGrouping
                 ? "App grouping: precise"
                 : "App grouping: basic (Safari and other WebKit apps may share one row)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Free software under the GNU GPL v3.0.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Show Welcome…") { Welcome.show(model: model) }
                .silensButtonStyle()
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .silensSurface()
        }
    }
}
