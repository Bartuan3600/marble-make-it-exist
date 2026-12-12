/// One opt-in nudge for a pending review. Use a fresh ID for every revision.
/// Pass the live ID on visibility changes and ticks, never a captured timer's ID.
/// The host supplies only presence, pause and review state. No app or page content.
public struct ReviewReminder<ID: Equatable & Sendable>: Sendable {
    public struct Notice: Equatable, Sendable {
        private let token = UInt64.random(in: UInt64.min...UInt64.max)
        fileprivate init() {}
    }

    public var isEnabled = false {
        didSet { if !isEnabled { cancel() } }
    }
    public private(set) var visible: Notice?
    private var review: ID?
    private var expires: ContinuousClock.Instant?
    private var awaySince: ContinuousClock.Instant?
    private var snoozedUntil: ContinuousClock.Instant?
    private var finished = false

    public init() {}

    /// Returns only a newly due notice. Repeated polls don't replay an alert.
    public mutating func update(waitingFor id: ID?, away: Bool, paused: Bool = false,
                                now: ContinuousClock.Instant = .now) -> Notice? {
        if review != id {
            cancel()
            review = id
            expires = now + .seconds(1800)
            finished = !isEnabled
        }
        guard id != nil, isEnabled, let expires, now < expires else {
            cancel()
            return nil
        }
        guard away, !paused else {
            awaySince = nil
            visible = nil
            return nil
        }
        guard !finished else { return nil }
        if awaySince == nil { awaySince = now }
        guard let awaySince, now >= awaySince + .seconds(45),
              now >= (snoozedUntil ?? awaySince) else { return nil }
        finished = true
        visible = Notice()
        return visible
    }

    public mutating func snooze(_ notice: Notice, now: ContinuousClock.Instant = .now) {
        guard visible == notice else { return }
        visible = nil
        snoozedUntil = now + .seconds(300)
        finished = false
    }

    public mutating func dismiss(_ notice: Notice) {
        if visible == notice { cancel() }
    }

    private mutating func cancel() {
        visible = nil
        awaySince = nil
        snoozedUntil = nil
        finished = true
    }
}
