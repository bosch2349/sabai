import Foundation

/// A question whose answer is not in the mail. Sabai shows the words it would look up; only the button sends them, in the user's own browser.
public struct Outside: Equatable {
    public let words: String
    public let isMap: Bool

    public var url: URL {
        let path = words.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let start = !isMap ? "https://www.google.com/search?q=" : words.matches("[가-힣]") ? "https://map.naver.com/p/search/" : "https://www.google.com/maps/search/?api=1&query="
        return URL(string: start + path)!
    }

    static let mapAnswer = "That's a job for the map, not your mailbox. Here is what I would look for."
    static let noPrices = " I can't check prices there yet, so have a look at the menu."
    static let webAnswer = "I sniffed around, but found no mail about that. Shall we look on the web instead?"
    static let fromAI = "This is from the AI on your Mac, not from your mail or the web, so it can be wrong."
    public static let instructions = """
    You are Sabai, a warm, brief and slightly cheeky elephant who helps one person. Answer in the language of the question, in at most five short sentences.
    Answer from general knowledge. Never write a link, and never name a particular shop.
    Give no personal medical, legal or investment advice.
    """

    private static let mailWords = #"\b(e-?mails?|inbox|receipts?|invoices?|booked|reservation|my|with|when)\b|메일|영수증|예약 ?(확인|내역)|언제|결제"#
    private static let koreanKind = "맛집|점심|저녁|아침|브런치|식당|밥집|카페|커피|빵집|술집|병원|약국|미용실|주차장|호텔"
    private static let meals = "점심|저녁|아침|브런치|식당|밥집"
    private static let englishKind = #"\b(restaurants?|lunch|dinner|breakfast|brunch|caf[eé]s?|coffee|bakery|bars?|pharmacy|hospital|parking|hotels?|places? to eat)\b"#
    private static let englishAsk = #"\b(near|nearby|around|find|recommend|best|good|looking for|where can i)\b"#

    /// The words are about the user's own mail or plans: "found nothing" is then the whole answer, and the AI may not fill the gap.
    static func isAboutMail(_ question: String) -> Bool { question.matches(mailWords + #"|\b(from|did|who|subscri\w+|trials?|refunds?|paid|pay)\b|구독|환불|답장|일정|약속|누가"#, .caseInsensitive) }

    /// What changes by the day. The AI on this Mac has no web: asked for the weather it said "a cold day", asked for lunch it made up "Yeoksam Cafe".
    /// So these, like places, go to the map or the web and never to the AI.
    static func isLive(_ question: String) -> Bool {
        question.matches(#"\b(weather|forecast|temperature|news|latest|today|tonight|tomorrow|now|current(ly)?|price|cost|how much|stock|exchange rate|score|open(ing)?|traffic|near(by)?|address|phone number)\b|날씨|기온|뉴스|최신|오늘|내일|지금|현재|가격|얼마|주가|환율|점수|영업|교통|근처|주소|전화번호"#, .caseInsensitive)
    }

    /// The answer as plain text: the model likes stars, and it makes up links.
    /// Empty when it got stuck repeating itself, which it does in Korean now and then.
    static func plain(_ text: String) -> String {
        if text.matches(#"(?s)(.{5,80}?)\1{3,}"#) { return "" }
        return text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^[ \t]*[*-][ \t]+"#, with: "- ", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*|(?m)^#+\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Asks for a place to go: nil for anything that may be about the user's own mail or plans.
    static func place(_ question: String) -> Outside? {
        guard !question.matches(mailWords, .caseInsensitive) else { return nil }
        if let kind = first(koreanKind, question) {
            guard question.matches("찾|추천|어디|근처|주변|파는|알려") else { return nil }
            let area = first(#"[가-힣0-9]{2,}(?= ?(에서|근처|주변|쪽))|[가-힣]+[동역](?= )"#, question).flatMap { ["여기", "거기", "회사", "혹시", "운동"].contains($0) ? nil : $0 }
            return Outside(words: [area, kind, kind.matches(meals) ? "맛집" : nil].compactMap { $0 }.joined(separator: " "), isMap: true)
        }
        guard question.matches(englishKind, .caseInsensitive), question.matches(englishAsk, .caseInsensitive) else { return nil }
        let lead = #"^.*?\b(find( me)?|recommend( me)?|looking for|where can i (get|eat|have|find))\s+((a|an|some|the)\s+)?|[?.!]+\s*$"#
        return Outside(words: question.replacingOccurrences(of: lead, with: "", options: [.regularExpression, .caseInsensitive]), isMap: true)
    }

    static func answer(_ question: String) -> String { mapAnswer + (question.matches(#"\d ?(원|won|dollars?)|[$₩] ?\d|cheap|싼|저렴"#, .caseInsensitive) ? noPrices : "") }

    private static func first(_ pattern: String, _ text: String) -> String? { text.range(of: pattern, options: .regularExpression).map { String(text[$0]) } }
}
