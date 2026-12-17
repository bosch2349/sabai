import Foundation
#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26, *)
private struct SystemBrain: BrowseBrain {
    private let greedy = GenerationOptions(sampling: .greedy)

    /// The model cannot answer anything that is not on the list.
    func choose(_ prompt: String, among choices: [String]) async throws -> String {
        let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Step", anyOf: choices), dependencies: [])
        let answer = try await LanguageModelSession(instructions: Browser.instructions).respond(to: prompt, schema: schema, options: greedy).content.value(String.self)
        #if DEBUG
        if ProcessInfo.processInfo.environment["SABAI_BROWSER_LOG"] != nil { fputs("\(answer)\n", stderr) }
        #endif
        return answer
    }

    func write(_ prompt: String) async throws -> String {
        try await LanguageModelSession(instructions: "Answer with the words for the box and nothing else.").respond(to: prompt, options: greedy).content
    }
}
#endif

public enum SystemBrowseBrain {
    /// The built-in Mac model, or nil on an older macOS or with Apple Intelligence off.
    public static func make() -> BrowseBrain? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), case .available = SystemLanguageModel.default.availability { return SystemBrain() }
        #endif
        return nil
    }
}
