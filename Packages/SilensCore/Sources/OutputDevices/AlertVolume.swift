import Foundation

/// The system **alert volume** (spec F4): how loud alerts and UI sounds play, as a fraction of the output volume —
/// the "Alert volume" slider in System Settings → Sound.
///
/// Read and written through Standard Additions (`get volume settings` / `set volume alert volume`), the documented
/// interface. macOS stores the value in the global preference `com.apple.sound.beep.volume` on a curve (60 % is
/// stored as 0.670, 2026-12-14), so the preference isn't written directly. The commands run in-process: no Apple
/// Events are sent to another app, so there is no Automation permission prompt.
///
/// `NSAppleScript` isn't thread-safe: main actor only. Each call takes a few milliseconds.
@MainActor
public enum AlertVolume {
    /// Current alert volume, 0…1; nil if it can't be read.
    public static func get() -> Double? {
        guard let result = run("alert volume of (get volume settings)"), result.descriptorType != typeNull,
              result.stringValue != "missing value" else { return nil }
        return Double(min(max(result.int32Value, 0), 100)) / 100
    }

    /// Sets the alert volume (0…1, applied in whole percent). Returns false if it didn't take.
    @discardableResult
    public static func set(_ volume: Double) -> Bool {
        let percent = Int((min(max(volume, 0), 1) * 100).rounded())
        guard run("set volume alert volume \(percent)") != nil, let readBack = get() else { return false }
        return Int((readBack * 100).rounded()) == percent
    }

    private static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}
