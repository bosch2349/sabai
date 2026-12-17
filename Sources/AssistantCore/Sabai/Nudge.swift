import Foundation

/// Why Sabai needs the user during a task on a website. Questions are asked in the chat; only `wait` is done on the website itself. The words say nothing about the website or the task: others may see the screen.
public enum Nudge: String {
    case yes = "I need your OK before I go on."
    case wait = "I'm waiting for you on a website."
    case stuck = "I stopped and could use your help."
    case done = "I'm finished on the website. Come and have a look."
}

/// Once per absence: after a call it stays quiet until the user is back in Sabai. Only the end is still said.
public struct Nudger {
    private var called = false
    public init() {}

    public mutating func back() { called = false }
    public mutating func call(_ why: Nudge?, away: Bool) -> Nudge? {
        guard away, let why, !called || why == .done else { return nil }
        called = true
        return why
    }
}

extension BrowseRun.State {
    public var nudge: Nudge? {
        switch self {
        case .asking: return .yes
        case .waiting: return .wait
        case .paused, .question: return .stuck
        case .finished: return .done
        case .working, .stopped: return nil
        }
    }
}

extension CancelRun.State {
    public var nudge: Nudge? {
        switch self {
        case .asking: return .yes
        case .signIn, .needsUser: return .wait
        case .failed: return .stuck
        case .done: return .done
        case .starting, .working, .stopped: return nil
        }
    }
}
