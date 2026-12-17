import Foundation

/// Amounts are never spoken by the AI: the model sees none, and any that slip into a reply are replaced.
public enum AmountGuard {
    /// A best effort, not a promise: it catches the common ways to write an amount. The numbers on the cards come from code, not from this.
    private static let codes = "USD|KRW|EUR|GBP|JPY|CNY|INR|THB|AUD|CAD"
    private static let symbols = "$€£¥₩₹฿"
    private static let number = #"\d[\d,]*(?:\.\d+)?"#
    static let amount = try! NSRegularExpression(
        pattern: "(?:[\(symbols)]|\\b(?:\(codes))\\b)\\s*\(number)|\(number)\\s*(?:[\(symbols)]|(?:\(codes)|dollars?|euros?|pounds?|won|yen|rupees?|baht|cents?)\\b|원)",
        options: .caseInsensitive)

    public static func replacing(_ text: String, with words: String) -> String {
        amount.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: words))
    }

    /// For text the model reads (mail subjects, snippets, tool output).
    public static func forModel(_ text: String) -> String { replacing(text, with: "an amount shown below") }

    /// The last check on a reply before the user sees it.
    /// `mailShown`: the reply is about a mail on screen, so "it will cost…" repeats the mail and is no forecast.
    public static func checkedReply(_ text: String, mailShown: Bool = false) -> String {
        let clean = replacing(text, with: "the amount below")
        if mailShown { return clean }
        let predicts = clean.range(of: #"(will|['’]ll|going to)\b[\w\s]{0,20}\b(pay|be charged|owe|cost).*(amount|below)"#, options: [.regularExpression, .caseInsensitive]) != nil
        return predicts ? noForecast : clean
    }

    /// "How much will I pay?" never reaches the AI: it kept inventing forecasts.
    static func asksForecast(_ question: String) -> Bool {
        let verbs = #"(pay|charged?|owe|cost|spend|bill)"#
        return [#"\bhow much\b.*\b(will|would|going to|next|if)\b.*\b\#(verbs)\b"#, #"\bhow much\b.*\b\#(verbs)\b.*\b(next|if|future)\b"#,
                #"\bwhat\b.*\b(will|would|going to)\b.*\b\#(verbs)\b"#, #"\b(estimate|predict|forecast|project)\b.*\b(bills?|costs?|charges?|payments?|spend\w*)\b"#]
            .contains { question.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// The app knows past payments only, so a promise about future cost is replaced.
    static let noForecast = "I can't predict what you will pay next. What you have paid so far this month is below."
}
