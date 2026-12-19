// A stop ends the burst; the first edit of a new burst always signals.
struct TypingPulse {
    private var lastSignal: ContinuousClock.Instant?
    private var lastEdit: ContinuousClock.Instant?

    mutating func edit(at now: ContinuousClock.Instant) -> Bool {
        lastEdit = now
        if let lastSignal, now - lastSignal < .seconds(2) { return false }
        lastSignal = now
        return true
    }

    mutating func stopIfIdle(at now: ContinuousClock.Instant) -> Bool {
        guard let lastEdit, now - lastEdit >= .seconds(3) else { return false }
        return stop()
    }

    mutating func stop() -> Bool {
        defer { self = Self() }
        return lastSignal != nil
    }
}
