import CoreAudio
import OutputDevices
import SwiftUI

struct OutputSection: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Output")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            if model.devices.devices.isEmpty {
                Text("No output devices")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Picker(selection: deviceSelection) {
                    ForEach(model.devices.devices) { device in
                        Label(device.name, systemImage: device.transport.symbolName)
                            .tag(device.id)
                    }
                } label: {
                    Text("Output device")
                }
                .labelsHidden()

                volumeControl
            }
        }
        .silensSurface()
    }

    @ViewBuilder
    private var volumeControl: some View {
        if model.devices.defaultDevice?.hasSettableVolume == true, let volume = model.devices.volume {
            HStack(spacing: 6) {
                Image(systemName: "speaker.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: Binding(get: { Double(volume) }, set: { model.setVolume(Float($0)) }), in: 0...1)
                    .accessibilityLabel(Text("Output volume"))
                    .accessibilityValue(Text(volume, format: .percent.precision(.fractionLength(0))))
                Image(systemName: "speaker.wave.3.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        } else {
            Text("This device's volume is set on the device itself.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var deviceSelection: Binding<AudioObjectID> {
        Binding(
            get: { model.devices.defaultDeviceID ?? 0 },
            set: { model.selectDevice($0) }
        )
    }
}
