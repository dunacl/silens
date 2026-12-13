import AppKit
import Preferences
import SwiftUI

struct MenuView: View {
    let model: AppModel
    /// Debug snapshots render a given style without changing the user's preference.
    var styleOverride: AppearanceStyle? = nil
    @Environment(\.openSettings) private var openSettings
    @State private var isVisible = false

    var body: some View {
        SilensPanel {
            VStack(alignment: .leading, spacing: 10) {
                header
                AppsSection(model: model)
                OutputSection(model: model)
                if let error = model.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                footer
            }
        }
        .frame(width: 320)
        .environment(\.silensStyle, styleOverride ?? model.preferences.value.style)
        .environment(\.menuIsVisible, isVisible)
        .background(WindowVisibilityReader { isVisible = $0 })
    }

    private var header: some View {
        HStack {
            Text("Silens")
                .font(.headline)
            Spacer()
            Button {
                openSettings()
                NSApplication.shared.activate()   // menu-bar-only apps don't come forward on their own (spec F6)
            } label: {
                Image(systemName: "gearshape")
            }
            .silensButtonStyle()
            .help(Text("Settings…"))
            .accessibilityLabel(Text("Settings…"))
            .keyboardShortcut(",")
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Quit Silens") {
                NSApplication.shared.terminate(nil)
            }
            .silensButtonStyle()
            .keyboardShortcut("q")
        }
    }
}
