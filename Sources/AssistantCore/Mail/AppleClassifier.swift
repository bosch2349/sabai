import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Labels one candidate mail. Real: the on-device Apple model. Tests: a fake.
public protocol MailLabeler {
    /// nil when usable, else a short reason it is not.
    func unavailableReason() -> String?
    /// A category id, "none" (ads and the like), or "error" when generation failed twice.
    func label(subject: String, sender: String, snippet: String) async throws -> String
}

public enum AppleClassifier {
    public static let prompt = """
    Choose what kind of money-related mail this is for the user.
    trial_ending = a free trial is about to end, price_change = a price increase or change for a service in use,
    refund = a refund was processed, points_expiring = points, miles or coupons are about to expire,
    subscription = a recurring payment or subscription renewal charge,
    receipt = a one-time payment or order receipt, none = ads, discount promotions, shipping notices, newsletters and everything else.
    Ads and promotions are none even when they contain words like "subscription", "free" or "price".
    """

    public static func makeLabeler() -> MailLabeler? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return SystemLabeler() }
        #endif
        return nil
    }

    /// The model may take this long for all mails (as in the Python scan), then the rule result is kept.
    public static let overallLimit: TimeInterval = 1800

    /// Re-labels rule candidates with the model and drops "none". Without a usable model, or past the time limit,
    /// the rule result is kept. Cancellation is passed on, never turned into a result.
    public static func refine(_ items: [MailItem], labeler: MailLabeler?, limit: TimeInterval = overallLimit,
                              note: (String) -> Void = { fputs($0 + "\n", stderr) }) async throws -> (items: [MailItem], method: String) {
        guard !items.isEmpty else { return (items, "rules") }
        guard let labeler, labeler.unavailableReason() == nil else {
            note("On-device model unavailable (\(labeler?.unavailableReason() ?? "needs macOS 26 or later")) — using rules only")
            return (items, "rules")
        }
        do {
            let refined = try await withThrowingTaskGroup(of: [MailItem]?.self) { group -> [MailItem] in
                group.addTask { try await relabel(items, labeler) }
                group.addTask { try await Task.sleep(nanoseconds: UInt64(limit * 1e9)); return nil }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let done = first else { throw TimedOut() }
                return done
            }
            return (refined.filter { $0.category != "none" }, "rules + on-device Apple model")
        } catch is TimedOut {
            note("On-device model took too long — using rules only")
            return (items, "rules")
        }
    }

    private struct TimedOut: Error {}

    private static func relabel(_ items: [MailItem], _ labeler: MailLabeler) async throws -> [MailItem] {
        var refined = items
        for i in refined.indices {
            try Task.checkCancellation()
            let label = try await labeler.label(subject: refined[i].subject, sender: refined[i].sender, snippet: refined[i].snippet)
            if MailRules.label(label) != nil || label == "none" { refined[i].category = label }
        }
        return refined
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
@Generable
enum MoneyMailKind: String {
    case trial_ending, price_change, refund, points_expiring, subscription, receipt, none
}

@available(macOS 26, *)
@Generable
struct MailVerdict {
    @Guide(description: "One sentence on what this mail is about (an ad, or a real payment, refund or price change)")
    var summary: String
    var kind: MoneyMailKind
}

@available(macOS 26, *)
struct SystemLabeler: MailLabeler {
    func unavailableReason() -> String? {
        if case .available = SystemLanguageModel.default.availability { return nil }
        return "\(SystemLanguageModel.default.availability)"
    }

    func label(subject: String, sender: String, snippet: String) async throws -> String {
        let text = "Sender: \(sender)\nSubject: \(subject)\nStart of body: \(snippet)"
        for _ in 0..<2 {   // generation sometimes fails; try once more
            let session = LanguageModelSession(instructions: AppleClassifier.prompt)
            do {
                let answer = try await session.respond(to: text, generating: MailVerdict.self, options: GenerationOptions(sampling: .greedy))
                return answer.content.kind.rawValue
            } catch is CancellationError { throw CancellationError() } catch { try Task.checkCancellation() }
        }
        return "error"
    }
}
#endif
