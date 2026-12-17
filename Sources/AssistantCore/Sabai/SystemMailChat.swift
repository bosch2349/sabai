import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum SystemMailChat {
    /// The built-in Mac model, or nil on an older macOS or with Apple Intelligence off.
    public static func make(_ tools: MailChatTools) -> MailChatEngine? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), case .available = SystemLanguageModel.default.availability { return SystemChat(tools: tools) }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
final class SystemChat: MailChatEngine {
    private let tools: MailChatTools
    private var session: LanguageModelSession
    private(set) var renewals = 0

    init(tools: MailChatTools) {
        self.tools = tools
        session = Self.newSession(tools)
    }

    private static func newSession(_ tools: MailChatTools) -> LanguageModelSession {
        LanguageModelSession(tools: [SearchMailTool(tools: tools)], instructions: MailChatText.instructions)
    }

    func startOver() { session = Self.newSession(tools) }

    /// A full 4,096-token session starts over (the earlier talk is forgotten) and the question is asked once more.
    func reply(to text: String) async throws -> String {
        do { return try await respond(to: text) } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            session = Self.newSession(tools)
            renewals += 1
            return try await respond(to: text)
        }
    }

    /// A sign-in problem inside a tool call reaches the screen as itself, not as a model error.
    private func respond(to text: String) async throws -> String {
        do { return try await session.respond(to: text, options: GenerationOptions(temperature: 0.3)).content } catch let failure as LanguageModelSession.ToolCallError {
            throw failure.underlyingError as? MailError ?? failure
        }
    }
}

/// One answer from the AI on this Mac, without any tool or mail.
@available(macOS 26, *)
public enum SystemOpenChat {
    public static func answer(_ question: String) async throws -> String {
        try await LanguageModelSession(instructions: Outside.instructions).respond(to: question, options: GenerationOptions(temperature: 0.5, maximumResponseTokens: 400)).content
    }
}

@available(macOS 26, *)
struct SearchMailTool: Tool {
    let tools: MailChatTools
    let name = "search_mail"
    let description = "Searches the user's Gmail (read-only) and returns the newest five matches: sender, date, subject, snippet. Same syntax as the Gmail search box."

    @Generable
    struct Arguments {
        @Guide(description: "Gmail search words, for example a person's name or a company")
        var query: String
    }

    func call(arguments: Arguments) async throws -> String {
        MailChatText.searchText(try await tools.search(arguments.query))
    }
}
#endif
