import AppKit
import ProcessMonitor
import SwiftUI
import TapEngine
import UniformTypeIdentifiers

struct AppsSection: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apps")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            if model.engineStatus.permission == .likelyDenied {
                PermissionBanner()
            } else if model.engineStatus.permission == .unknown,
                      model.engineStatus.states.values.contains(.waitingForAudio) {
                PermissionPendingHint()
            }
            let apps = model.visibleApps
            if apps.isEmpty {
                Text("No apps are playing audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if apps.count > Self.maxRowsWithoutScrolling {
                ScrollView {
                    rows(apps)
                }
                .frame(height: 360)
                .scrollIndicators(.automatic)
            } else {
                rows(apps)
            }
        }
        .silensSurface()
    }

    /// Past this many rows the list scrolls instead of growing the menu off-screen.
    static let maxRowsWithoutScrolling = 6

    private func rows(_ apps: [AudioApp]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(apps) { app in
                AppRowView(app: app, model: model)
            }
        }
    }
}

/// One app: icon, name, status, mute, volume 0–200 %; the chevron reveals balance and reset.
struct AppRowView: View {
    @Environment(\.menuIsVisible) private var menuIsVisible
    let app: AudioApp
    let model: AppModel
    @State private var expanded = AppRowView.expandAllForSnapshots

    private var volume: AppVolume { model.volume(for: app.id) }

    #if DEBUG
    static let expandAllForSnapshots = CommandLine.arguments.contains("--snapshot-dir")
    #else
    static let expandAllForSnapshots = false
    #endif

    /// VoiceOver: "Centered", "Left 40 %", "Right 40 %" rather than the slider's raw −1…1.
    private var balanceDescription: String {
        let pan = Double(volume.pan)
        if abs(pan) < 0.005 { return String(localized: "Centered") }
        let amount = abs(pan).formatted(.percent.precision(.fractionLength(0)))
        return pan < 0 ? String(localized: "Left \(amount)") : String(localized: "Right \(amount)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                AppIcon(bundlePath: app.bundlePath)
                    .frame(width: 20, height: 20)
                Text(app.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                StatusBadge(state: model.tapState(for: app.id))
                Spacer(minLength: 4)
                if app.isPlaying {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: menuIsVisible && !volume.muted)   // closed menu: no CPU
                        .foregroundStyle(volume.muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                        .accessibilityHidden(true)
                } else {
                    Text("Recently")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(expanded ? Text("Hide options for \(app.name)") : Text("Show options for \(app.name)"))
            }

            HStack(spacing: 6) {
                Button {
                    var v = volume
                    v.muted.toggle()
                    model.setVolume(v, for: app.id)
                } label: {
                    Image(systemName: speakerSymbol)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 18)
                        .foregroundStyle(volume.muted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(volume.muted ? Text("Unmute \(app.name)") : Text("Mute \(app.name)"))

                Slider(value: gainBinding, in: 0...2)
                    .background(alignment: .center) { UnityTick() }
                    .disabled(volume.muted)
                    .opacity(volume.muted ? 0.4 : 1)   // a muted app's level reads as inactive, not as "loud"
                    .accessibilityLabel(Text("Volume of \(app.name)"))
                    .accessibilityValue(Text(Double(volume.gain), format: .percent.precision(.fractionLength(0))))

                Text(Double(volume.gain), format: .percent.precision(.fractionLength(0)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(percentStyle)
                    .opacity(volume.muted ? 0.4 : 1)
                    .frame(width: 38, alignment: .trailing)
                    .accessibilityHidden(true)
            }

            if expanded {
                HStack(spacing: 6) {
                    Text("L")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Slider(value: panBinding, in: -1...1)
                        .accessibilityLabel(Text("Balance of \(app.name)"))
                        .accessibilityValue(Text(balanceDescription))
                    Text("R")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Button("Reset") { model.resetVolume(for: app.id) }
                        .accessibilityLabel(Text("Reset \(app.name)"))
                        .controlSize(.small)
                        .silensButtonStyle()
                        .disabled(volume == .unity)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var speakerSymbol: String {
        if volume.muted { return "speaker.slash.fill" }
        switch volume.gain {
        case 0: return "speaker.fill"
        case ..<0.5: return "speaker.wave.1.fill"
        case ...1: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    /// Unity reads as secondary; an adjusted level stands out; boost is orange (it can distort).
    private var percentStyle: AnyShapeStyle {
        if volume.gain > 1 { return AnyShapeStyle(.orange) }
        if volume.gain < 1 { return AnyShapeStyle(.primary) }
        return AnyShapeStyle(.secondary)
    }

    /// 0…200 %, snapping to 100 % near it so "back to normal" (= untapped) is easy to hit.
    private var gainBinding: Binding<Double> {
        Binding(
            get: { Double(volume.gain) },
            set: { new in
                var v = volume
                v.gain = abs(new - 1) < 0.04 ? 1 : Float(new)
                model.setVolume(v, for: app.id)
            }
        )
    }

    /// −1…+1, snapping to centre.
    private var panBinding: Binding<Double> {
        Binding(
            get: { Double(volume.pan) },
            set: { new in
                var v = volume
                v.pan = abs(new) < 0.06 ? 0 : Float(new)
                model.setVolume(v, for: app.id)
            }
        )
    }
}

/// A short mark at the slider's centre: 100 % (the app untouched), where the snap lands.
private struct UnityTick: View {
    var body: some View {
        Capsule()
            .fill(.tertiary)
            .frame(width: 2, height: 12)
            .accessibilityHidden(true)
    }
}

/// Small indicator of what the engine is doing for this app (nothing when untapped or working normally).
private struct StatusBadge: View {
    let state: TapState?

    var body: some View {
        switch state {
        case .starting:
            ProgressView()
                .controlSize(.mini)
                .help(Text("Starting…"))
        case .waitingForAudio:
            Image(systemName: "hourglass")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(Text("Takes effect when the app plays sound."))
                .accessibilityLabel(Text("Takes effect when the app plays sound."))
        case .failed(let message):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .help(Text("Couldn't change this app's volume. Retrying… (\(message))"))
                .accessibilityLabel(Text("Couldn't change this app's volume."))
        default:
            EmptyView()
        }
    }
}

struct PermissionBanner: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Silens can't hear apps yet", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            Text("Allow Silens under System Audio Recording Only in Privacy & Security. Until then, apps play at their normal volume.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Privacy & Security Settings…") { PrivacySettings.open() }
                .controlSize(.small)
                .silensButtonStyle()
        }
    }
}

enum PrivacySettings {
    static func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct AppIcon: View {
    let bundlePath: String?

    var body: some View {
        Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .accessibilityHidden(true)
    }

    private var icon: NSImage {
        if let bundlePath { return NSWorkspace.shared.icon(forFile: bundlePath) }
        return NSWorkspace.shared.icon(for: .unixExecutable)
    }
}
