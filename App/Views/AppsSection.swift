import AppKit
import ProcessMonitor
import SwiftUI
import UniformTypeIdentifiers

struct AppsSection: View {
    let apps: [AudioApp]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apps")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            if apps.isEmpty {
                Text("No apps are playing audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(apps) { app in
                    AppRowView(app: app)
                }
            }
        }
        .silensSurface()
    }
}

struct AppRowView: View {
    let app: AudioApp

    var body: some View {
        HStack(spacing: 8) {
            AppIcon(bundlePath: app.bundlePath)
                .frame(width: 20, height: 20)
            Text(app.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if app.isPlaying {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, isActive: true)
                    .foregroundStyle(.tint)
            } else {
                Text("Recently")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.isPlaying ? Text("\(app.name), playing") : Text("\(app.name), played recently"))
    }
}

private struct AppIcon: View {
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
