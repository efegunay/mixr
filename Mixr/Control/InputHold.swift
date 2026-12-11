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
    /// The press the hold belongs to (`holdID`), nil for a client that sends none.
    private(set) var holdID: Int?
    private(set) var startedAt = 0.0
    private(set) var expiresAt = 0.0
    /// The hold ran out (lease or cap): renewals change nothing until the owner releases it.
    private(set) var spent = false
    /// Per connection, the largest `holdID` it sent. A new press must carry a larger one, so a late
    /// renewal of a press that ended never opens the microphone again (deckOS review B2).
    private var lastHoldID: [Int: Int] = [:]
    /// Connections without `holdID` whose hold was ended for them (wake, input change, a mute from
    /// elsewhere) while their key may still be down: their renewals open nothing until they send an
    /// absolute mute themselves (their key up).
    private var blocked: Set<Int> = []
    /// Every connection that held the current hold (takeovers included). When the hold ends, the
    /// ones that did not end it themselves are blocked like above, so none of them reopens it.
    private var holders: Set<Int> = []

    /// A hold is open right now.
    var isActive: Bool { owner != nil && !spent }

    /// When `tick` has to run next; nil when there is nothing to wait for.
    var deadline: Double? { isActive ? expiresAt : nil }

    /// `input.setMuted { "muted": false, "holdSeconds": lease, "holdID"? }` from `owner`.
    /// The same `holdID` renews; a larger one is a new press. Without `holdID` every call from
    /// the owner renews (older clients).
    mutating func hold(owner: Int, holdID: Int? = nil, lease: Double, now: Double) -> Effect {
        let lease = min(max(lease, Self.minLeaseSeconds), Self.maxLeaseSeconds)
        if self.owner == owner, self.holdID == holdID {
            // A renewal. After the hold ran out it stays muted until a release.
            guard !spent else { return .none }
            holders.insert(owner)
            expiresAt = min(now + lease, startedAt + Self.maxHoldSeconds)
            return .unmute
        }
        if let holdID {
            // Not a renewal of the open hold: only a press newer than any this connection sent.
            if let last = lastHoldID[owner], holdID <= last { return .none }
            lastHoldID[owner] = holdID
        } else if blocked.contains(owner) {
            return .none
        }
        // Another connection takes an open hold over: the 60 s cap keeps counting.
        if isActive {
            holders.insert(owner)
            self.owner = owner
            self.holdID = holdID
            expiresAt = min(now + lease, startedAt + Self.maxHoldSeconds)
            return .unmute
        }
        // A new hold.
        holders = [owner]
        self.owner = owner
        self.holdID = holdID
        startedAt = now
        expiresAt = now + min(lease, Self.maxHoldSeconds)
        spent = false
        return .unmute
    }

    /// The owner's own absolute `input.setMuted` without a lease (its key up): ends any hold.
    mutating func release() {
        holders = []
        owner = nil
        holdID = nil
        spent = false
    }

    /// An absolute `input.setMuted` from connection `sender` (key up, the "mute all" key); nil when
    /// it came from Mixr itself. Ends any hold. A sender's own mute also lifts its block.
    mutating func release(by sender: Int?) {
        if let sender { blocked.remove(sender) }
        end(except: sender)
    }

    /// The hold is ended for its holders (wake, input change, a mute from elsewhere): later
    /// renewals of that press never reopen the microphone (deckOS review B2).
    mutating func revoke() {
        end(except: nil)
    }

    /// Ends the hold. Every connection that held it, except `sender` (whose own mute is its key
    /// up), is blocked until it sends an absolute mute: a client without `holdID` (or one that
    /// leaves it out) cannot reopen it with its next renewal. Clients with `holdID` are refused by
    /// `lastHoldID` anyway.
    private mutating func end(except sender: Int?) {
        if owner != nil {
            blocked.formUnion(holders.subtracting(sender.map { [$0] } ?? []))
        }
        release()
    }

    /// Time passed: mute once the lease or the cap ran out.
    mutating func tick(now: Double) -> Effect {
        guard isActive, now >= expiresAt else { return .none }
        spent = true
        return .mute
    }

    /// A connection closed: if it held the microphone open, mute at once.
    mutating func closed(owner: Int) -> Effect {
        lastHoldID[owner] = nil
        blocked.remove(owner)
        guard self.owner == owner else { return .none }
        let wasActive = isActive
        end(except: owner)
        return wasActive ? .mute : .none
    }
}
