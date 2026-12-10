import Foundation

/// Tracks whether the latest press of a hold-to-repeat hotkey is still down.
///
/// Hotkey callbacks arrive outside actor isolation and the work they start
/// hops to the main actor, where a release could otherwise be handled before
/// its own press — leaving a repeat that nothing stops. Both callbacks update
/// this synchronously instead, so a release is never lost or reordered.
final class KeyHoldTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var latestPress = 0
    private var releasedThrough = 0

    /// A key went down. Returns the token that identifies this press.
    func press() -> Int {
        lock.lock()
        defer { lock.unlock() }
        latestPress += 1
        return latestPress
    }

    /// A key came up: no press made so far is held any longer.
    func release() {
        lock.lock()
        releasedThrough = latestPress
        lock.unlock()
    }

    /// True while `token` is the latest press and has not been released.
    func isHeld(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return token == latestPress && token > releasedThrough
    }
}
