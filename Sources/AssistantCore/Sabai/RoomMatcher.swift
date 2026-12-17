import Foundation

public enum RoomMatch: Equatable {
    case clear(CodeRoom)
    case ask([CodeRoom])    // one to three to choose from, best first
    case none
}

/// Finds the conversation a request means. Plain code, no AI.
public enum RoomMatcher {
    /// Words that say "continue" or "when" but not "which conversation". Nothing else is dropped, so an unknown word
    /// (a number, a version, "ui", "go", "chat", "not") must be found in the room's title or folder or the match is not clear.
    static let fillers: Set<String> = [
        "the", "a", "an", "i", "in", "on", "of", "to", "it", "is", "my", "me", "do", "up", "we", "at", "be", "so", "and", "for", "from", "with",
        "that", "this", "then", "please", "can", "could", "you", "your", "our", "his", "her", "finish", "finishing", "continue", "resume", "keep",
        "going", "work", "working", "pick", "back", "yesterday", "today", "tonight", "last", "night", "morning", "again", "earlier", "previous",
        "claude", "one", "some", "more", "about", "just", "now", "make", "let", "get",
        "run", "ask", "tell", "send", "have", "has", "was", "were", "what", "where", "when", "how", "why", "are", "all", "any", "into", "over",
        "out", "off", "start", "started", "left", "did",
        "어제", "오늘", "아까", "하던", "하던거", "거", "것", "마저", "마무리", "마무리해", "마무리해줘", "이어서", "계속", "해줘", "해", "좀"]

    /// The only endings a request word may carry on top of the room's word ("로그인을" for "로그인").
    private static let particles = ["에서", "으로", "을", "를", "은", "는", "에", "로", "도", "만"]
    private static let negations: Set<String> = ["not", "don't", "dont", "except", "말고", "아니", "하지마", "빼고"]

    /// "Clear match", all of these must hold:
    /// 1. The request has at least one distinctive word (anything that is not a filler word).
    /// 2. The request has no negation (not, don't, except, 말고, 아니, 하지마, 빼고).
    /// 3. Every distinctive word of the request is in the best room's title or folder name. A word in the last request
    ///    only ranks rooms, it never counts as a match. A word counts if it equals a word of the room, or is that word
    ///    plus one object particle (을 를 은 는 에 에서 로 으로 도 만). The room's words are never shortened.
    /// 4. No other room scores more than half of the best room's score.
    /// Score per word: 3 in the title, 2 in the folder name, 1 in the last request.
    /// Anything else is `.ask` (up to 3 rooms with a hit) or `.none`. Recency only orders rooms with equal scores;
    /// it never turns an unclear match into a clear one.
    public static func match(_ request: String, in rooms: [CodeRoom]) -> RoomMatch {
        let words = Array(tokens(request))
        guard !words.isEmpty else { return .none }
        let scored = rooms.map { Scored(room: $0, words: words) }
            .filter { $0.score > 0 }
            .sorted { ($0.score, $0.room.modified) > ($1.score, $1.room.modified) }
        guard let best = scored.first else { return .none }
        let rivalScore = scored.dropFirst().first?.score ?? 0
        if !hasNegation(request), best.namesEveryWord, rivalScore * 2 <= best.score { return .clear(best.room) }
        return .ask(scored.prefix(3).map(\.room))
    }

    /// The request's own words, without fillers. Tokens such as "1.2", "c#" and "c++" stay whole.
    static func tokens(_ text: String) -> Set<String> { Set(words(text).filter { !fillers.contains($0) }) }

    static func hasNegation(_ text: String) -> Bool {
        let flat = text.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "’", with: "'")
        if ["말고", "아니", "하지마", "빼고"].contains(where: flat.contains) { return true }
        return flat.split { !($0.isLetter || $0 == "'") }.contains { negations.contains(String($0)) || $0.hasSuffix("n't") }
    }

    private static func words(_ text: String) -> [String] {
        let keep: (Character) -> Bool = { $0.isLetter || $0.isNumber || ".+#".contains($0) }
        let parts = text.precomposedStringWithCanonicalMapping.lowercased().split { !keep($0) }
        return parts.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }.map(singular)
    }

    /// "logins" and "login" are the same word. Nothing cleverer than that.
    private static func singular(_ word: String) -> String {
        word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
    }

    private static func has(_ word: String, in room: Set<String>) -> Bool {
        room.contains(word) || particles.contains { word.hasSuffix($0) && room.contains(String(word.dropLast($0.count))) }
    }

    private struct Scored {
        let room: CodeRoom
        let score: Int
        let namesEveryWord: Bool

        init(room: CodeRoom, words: [String]) {
            let title = Set(RoomMatcher.words(room.title)), folder = Set(RoomMatcher.words(room.folderName))
            let request = Set(RoomMatcher.words(room.lastRequest ?? ""))
            self.room = room
            score = words.reduce(0) { $0 + (has($1, in: title) ? 3 : 0) + (has($1, in: folder) ? 2 : 0) + (has($1, in: request) ? 1 : 0) }
            namesEveryWord = words.allSatisfy { has($0, in: title) || has($0, in: folder) }
        }
    }
}
