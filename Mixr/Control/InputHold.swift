import Foundation

/// Push-to-talk lease on the microphone (deckOS docs/protocol.md 9.2 `input.setMuted`
/// `holdSeconds`, security.md 8): a client unmutes the default input for a short lease and keeps
/// renewing it while the key is held. Mixr mutes again when the lease runs out, when the holding
/// connection closes, and at the latest `maxHoldSeconds` after the hold began, so a lost key-up
/// or a crashed client never leaves the microphone open (deckOS security.md K7).
///
/// Pure value logic (no Core Audio, no clock), so it is easy to test.
struct InputHold: Equatable {
    /// Longest single lease a client may ask for.
    static let maxLeaseSeconds = 10.0
    /// Shortest lease; shorter requests are raised to it.
    static let minLeaseSeconds = 0.5
    /// A hold never lasts longer than this, however often it is renewed.
    static let maxHoldSeconds = 60.0

    enum Effect: Equatable { case unmute, mute, none }

    /// The connection holding the microphone open; nil when there is no hold.
    private(set) var owner: Int?
    private(set) var startedAt = 0.0
    private(set) var expiresAt = 0.0
    /// The hold ran out (lease or cap): renewals change nothing until the owner releases it.
    private(set) var spent = false

    /// A hold is open right now.
    var isActive: Bool { owner != nil && !spent }

    /// When `tick` has to run next; nil when there is nothing to wait for.
    var deadline: Double? { isActive ? expiresAt : nil }

    /// `input.setMuted { "muted": false, "holdSeconds": lease }` from `owner`.
    mutating func hold(owner: Int, lease: Double, now: Double) -> Effect {
        let lease = min(max(lease, Self.minLeaseSeconds), Self.maxLeaseSeconds)
        if self.owner == owner {
            // A renewal. After the hold ran out it stays muted until a release.
            guard !spent else { return .none }
            expiresAt = min(now + lease, startedAt + Self.maxHoldSeconds)
            return .unmute
        }
        // Another connection takes an open hold over: the 60 s cap keeps counting.
        if isActive {
            self.owner = owner
            expiresAt = min(now + lease, startedAt + Self.maxHoldSeconds)
            return .unmute
        }
        // A new hold.
        self.owner = owner
        startedAt = now
        expiresAt = now + min(lease, Self.maxHoldSeconds)
        spent = false
        return .unmute
    }

    /// An absolute `input.setMuted` without a lease (key up, the "mute all" key): ends any hold.
    mutating func release() {
        owner = nil
        spent = false
    }

    /// Time passed: mute once the lease or the cap ran out.
    mutating func tick(now: Double) -> Effect {
        guard isActive, now >= expiresAt else { return .none }
        spent = true
        return .mute
    }

    /// A connection closed: if it held the microphone open, mute at once.
    mutating func closed(owner: Int) -> Effect {
        guard self.owner == owner else { return .none }
        let wasActive = isActive
        release()
        return wasActive ? .mute : .none
    }
}
