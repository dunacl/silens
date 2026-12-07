import AppKit
import ProcessMonitor
import SwiftUI
import TapEngine

/// Settings → Apps (F6): every app with a saved volume, running or not; reset one or all.
struct AppsSettingsView: View {
    let model: AppModel
    @State private var confirmResetAll = false

    private var rows: [(id: AppIdentity, volume: AppVolume, info: StoredAppInfo)] {
        model.volumes.entries
            .map { (id: $0.key, volume: $0.value, info: StoredAppInfo(id: $0.key, running: model.apps)) }
            .sorted { $0.info.name.localizedCaseInsensitiveCompare($1.info.name) == .orderedAscending }
    }

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 10) {
                if rows.isEmpty {
                    Text("No apps have custom volume yet. Change an app's volume from the menu bar.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider() }
                        HStack(spacing: 8) {
                            AppIcon(bundlePath: row.info.bundlePath)
                                .frame(width: 20, height: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.info.name)
                                    .lineLimit(1)
                                Text(summary(row.volume))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Reset") { model.resetVolume(for: row.id) }
                                .silensButtonStyle()
                                .accessibilityLabel(Text("Reset \(row.info.name)"))
                        }
                    }
                }
            }
            .silensSurface()

            HStack {
                SettingsNote("Settings are remembered per app and applied again whenever the app plays.")
                Spacer()
                Button("Reset All…") { confirmResetAll = true }
                    .silensButtonStyle()
                    .disabled(rows.isEmpty)
            }
        }
        .confirmationDialog("Reset all apps to 100 %?", isPresented: $confirmResetAll) {
            Button("Reset All", role: .destructive) { model.resetAllVolumes() }
        }
    }

    private func summary(_ v: AppVolume) -> String {
        var parts: [String] = []
        if v.muted { parts.append(String(localized: "Muted")) }
        parts.append(Double(v.gain).formatted(.percent.precision(.fractionLength(0))))
        if v.pan < 0 {
            parts.append(String(localized: "Left \(Double(-v.pan).formatted(.percent.precision(.fractionLength(0))))"))
        } else if v.pan > 0 {
            parts.append(String(localized: "Right \(Double(v.pan).formatted(.percent.precision(.fractionLength(0))))"))
        }
        return parts.joined(separator: " · ")
    }
}

/// Name and icon for a saved app that may not be running.
struct StoredAppInfo {
    let name: String
    let bundlePath: String?

    init(id: AppIdentity, running: [AudioApp]) {
        if let app = running.first(where: { $0.id == id }) {
            name = app.name
            bundlePath = app.bundlePath
            return
        }
        switch id {
        case .bundleID(let bundleID):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                bundlePath = url.path
            } else {
                name = bundleID
                bundlePath = nil
            }
        case .path(let path):
            name = (path as NSString).lastPathComponent
            bundlePath = path.hasSuffix(".app") ? path : nil
        }
    }
}
