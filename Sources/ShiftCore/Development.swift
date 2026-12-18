import Foundation

public enum Effort: String, Codable, CaseIterable, Hashable, Sendable {
    case low, medium, high, xhigh, max
    public var label: String {
        switch self {
        case .xhigh: "Extra high"
        case .max: "Maximum"
        default: rawValue.capitalized
        }
    }

    public static func supported(by provider: Provider) -> [Effort] {
        provider == .grok ? [.low, .medium, .high, .xhigh] : allCases
    }
}

public struct SessionOptions: Codable, Equatable, Sendable {
    public var model: String
    public var effort: Effort?
    public var isConfigured: Bool { !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || effort != nil }

    public init(model: String = "", effort: Effort? = nil) {
        self.model = model
        self.effort = effort
    }

    public func grokACPArguments() throws -> [String] {
        ["--no-auto-update", "agent"] + (try arguments(for: .grok, prompt: "").dropLast(2)) + ["stdio"]
    }

    public func arguments(for provider: Provider, prompt: String) throws -> [String] {
        let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.hasPrefix("-"), !id.contains("\u{0}"), !id.contains(where: \.isWhitespace), id.utf8.count <= 200 else {
            throw DeckError("Enter one valid model ID or alias.")
        }
        if let effort, !Effort.supported(by: provider).contains(effort) {
            throw DeckError("\(provider.name) doesn’t offer this effort level through Turnspan.")
        }

        var model = id
        if provider == .antigravity, effort != nil, let suffix = Effort.allCases.first(where: { model.hasSuffix("-" + $0.rawValue) }) {
            model = String(model.dropLast(suffix.rawValue.count + 1))
        }
        var arguments = model.isEmpty ? [] : ["--model", model]
        if let effort {
            switch provider {
            case .codex: arguments += ["-c", "model_reasoning_effort=\"\(effort.rawValue)\""]
            case .claude, .antigravity: arguments += ["--effort", effort.rawValue]
            case .muse, .grok: arguments += ["--reasoning-effort", effort.rawValue]
            }
        }
        if provider == .antigravity {
            arguments += ["--prompt-interactive=\(prompt)"]
        } else {
            arguments += ["--", prompt]
        }
        return arguments
    }
}

public struct AgentModel: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(_ id: String, _ name: String) {
        self.id = id
        self.name = name
    }

    public static func presets(for provider: Provider) -> [Self] {
        switch provider {
        case .codex:
            [Self("gpt-6.3-astra", "GPT-6.3 Astra"), Self("gpt-6.2-sol", "GPT-6.2 Sol"), Self("gpt-6-luna", "GPT-6 Luna")]
        case .claude:
            [Self("sonnet", "Claude Sonnet"), Self("opus", "Claude Opus"), Self("haiku", "Claude Haiku"), Self("fable", "Claude Fable")]
        case .antigravity:
            [Self("gemini-4-neon-medium", "Gemini 4 Neon (Medium)"), Self("gemini-4-carbon-medium", "Gemini 4 Carbon (Medium)"),
             Self("gemini-4-hydrogen-medium", "Gemini 4 Hydrogen (Medium)"), Self("gemini-pro-orchestrator", "Orchestrator (Carbon)"),
             Self("claude-sonnet-5-5-medium", "Claude Sonnet 5.5 (Medium)"), Self("claude-opus-5-5-medium", "Claude Opus 5.5 (Medium)")]
        case .muse:
            [Self("muse-spark-1.3", "Muse Spark 1.3"), Self("muse-wonder-1.0", "Muse Wonder 1.0"), Self("muse-ember-1.1", "Muse Ember 1.1")]
        case .grok:
            [Self("grok-4.7", "Grok 4.7"), Self("grok-4.6", "Grok 4.6"), Self("grok-4.5", "Grok 4.5")]
        }
    }

    public static func available(for account: Account) throws -> [Self] {
        switch account.provider {
        case .codex:
            let value = try Commands.rpc(account, arguments: ["app-server", "--listen", "stdio://"],
                                         method: "model/list", params: ["limit": 50])
            return codexModels(value)
        case .claude:
            return presets(for: .claude)
        case .antigravity, .muse, .grok:
            let binary = try Commands.binary(account)
            let arguments = account.provider == .muse ? ["exec", "--list-models"] : ["models"]
            let output = try Commands.run(binary, arguments, account: account, timeout: 12)
            return cliModels(output, provider: account.provider)
        }
    }

    static func codexModels(_ response: [String: Any]) -> [Self] {
        let models = response["data"] as? [[String: Any]] ?? []
        var seen: Set<String> = []
        return models.compactMap { item in
            guard item["hidden"] as? Bool != true,
                  let id = item["model"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let name = item["displayName"] as? String ?? ""
            return Self(id, name.isEmpty ? id : name)
        }
    }

    static func cliModels(_ output: String, provider: Provider) -> [Self] {
        var seen: Set<String> = []
        var grokList = false
        let presets = presets(for: provider)
        let identifier = #/^[a-zA-Z0-9][a-zA-Z0-9_.:/-]*[-/][a-zA-Z0-9_.:/-]+$/#
        return output.split(whereSeparator: \.isNewline).compactMap { raw in
            let row = raw.trimmingCharacters(in: .whitespaces)
            let fields: [Substring]
            switch provider {
            case .antigravity:
                fields = row.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            case .muse:
                guard !row.contains(where: \.isWhitespace) else { return nil }
                fields = [Substring(row)]
            case .grok:
                if row == "Available models:" { grokList = true; return nil }
                guard grokList, row.hasPrefix("* ") || row.hasPrefix("- ") else { return nil }
                fields = row.dropFirst(2).split(maxSplits: 1, whereSeparator: \.isWhitespace)
            default: return nil
            }
            guard let id = fields.first.map(String.init), id.wholeMatch(of: identifier) != nil,
                  seen.insert(id).inserted else { return nil }
            let name = provider == .antigravity && fields.count == 2 ? String(fields[1])
                : presets.first(where: { $0.id == id })?.name ?? id
            return Self(id, name)
        }
    }
}

public struct WorkspaceProject: Codable, Identifiable, Equatable, Sendable {
    public let path: String
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }

    public init?(path: String) {
        let expanded = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.contains("\u{0}") else { return nil }
        self.path = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
    }
}

public enum TaskPhase: String, Codable, Sendable {
    case queued, opening, opened, completed
}

public struct DevelopmentTask: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var title: String
    public var prompt: String
    public var project: WorkspaceProject
    public var role: Role
    public var prerequisites: [UUID]
    public var phase: TaskPhase = .queued
    public var launchedSession: UUID?
    public var completedAt: Date?
    public var automaticDispatch: Bool?
    public var pendingRotation: UUID?
    public var accountID: String?

    public init(title: String, prompt: String, project: WorkspaceProject, role: Role, prerequisites: [UUID] = []) {
        self.title = title
        self.prompt = prompt
        self.project = project
        self.role = role
        self.prerequisites = prerequisites
    }
}

extension Deck {
    public var projects: [WorkspaceProject] {
        let seenPaths = handoffs.reversed().map(\.directory) + Sessions.sorted(recentSessions?.values.flatMap { $0 } ?? []).map(\.directory)
        var seen: Set<String> = []
        return ((savedProjects ?? []) + seenPaths.compactMap(WorkspaceProject.init(path:)))
            .filter { seen.insert($0.path).inserted }
    }

    public mutating func remember(_ path: String) {
        guard let project = WorkspaceProject(path: path) else { return }
        var projects = savedProjects ?? []
        projects.removeAll { $0 == project }
        projects.insert(project, at: 0)
        savedProjects = Array(projects.prefix(75))
    }

    public func isReady(_ task: DevelopmentTask) -> Bool {
        guard task.phase == .queued else { return false }
        let completed = Set((developmentTasks ?? []).filter { $0.phase == .completed }.map(\.id))
        return task.prerequisites.allSatisfy { completed.contains($0) }
    }

    public func taskAssignments() -> [UUID: Route] {
        let tasks = developmentTasks ?? []
        var loads: [String: Int] = [:]
        var routes: [UUID: Route] = [:]
        for task in tasks where task.phase == .opening || task.phase == .opened {
            if let accountID = task.accountID { loads[accountID, default: 0] += 1 }
        }
        for task in tasks where isReady(task) {
            if let route = route(task.role, avoiding: authorProvider(for: task), loads: loads) {
                routes[task.id] = route
                loads[route.account.id, default: 0] += 1
            }
        }
        return routes
    }

    public func authorProvider(for task: DevelopmentTask) -> Provider? {
        let tasks = developmentTasks ?? []
        for parent in task.prerequisites {
            if let author = tasks.first(where: { $0.id == parent && $0.role == .implementer })?.accountID,
               let account = accounts.first(where: { $0.id == author }) {
                return account.provider
            }
        }
        return nil
    }

    public func dispatchCandidates(project: String = "", automaticOnly: Bool = false) -> [DevelopmentTask] {
        let tasks = developmentTasks ?? []
        let assigned = taskAssignments()
        var occupied = Set(tasks.filter { $0.phase == .opening || $0.phase == .opened }.map { $0.project.path })
        return tasks.filter { task in
            isReady(task) && assigned[task.id] != nil && (!automaticOnly || task.automaticDispatch == true)
                && (project.isEmpty || project == task.project.path)
                && occupied.insert(task.project.path).inserted
        }
    }

    public mutating func claim(_ taskID: UUID, accountID: String, role: Role? = nil) throws {
        guard let task = developmentTasks?.first(where: { $0.id == taskID }), isReady(task) else {
            throw DeckError("This task is already opening or still waiting on dependencies.")
        }
        guard let account = accounts.first(where: { $0.id == accountID && $0.enabled }) else {
            throw DeckError("This account is unavailable.")
        }
        if (role ?? task.role) == .reviewer && account.provider == authorProvider(for: task) {
            throw DeckError("Choose another provider for an independent review.")
        }
        updateTask(taskID) { task in
            task.phase = .opening
            task.accountID = accountID
        }
    }

    public mutating func claimRotation(_ taskID: UUID, from session: UUID, to accountID: String,
                                       token: UUID) throws {
        guard let task = developmentTasks?.first(where: { $0.id == taskID }), task.phase == .opened,
              task.launchedSession == session else { throw DeckError("This task’s active session changed.") }
        guard let account = accounts.first(where: { $0.id == accountID && $0.enabled }),
              task.accountID != account.id else { throw DeckError("Choose a different enabled account.") }
        if task.role == .reviewer && account.provider == authorProvider(for: task) {
            throw DeckError("Choose another provider for an independent review.")
        }
        updateTask(taskID) { $0.phase = .opening; $0.pendingRotation = token }
    }

    public mutating func finishRotation(_ taskID: UUID, token: UUID, session: Handoff) throws {
        guard developmentTasks?.contains(where: { $0.id == taskID && $0.pendingRotation == token }) == true else {
            throw DeckError("This handoff is no longer assigned to the task.")
        }
        updateTask(taskID) {
            $0.phase = .opened
            $0.pendingRotation = nil
            $0.accountID = session.account.id
            $0.launchedSession = session.id
        }
    }

    public mutating func cancelRotation(_ taskID: UUID, token: UUID) {
        updateTask(taskID) {
            guard $0.pendingRotation == token else { return }
            $0.pendingRotation = nil
            $0.phase = .opened
        }
    }

    public mutating func updateTask(_ id: UUID, change: (inout DevelopmentTask) -> Void) {
        guard let index = developmentTasks?.firstIndex(where: { $0.id == id }) else { return }
        if var task = developmentTasks?[index] {
            change(&task)
            developmentTasks?[index] = task
        }
    }
}
