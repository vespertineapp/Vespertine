//
// Vespertine: one listener on one Core Audio property, the same for every part of the app that listens.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreAudio
import Foundation

/// Calls `action` on `queue` whenever a property of a Core Audio object changes, until `cancel()` (or until it is let go).
///
/// Not with `AudioObjectAddPropertyListenerBlock`: Core Audio removes a listener block only when the remove is handed the
/// very block object the add was, and Swift makes a new block for each call, even from a stored
/// `AudioObjectPropertyListenerBlock`. So the remove returned noErr and removed nothing: the listener went on being called
/// and kept what it captured. The volume relay put its listeners back at every device-list change, its device-list
/// listener among them, so their number doubled at each change, until the app held millions of them, grew by gigabytes
/// and kept a core busy putting back more.
///
/// Here Core Audio is handed a C function and a number, the same at the add and at the remove, so the remove finds the
/// listener. The number leads to the action through a table; a notice that comes after the remove finds nothing there,
/// and nothing it reaches has been freed.
public final class PropertyListener: @unchecked Sendable {
    public let object: AudioObjectID
    public let address: AudioObjectPropertyAddress
    private let key: UInt

    /// nil when Core Audio refuses the listener (an object that is gone, a property it doesn't have).
    public init?(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, queue: DispatchQueue,
                 _ action: @escaping @Sendable () -> Void) {
        let key = Self.table.add(queue: queue, action: action)
        var a = address
        guard AudioObjectAddPropertyListener(object, &a, Self.proc, UnsafeMutableRawPointer(bitPattern: key)) == noErr else {
            _ = Self.table.remove(key)
            return nil
        }
        self.object = object
        self.address = address
        self.key = key
    }

    /// Listeners on each of `addresses` that Core Audio accepted.
    public static func all(_ object: AudioObjectID, _ addresses: [AudioObjectPropertyAddress], queue: DispatchQueue,
                           _ action: @escaping @Sendable () -> Void) -> [PropertyListener] {
        addresses.compactMap { (address: AudioObjectPropertyAddress) -> PropertyListener? in PropertyListener(object, address, queue: queue, action) }
    }

    /// Stops the listener and lets go of its action; a notice already on its way is dropped. Calling it again does nothing.
    public func cancel() {
        guard Self.table.remove(key) else { return }
        var a = address
        AudioObjectRemovePropertyListener(object, &a, Self.proc, UnsafeMutableRawPointer(bitPattern: key))
    }

    deinit { cancel() }

    private static let table = Table()

    /// Called by Core Audio on its own thread; `client` is the listener's key, never an address.
    private static let proc: AudioObjectPropertyListenerProc = {
        (_: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>, client: UnsafeMutableRawPointer?) -> OSStatus in
        PropertyListener.table.notify(UInt(bitPattern: client))
        return noErr
    }

    private final class Table: @unchecked Sendable {
        private let lock = NSLock()
        private var actions: [UInt: (queue: DispatchQueue, action: @Sendable () -> Void)] = [:]
        private var last: UInt = 0

        func add(queue: DispatchQueue, action: @escaping @Sendable () -> Void) -> UInt {
            lock.withLock { () -> UInt in
                last += 1
                actions[last] = (queue, action)
                return last
            }
        }

        func remove(_ key: UInt) -> Bool {
            lock.withLock { () -> Bool in actions.removeValue(forKey: key) != nil }
        }

        /// Runs the action on its queue, unless the listener is cancelled by then.
        func notify(_ key: UInt) {
            guard let queue = lock.withLock({ () -> DispatchQueue? in actions[key]?.queue }) else { return }
            queue.async { [self] in
                guard let action = lock.withLock({ () -> (@Sendable () -> Void)? in actions[key]?.action }) else { return }
                action()
            }
        }
    }
}
