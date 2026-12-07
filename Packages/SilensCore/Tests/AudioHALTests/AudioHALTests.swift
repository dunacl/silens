import CoreAudio
import Darwin
import Testing
@testable import AudioHAL

// Read-only tests against the real HAL. They must pass on machines with no audio devices (CI runners),
// so device-specific checks only run when a device exists.

private let hasOutputDevice: Bool = {
    guard let dev = try? AudioObject.system.defaultOutputDevice() else { return false }
    return dev != .unknown
}()

@Suite("Value types")
struct ValueTypeTests {
    @Test func fourCCPrintable() {
        #expect(FourCC(kAudioHardwarePropertyDevices).description == "'dev#'")
        #expect(FourCC(UInt32(bitPattern: Int32(kAudioHardwareBadObjectError))).description == "'!obj'")
    }

    @Test func fourCCNonPrintableFallsBackToNumber() {
        #expect(FourCC(1).description == "1")
    }

    @Test func propertyAddressRawMapping() {
        let a = PropertyAddress.output(kAudioDevicePropertyStreams)
        #expect(a.raw.mSelector == kAudioDevicePropertyStreams)
        #expect(a.raw.mScope == kAudioObjectPropertyScopeOutput)
        #expect(a.raw.mElement == kAudioObjectPropertyElementMain)
        #expect(PropertyAddress.global(1).raw.mScope == kAudioObjectPropertyScopeGlobal)
        #expect(PropertyAddress.Scope.other(42).raw == 42)
    }

    @Test func errorDescribesOperationSelectorAndCode() {
        let e = HALError(status: OSStatus(kAudioHardwareBadObjectError), operation: .get, objectID: 7,
                         selector: kAudioObjectPropertyName)
        #expect(e.code == .badObject)
        #expect(e.description.contains("get"))
        #expect(e.description.contains("'lnam'"))
        #expect(e.description.contains("'!obj'"))
        #expect(e.description.contains("object 7"))
    }

    @Test func unknownStatusHasNoCode() {
        let e = HALError(status: -1, operation: .set, objectID: 1, selector: 1)
        #expect(e.code == nil)
    }
}

@Suite("System object (read-only)")
struct SystemObjectTests {
    @Test func systemObjectHasDeviceList() throws {
        #expect(AudioObject.system.has(.global(kAudioHardwarePropertyDevices)))
        _ = try AudioObject.system.devices()   // may be empty on CI
    }

    @Test func processObjectListIsReadable() throws {
        _ = try AudioObject.system.processObjects()
    }

    @Test func processObjectsReportValidPIDs() throws {
        for process in try AudioObject.system.processObjects() {
            guard let pid = try? process.pid() else { continue }   // a process may exit mid-test
            #expect(pid > 0)
            _ = try? process.bundleID()
            _ = try? process.isRunningOutput()
        }
    }

    @Test func settingNonexistentDefaultOutputIsRejectedBeforeTheHAL() {
        // The HAL itself returns noErr for this (Phase 1 finding); AudioHAL must reject it without writing.
        do {
            try AudioObject.system.setDefaultOutputDevice(AudioObject(id: 0xDEAD_BEEF))
            Issue.record("expected an error")
        } catch {
            #expect(error.code == .badObject)
            #expect(error.operation == .set)
        }
    }
}

@Suite("Devices (read-only)", .enabled(if: hasOutputDevice, "needs an output device"))
struct DeviceTests {
    @Test func defaultOutputDeviceHasNameUIDAndRate() throws {
        let dev = try AudioObject.system.defaultOutputDevice()
        #expect(!(try dev.name()).isEmpty)
        #expect(!(try dev.deviceUID()).isEmpty)
        #expect(try dev.nominalSampleRate() > 0)
        #expect(try dev.hasOutput())
        #expect(try dev.classID() != 0)
    }

    @Test func settabilityIsQueryableWithoutWriting() throws {
        let dev = try AudioObject.system.defaultOutputDevice()
        _ = try dev.isSettable(.global(kAudioDevicePropertyNominalSampleRate))
        #expect(try !dev.isSettable(.global(kAudioDevicePropertyDeviceUID)))   // UIDs are read-only
    }

    @Test func everyListedDeviceHasAUID() throws {
        for dev in try AudioObject.system.devices() {
            #expect(!(try dev.deviceUID()).isEmpty)
        }
    }
}

@Suite("Errors")
struct ErrorTests {
    @Test func readingFromNonexistentObjectThrows() {
        let bogus = AudioObject(id: 0xDEAD_BEEF)
        #expect(!bogus.has(.global(kAudioObjectPropertyName)))
        do {
            _ = try bogus.name()
            Issue.record("expected an error")
        } catch {
            #expect(error.operation == .get)
            #expect(error.objectID == 0xDEAD_BEEF)
            #expect(error.selector == kAudioObjectPropertyName)
        }
    }

    @Test func wrongSizedReadThrows() {
        // kAudioDevicePropertyNominalSampleRate is a Float64; reading it as UInt8 must not succeed.
        guard hasOutputDevice, let dev = try? AudioObject.system.defaultOutputDevice() else { return }
        #expect(throws: HALError.self) { _ = try dev.read(.global(kAudioDevicePropertyNominalSampleRate), as: UInt8.self) }
    }
}

@Suite("Listening")
struct ListeningTests {
    @Test func listenerInstallsAndRemovesCleanly() async throws {
        let stream = try AudioObject.system.changes(of: .global(kAudioHardwarePropertyDefaultOutputDevice))
        let task = Task { for await _ in stream {} }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await task.value   // returns once the stream terminates and the listener is removed
    }

    @Test func listenerOnNonexistentObjectThrows() {
        #expect(throws: HALError.self) {
            _ = try AudioObject(id: 0xDEAD_BEEF).changes(of: .global(kAudioObjectPropertyName))
        }
    }
}
