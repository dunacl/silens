import SwiftUI

@main
struct SilensApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        #if DEBUG
        Snapshots.runIfRequested(model: model)
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: "speaker.wave.2")
                .accessibilityLabel(Text("Silens"))
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
        }
    }
}
