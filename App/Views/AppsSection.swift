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
            }
            let apps = model.visibleApps
            if apps.isEmpty {
                Text("No apps are playing audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(apps) { app in
                    AppRowView(app: app, model: model)
                }
            }
        }
        .silensSurface()
    }
}

/// One app: icon, name, status, mute, volume 0–200 %; the chevron reveals balance and reset.
struct AppRowView: View {
    let app: AudioApp
    let model: AppModel
    @State private var expanded = false

    private var volume: AppVolume { model.volume(for: app.id) }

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
                        .symbolEffect(.variableColor.iterative, isActive: !volume.muted)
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
                    Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                        .foregroundStyle(volume.muted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(volume.muted ? Text("Unmute \(app.name)") : Text("Mute \(app.name)"))

                Slider(value: gainBinding, in: 0...2)
                    .disabled(volume.muted)
                    .accessibilityLabel(Text("Volume of \(app.name)"))
                    .accessibilityValue(Text(Double(volume.gain), format: .percent.precision(.fractionLength(0))))

                Text(Double(volume.gain), format: .percent.precision(.fractionLength(0)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(volume.gain > 1 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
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
                    Text("R")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Button("Reset") { model.resetVolume(for: app.id) }
                        .controlSize(.small)
                        .silensButtonStyle()
                        .disabled(volume == .unity)
                }
            }
        }
        .padding(.vertical, 2)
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
