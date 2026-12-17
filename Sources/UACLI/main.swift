import AssistantCore
import Foundation

// Headless harness for verifying the core against real providers without the GUI.
// ua-cli models <provider>
// ua-cli ask <provider> <model> <question...>     (API key from env UA_API_KEY or Keychain)
// ua-cli scan <text...>
// ua-cli mcp <command> [args...]                    (lists tools)
// ua-cli agent <provider> <model> <task...>         (multi-step, asks before actions)

let args = Array(CommandLine.arguments.dropFirst())

/// A saved connection id, or a template id; UA_BASE_URL overrides the Base URL.
func provider(_ id: String) -> ProviderConfig {
    guard var p = AppSettings.load().providers.first(where: { $0.id == id }) ?? ProviderConfig.templates.first(where: { $0.id == id }) else {
        fputs("unknown connection \(id)\n", stderr); exit(2)
    }
    if let u = ProcessInfo.processInfo.environment["UA_BASE_URL"].flatMap(URL.init(string:)) { p.baseURL = u }
    return p
}

/// Key bound to the connection id (UA_API_KEY_OPENAI etc.) so a wrong Base URL never receives another provider's key.
func key(_ p: ProviderConfig) -> String? {
    let envName = "UA_API_KEY_" + p.id.uppercased().replacingOccurrences(of: "-", with: "_")
    return ProcessInfo.processInfo.environment[envName] ?? Keychain.load(account: p.id)
}

func runAsync(_ body: @escaping () async throws -> Void) -> Never {
    Task {
        do { try await body(); exit(0) } catch { fputs("ERROR: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    dispatchMain()
}

switch args.first {
case BrowserHost.origin: runAsync { await BrowserHost.run() }
case "models" where args.count == 2:
    let p = provider(args[1])
    runAsync { print(try await LLMClient().listModels(p, apiKey: key(p)).joined(separator: "\n")) }
case "ask" where args.count >= 4:
    let p = provider(args[1])
    let msgs = ContextComposer.messages(history: [], userText: args[3...].joined(separator: " "), context: nil, memories: [])
    runAsync {
        for try await e in LLMClient().stream(p, model: args[2], messages: msgs, apiKey: key(p)) {
            switch e {
            case .text(let t): print(t, terminator: ""); fflush(stdout)
            case .usage(let i, let o): fputs("\n[usage in=\(i.map(String.init) ?? "-") out=\(o.map(String.init) ?? "-")]\n", stderr)
            default: break
            }
        }
        print()
    }
case "scan" where args.count >= 2:
    print(SensitivityGuard().scan(text: args[1...].joined(separator: " ")))
case "mcp" where args.count >= 2:
    let client = MCPClient(config: MCPServerConfig(name: "cli", command: args[1], args: Array(args.dropFirst(2))))
    do {
        try client.start()
        for t in try client.listTools() { print("\(t.name)\t\(t.description.prefix(80))") }
        client.stop()
    } catch { fputs("ERROR: \(error.localizedDescription)\n", stderr); exit(1) }
case "agent" where args.count >= 4:
    let p = provider(args[1])
    runAsync {
        let model = try AgentModels.make(p, model: args[2], apiKey: key(p), task: args[3...].joined(separator: " "), tools: agentTools)
        let loop = AgentLoop(model: model, tools: agentTools, approve: askUser, log: { fputs($0 + "\n", stderr) })
        switch try await loop.run() {
        case .finished(let text): print(text)
        case .declined(let tool): print("거절하셔서 멈췄습니다 (\(tool)).")
        case .stepLimit: print("단계 한도에 걸려 멈췄습니다.")
        }
    }
case "google":
    runGoogle(Array(args.dropFirst()))
case "money":
    runMoney(Array(args.dropFirst()))
default:
    print("usage: ua-cli models <provider> | ask <provider> <model> <question> | scan <text> | mcp <cmd> [args] | agent <provider> <model> <task> | google login|check|use | money [--months N] [--rules-only]")
    exit(2)
}
