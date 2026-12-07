import CoreAudio

/// A Core Audio property address (selector + scope + element), as a Swift value.
public struct PropertyAddress: Sendable, Hashable {
    public enum Scope: Sendable, Hashable {
        case global, input, output, playThrough
        case other(AudioObjectPropertyScope)

        public var raw: AudioObjectPropertyScope {
            switch self {
            case .global: kAudioObjectPropertyScopeGlobal
            case .input: kAudioObjectPropertyScopeInput
            case .output: kAudioObjectPropertyScopeOutput
            case .playThrough: kAudioObjectPropertyScopePlayThrough
            case .other(let s): s
            }
        }
    }

    public var selector: AudioObjectPropertySelector
    public var scope: Scope
    public var element: AudioObjectPropertyElement

    public init(_ selector: AudioObjectPropertySelector, scope: Scope = .global,
                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) {
        self.selector = selector
        self.scope = scope
        self.element = element
    }

    public static func global(_ selector: AudioObjectPropertySelector) -> Self { .init(selector) }
    public static func output(_ selector: AudioObjectPropertySelector) -> Self { .init(selector, scope: .output) }
    public static func input(_ selector: AudioObjectPropertySelector) -> Self { .init(selector, scope: .input) }

    public var raw: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope.raw, mElement: element)
    }
}
