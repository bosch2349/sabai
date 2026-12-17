import Foundation

/// Spaces out starts to at most `perSecond` per second. Gmail: 15,000 units/min per user, a message read costs 5.
actor Throttle {
    private let gap: Double
    private var next = 0.0

    init(perSecond: Double) { gap = 1 / perSecond }

    /// Seconds to wait before a request that arrives at `now`; reserves the slot.
    func reserve(now: Double) -> Double {
        next = max(next, now) + gap
        return next - gap - now
    }

    func wait() async throws {
        let delay = reserve(now: Date().timeIntervalSinceReferenceDate)
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
    }
}
