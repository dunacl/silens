import SwiftUI

struct MenuView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Silens")
                .font(.headline)

            Label {
                if let name = model.outputDeviceName {
                    Text("Output: \(name)")
                } else {
                    Text("No output device")
                }
            } icon: {
                Image(systemName: "hifispeaker")
            }
            .foregroundStyle(.secondary)

            Divider()

            Button("Quit Silens") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }
}
