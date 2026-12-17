import Foundation

/// Non-secret settings, stored as JSON in Application Support. API keys are in the Keychain.
public struct AppSettings: Codable, Equatable {
    public var providers: [ProviderConfig] = []         // BYOLLM: nothing connected until the user adds a connection
    public var selectedProvider = ""
    public var models: [String: String] = [:]          // connection id -> model
    public var capabilities: [String: ModelCapabilities] = [:]   // "connection/model" -> capabilities
    public var prices: [String: ModelPrice] = [:]      // "provider/model" -> price
    public var monthlyBudgetUSD: Double = 10
    public var mode: AssistantMode = .ask
    public var blockedApps: Set<String> = SensitivityGuard.defaultBlockedApps
    public var mcpServers: [MCPServerConfig] = []
    public var showBubble = false
    public var allowExternalScreenshots = false
    public internal(set) var notice: String?   // set when the file was damaged; not saved

    enum CodingKeys: String, CodingKey {
        case providers, selectedProvider, models, capabilities, prices, monthlyBudgetUSD, mode, blockedApps, mcpServers, showBubble, allowExternalScreenshots
    }

    public init() {}

    public static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = ProcessInfo.processInfo.environment["UA_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? base.appendingPathComponent("UniversalAssistant", isDirectory: true)
        OwnerOnly.folder(dir)
        return dir
    }

    static var file: URL { directory.appendingPathComponent("settings.json") }

    static let damagedNotice = "Sabai could not read all of its settings, so it reset what it could not read and stopped sending screenshots to an outside AI. The old file was kept in the Sabai data folder as settings.damaged-… .json."

    public static func load() -> AppSettings {
        guard FileManager.default.fileExists(atPath: file.path) else { return AppSettings() }
        if let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(AppSettings.self, from: data), s.notice == nil { return s }
        let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
        var s = kept
        s.allowExternalScreenshots = false   // damage must never loosen privacy
        s.notice = damagedNotice
        OwnerOnly.keepDamaged(file)   // the damaged file is kept; the repaired settings are saved at once so the next start is not a second reset
        s.save()
        return s
    }

    public func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: Self.file, options: .atomic)
        OwnerOnly.file(Self.file)
    }

    public var provider: ProviderConfig? {
        providers.first { $0.id == selectedProvider } ?? providers.first
    }

    public func model(for p: ProviderConfig) -> String { models[p.id] ?? p.defaultModel }

    public func capabilities(for p: ProviderConfig, model: String) -> ModelCapabilities {
        capabilities["\(p.id)/\(model)"] ?? ModelCapabilities()
    }

    /// Adds a connection from a template with a unique id; returns the id.
    public mutating func addConnection(_ template: ProviderConfig, name: String? = nil, baseURL: URL? = nil) -> String {
        var c = template
        var id = template.id, n = 2
        while providers.contains(where: { $0.id == id }) { id = "\(template.id)-\(n)"; n += 1 }
        c.id = id
        if let name, !name.isEmpty { c.name = name }
        if let baseURL { c.baseURL = baseURL }
        providers.append(c)
        if selectedProvider.isEmpty { selectedProvider = id }
        return id
    }
}

extension AppSettings {
    /// A key that is missing takes its default (an older file). A key of the wrong type is damage: the default is used and `notice` is set.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var damaged = false
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            guard c.contains(key) else { return fallback }
            if let value = try? c.decode(T.self, forKey: key) { return value }
            damaged = true
            return fallback
        }
        providers = get(.providers, providers); selectedProvider = get(.selectedProvider, selectedProvider); models = get(.models, models)
        capabilities = get(.capabilities, capabilities); prices = get(.prices, prices); monthlyBudgetUSD = get(.monthlyBudgetUSD, monthlyBudgetUSD)
        mode = get(.mode, mode); blockedApps = get(.blockedApps, blockedApps); mcpServers = get(.mcpServers, mcpServers)
        showBubble = get(.showBubble, showBubble); allowExternalScreenshots = get(.allowExternalScreenshots, allowExternalScreenshots)
        if damaged { allowExternalScreenshots = false; notice = Self.damagedNotice }
    }
}
