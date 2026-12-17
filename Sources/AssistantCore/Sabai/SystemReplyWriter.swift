import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum SystemReplyWriter {
    /// The built-in Mac model, or nil on an older macOS or with Apple Intelligence off.
    public static func make() -> ReplySuggester? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), case .available = SystemLanguageModel.default.availability { return SystemWriter() }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
private struct SystemWriter: ReplySuggester {
    func suggest(instructions: String, prompt: String) async throws -> String {
        try await LanguageModelSession(instructions: instructions).respond(to: prompt, options: GenerationOptions(temperature: 0.4)).content
    }
}
#endif
