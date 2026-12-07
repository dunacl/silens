import SwiftUI

@main
struct SilensApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: "speaker.wave.2")
                .accessibilityLabel(Text("Silens"))
        }
        .menuBarExtraStyle(.window)
    }
}
