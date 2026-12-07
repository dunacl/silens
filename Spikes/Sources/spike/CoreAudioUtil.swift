import CoreAudio
import Foundation

struct CAError: Error, CustomStringConvertible {
    let status: OSStatus
    let what: String
    var description: String { "\(what) failed: \(status) \(fourCC(UInt32(bitPattern: status)))" }
}

func fourCC(_ u: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((u >> UInt32($0)) & 0xFF) }
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) { return "'" + String(decoding: bytes, as: UTF8.self) + "'" }
    return ""
}

func check(_ status: OSStatus, _ what: @autoclosure () -> String) throws {
    if status != noErr { throw CAError(status: status, what: what()) }
}

func addr(_ sel: AudioObjectPropertySelector,
          _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)

func hasProp(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
    var a = a
    return AudioObjectHasProperty(obj, &a)
}

func getValue<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ initial: T) throws -> T {
    var a = a
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    try check(AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value), "get \(fourCC(a.mSelector)) on \(obj)")
    return value
}

func setValue<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ value: T) throws {
    var a = a
    var value = value
    try check(AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), &value),
              "set \(fourCC(a.mSelector)) on \(obj)")
}

func getArray<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ zero: T) throws -> [T] {
    var a = a
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size), "size \(fourCC(a.mSelector))")
    var arr = [T](repeating: zero, count: Int(size) / MemoryLayout<T>.stride)
    try check(AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &arr), "get \(fourCC(a.mSelector))")
    return arr
}

func getString(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) throws -> String {
    var a = a
    var ref: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    try check(AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ref), "get \(fourCC(a.mSelector))")
    return ref?.takeRetainedValue() as String? ?? ""
}

// MARK: Devices

func defaultOutputDevice() throws -> AudioObjectID {
    try getValue(systemObject, addr(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0))
}

func deviceUID(_ dev: AudioObjectID) throws -> String {
    try getString(dev, addr(kAudioDevicePropertyDeviceUID))
}

func deviceName(_ dev: AudioObjectID) -> String {
    (try? getString(dev, addr(kAudioObjectPropertyName))) ?? "?"
}

func nominalSampleRate(_ dev: AudioObjectID) -> Double {
    (try? getValue(dev, addr(kAudioDevicePropertyNominalSampleRate), Float64(0))) ?? 0
}

func streamFormats(_ dev: AudioObjectID, scope: AudioObjectPropertyScope) -> [AudioStreamBasicDescription] {
    guard let streams = try? getArray(dev, addr(kAudioDevicePropertyStreams, scope), AudioObjectID(0)) else { return [] }
    return streams.compactMap { try? getValue($0, addr(kAudioStreamPropertyVirtualFormat), AudioStreamBasicDescription()) }
}

/// Latency components in frames for one direction of a device.
struct LatencyReport: CustomStringConvertible {
    var device: UInt32 = 0, safety: UInt32 = 0, stream: UInt32 = 0, buffer: UInt32 = 0, rate: Double = 0
    var totalFrames: UInt32 { device + safety + stream + buffer }
    var ms: Double { rate > 0 ? Double(totalFrames) / rate * 1000 : 0 }
    var description: String {
        String(format: "device %u + safety %u + stream %u + buffer %u = %u frames @ %.0f Hz = %.1f ms",
               device, safety, stream, buffer, totalFrames, rate, ms)
    }
}

func latency(_ dev: AudioObjectID, scope: AudioObjectPropertyScope) -> LatencyReport {
    var r = LatencyReport()
    r.device = (try? getValue(dev, addr(kAudioDevicePropertyLatency, scope), UInt32(0))) ?? 0
    r.safety = (try? getValue(dev, addr(kAudioDevicePropertySafetyOffset, scope), UInt32(0))) ?? 0
    r.buffer = (try? getValue(dev, addr(kAudioDevicePropertyBufferFrameSize, scope), UInt32(0))) ?? 0
    if let s = (try? getArray(dev, addr(kAudioDevicePropertyStreams, scope), AudioObjectID(0)))?.first {
        r.stream = (try? getValue(s, addr(kAudioStreamPropertyLatency), UInt32(0))) ?? 0
    }
    r.rate = nominalSampleRate(dev)
    return r
}

func fmtDescription(_ f: AudioStreamBasicDescription) -> String {
    let isFloat = f.mFormatFlags & kAudioFormatFlagIsFloat != 0
    let nonInterleaved = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    return String(format: "%.0f Hz, %u ch, %u-bit %@, %@", f.mSampleRate, f.mChannelsPerFrame, f.mBitsPerChannel,
                  isFloat ? "float" : "int", nonInterleaved ? "non-interleaved" : "interleaved")
}

func dBFS(_ peak: Float) -> String {
    peak <= 0.000_001 ? "  -inf" : String(format: "%6.1f", 20 * log10(peak))
}
