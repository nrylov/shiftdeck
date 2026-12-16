import Foundation
import Security

public enum PlannerProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI, anthropic, openRouter

    public var id: Self { self }
    public var name: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        }
    }

    public var recommendedModel: PlannerModelPreset { modelPresets[0] }

    public var modelPresets: [PlannerModelPreset] {
        switch self {
        case .openAI:
            [
                PlannerModelPreset(id: "gpt-6-luna", name: "GPT-6 Luna", description: "Low-cost task breakdowns"),
                PlannerModelPreset(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", description: "More detailed planning"),
                PlannerModelPreset(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", description: "Complex plans and dependencies")
            ]
        case .anthropic:
            [
                PlannerModelPreset(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", description: "Balanced planning and coding judgment"),
                PlannerModelPreset(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", description: "Fast, low-cost task breakdowns"),
                PlannerModelPreset(id: "claude-opus-5-5", name: "Claude Opus 5.5", description: "Complex plans and dependencies")
            ]
        case .openRouter:
            [
                PlannerModelPreset(id: "openai/gpt-6-luna", name: "GPT-6 Luna", description: "Low-cost task breakdowns"),
                PlannerModelPreset(id: "openai/gpt-6.2-sol", name: "GPT-6.2 Sol", description: "More detailed planning"),
                PlannerModelPreset(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5", description: "Balanced planning and coding judgment")
            ]
        }
    }

    var endpoint: URL {
        let value: String
        switch self {
        case .openAI: value = "https://api.openai.com/v1/responses"
        case .anthropic: value = "https://api.anthropic.com/v1/messages"
        case .openRouter: value = "https://openrouter.ai/api/v1/chat/completions"
        }
        return URL(string: value)!
    }
}

public struct PlannerModelPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let description: String
}

public struct PlannerConfiguration: Codable, Sendable {
    public var provider: PlannerProvider
    public var model: String

    public init(provider: PlannerProvider = .openAI, model: String? = nil) {
        self.provider = provider
        self.model = model ?? provider.recommendedModel.id
    }
}

public enum PlannerKeychain {
    private static func query(_ provider: PlannerProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.nrylov.shiftdeck.planner",
         kSecAttrAccount as String: provider.rawValue]
    }

    public static func read(_ provider: PlannerProvider) throws -> String? {
        var search = query(provider)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data, let key = String(data: data, encoding: .utf8) else {
            throw DeckError("Could not read the planner key from macOS Keychain.")
        }
        return key
    }

    public static func write(_ key: String, provider: PlannerProvider) throws {
        var query = query(provider)
        let value = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = value
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DeckError("Could not save the planner key to macOS Keychain.") }
    }

    public static func remove(_ provider: PlannerProvider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeckError("Could not remove the planner key.")
        }
    }
}

public enum DevelopmentPlanner {
    private static let instructions = """
    Split a software development goal into one to six actionable tasks. Return only a JSON object with a tasks array.
    Each task must contain title, prompt, role, and dependsOn (an array of zero-based indices of earlier tasks).
    The supported roles are Implementer, Independent reviewer, Planner, and Coordinator.
    Add dependencies for tasks that edit the same areas or use outputs from earlier tasks. Give each task enough goal context to stand alone.
    Do not invent paths or repository facts, name specific providers, or include model choices.
    """

    public static func propose(goal: String, project: WorkspaceProject, configuration: PlannerConfiguration) async throws -> [DevelopmentTask] {
        guard let key = try PlannerKeychain.read(configuration.provider), !key.isEmpty else {
            throw DeckError("Save an API key for \(configuration.provider.name) in Planner settings.")
        }
        let request = try request(goal: goal, configuration: configuration, key: key)
        let session = URLSession(configuration: .ephemeral, delegate: FixedEndpointDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeckError("Planner did not return an HTTP response.") }
        guard (200..<300).contains(http.statusCode) else {
            throw DeckError("\(configuration.provider.name) returned HTTP \(http.statusCode). Check the API key, model and account limits.")
        }
        return try decode(text: responseText(data, provider: configuration.provider), project: project)
    }

    static func request(goal: String, configuration: PlannerConfiguration, key: String) throws -> URLRequest {
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count < 200, !goal.isEmpty, goal.utf8.count <= 32_000,
              !key.contains(where: \.isNewline) else {
            throw DeckError("Choose a planner model and enter a project goal under 32 KB.")
        }
        var request = URLRequest(url: configuration.provider.endpoint, timeoutInterval: 75)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any]
        switch configuration.provider {
        case .openAI:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": model, "instructions": instructions, "input": goal, "store": false,
                    "max_output_tokens": 5000, "text": ["format": ["type": "json_object"]]]
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": model, "system": instructions, "max_tokens": 5000,
                    "messages": [["role": "user", "content": goal]]]
        case .openRouter:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": model, "max_tokens": 5000, "messages": [
                ["role": "system", "content": instructions], ["role": "user", "content": goal]
            ]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func responseText(_ data: Data, provider: PlannerProvider) throws -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeckError("The planner returned unreadable data.")
        }
        let blocks: [[String: Any]]
        switch provider {
        case .openAI:
            blocks = (root["output"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "message" }
                .flatMap { $0["content"] as? [[String: Any]] ?? [] }
                .filter { $0["type"] as? String == "output_text" }
        case .anthropic:
            blocks = (root["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }
        case .openRouter:
            let choice = (root["choices"] as? [[String: Any]])?.first
            let message = choice?["message"] as? [String: Any]
            if let text = message?["content"] as? String { return text }
            blocks = []
        }
        return blocks.compactMap { $0["text"] as? String }.joined()
    }

    static func decode(text: String, project: WorkspaceProject) throws -> [DevelopmentTask] {
        struct Plan: Decodable {
            struct Item: Decodable {
                let title: String
                let prompt: String
                let role: Role
                let dependsOn: [Int]
            }
            let tasks: [Item]
        }
        var json = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```"), let newline = json.firstIndex(of: "\n") {
            json = String(json[json.index(after: newline)...].dropLast(3))
        }
        guard json.utf8.count <= 150_000,
              let plan = try? JSONDecoder().decode(Plan.self, from: Data(json.utf8)),
              (1...6).contains(plan.tasks.count) else {
            throw DeckError("The planner did not return a complete task plan. Try a different model or a smaller goal.")
        }
        var result: [DevelopmentTask] = []
        for (index, task) in plan.tasks.enumerated() {
            let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 180, !prompt.isEmpty, !prompt.contains("\u{0}"),
                  prompt.utf8.count <= 25_000, task.dependsOn.allSatisfy({ $0 >= 0 && $0 < index }) else {
                throw DeckError("The proposed plan contains an invalid task or dependency.")
            }
            result.append(DevelopmentTask(title: title, prompt: prompt, project: project,
                                          role: task.role, prerequisites: Set(task.dependsOn).sorted().map { result[$0].id }))
        }
        return result
    }
}

private final class FixedEndpointDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
