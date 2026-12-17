/// The first words, before Gmail is connected: a short talk instead of a notice.
public enum Welcome {
    public static let hello = FixedAnswers.greeting
    public static let question = "What can you help with?"
    public static let talk = [ChatEntry(role: .user, text: question), ChatEntry(role: .assistant, text: answer)]
    static let answer = "Connect Gmail and I'll line up the subscriptions you pay for, ask about the ones you hardly use, and cancel the ones you pick. I also watch for price changes and trials about to end."
}
