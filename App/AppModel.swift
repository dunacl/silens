import AudioHAL
import CoreAudio
import Observation

/// App state for the UI. Phase 1: just the current output device, kept up to date via AudioHAL.
@MainActor
@Observable
final class AppModel {
    private(set) var outputDeviceName: String?
    private(set) var lastError: String?

    @ObservationIgnored private var watchTask: Task<Void, Never>?

    init() {
        refresh()
        watchDefaultOutput()
    }

    func refresh() {
        do {
            let device = try AudioObject.system.defaultOutputDevice()
            outputDeviceName = device == .unknown ? nil : try device.name()
            lastError = nil
        } catch {
            outputDeviceName = nil
            lastError = error.description
        }
    }

    private func watchDefaultOutput() {
        guard let changes = try? AudioObject.system.changes(of: .global(kAudioHardwarePropertyDefaultOutputDevice)) else {
            return
        }
        watchTask = Task { [weak self] in
            for await _ in changes {
                self?.refresh()
            }
        }
    }
}
