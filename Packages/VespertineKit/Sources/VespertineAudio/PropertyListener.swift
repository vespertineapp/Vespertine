//
// Vespertine: one listener on one Core Audio property, the same for every part of the app that listens.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation

/// Calls `action` on `queue` whenever a property of a Core Audio object changes, until `cancel()` (or until it is let go).
public final class PropertyListener: @unchecked Sendable {
    public let object: AudioObjectID
    public let address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private let lock = NSLock()
    private var listening = true

    /// nil when Core Audio refuses the listener (an object that is gone, a property it doesn't have).
    public init?(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, queue: DispatchQueue,
                 _ action: @escaping @Sendable () -> Void) {
        let block: AudioObjectPropertyListenerBlock = { @Sendable (_: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>) in action() }
        var a = address
        guard AudioObjectAddPropertyListenerBlock(object, &a, queue, block) == noErr else { return nil }
        self.object = object
        self.address = address
        self.queue = queue
        self.block = block
    }

    /// Listeners on each of `addresses` that Core Audio accepted.
    public static func all(_ object: AudioObjectID, _ addresses: [AudioObjectPropertyAddress], queue: DispatchQueue,
                           _ action: @escaping @Sendable () -> Void) -> [PropertyListener] {
        addresses.compactMap { (address: AudioObjectPropertyAddress) -> PropertyListener? in PropertyListener(object, address, queue: queue, action) }
    }

    /// Stops the listener. Calling it again does nothing.
    public func cancel() {
        guard lock.withLock({ () -> Bool in defer { listening = false }; return listening }) else { return }
        var a = address
        AudioObjectRemovePropertyListenerBlock(object, &a, queue, block)
    }

    deinit { cancel() }
}
