import CoreAudio
import Dispatch

extension AudioObject {
    /// All HAL listener callbacks arrive on this serial queue, never on the main thread.
    static let listenerQueue = DispatchQueue(label: "cl.hint.Silens.AudioHAL.listeners")

    /// A stream that yields whenever the property changes. Notifications are coalesced
    /// (a burst of changes yields at most one pending element): read the current value after each element.
    /// Ending iteration (or cancelling the consuming task) removes the HAL listener.
    public func changes(of address: PropertyAddress) throws(HALError) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let listener = Listener(object: self, address: address) { continuation.yield() }
        try listener.install()
        continuation.onTermination = { _ in listener.remove() }
        return stream
    }
}

/// Owns one installed HAL listener block. The block value must be kept to remove it later.
private final class Listener: @unchecked Sendable {
    // Immutable after init; `remove()` may be called from any thread but only once (guarded by `onTermination`).
    private let object: AudioObject
    private let address: PropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init(object: AudioObject, address: PropertyAddress, onChange: @escaping @Sendable () -> Void) {
        self.object = object
        self.address = address
        self.block = { _, _ in onChange() }
    }

    func install() throws(HALError) {
        var raw = address.raw
        try check(AudioObjectAddPropertyListenerBlock(object.id, &raw, AudioObject.listenerQueue, block),
                  .addListener, object.id, address)
    }

    func remove() {
        var raw = address.raw
        AudioObjectRemovePropertyListenerBlock(object.id, &raw, AudioObject.listenerQueue, block)
    }
}
