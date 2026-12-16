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

    public func arguments(for provider: Provider, prompt: String) throws -> [String] {
        let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.hasPrefix("-"), !id.contains("\u{0}"), !id.contains(where: \.isWhitespace), id.utf8.count <= 200 else {
            throw DeckError("Enter one valid model ID or alias.")
        }
        if let effort, !Effort.supported(by: provider).contains(effort) {
            throw DeckError("\(provider.name) doesn’t offer this effort level through Shiftdeck.")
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

    public static func availableModels(_ account: Account) throws -> [String] {
        switch account.provider {
        case .codex:
            let value = try Commands.rpc(account, arguments: ["app-server", "--listen", "stdio://"],
                                         method: "model/list", params: ["limit": 50])
            let models = value["data"] as? [[String: Any]] ?? []
            return models.compactMap { $0["model"] as? String }
        case .claude:
            return ["sonnet", "opus", "haiku"]
        case .antigravity:
            let text = try Commands.run(try Commands.binary(account), ["models"], account: account, timeout: 12)
            return antigravityModelIDs(text)
        case .muse, .grok:
            return []
        }
    }

    static func antigravityModelIDs(_ output: String) -> [String] {
        var seen: Set<String> = []
        let pattern = #/^\s*([A-Za-z0-9][A-Za-z0-9_.:/-]*[-/][A-Za-z0-9_.:/-]+)(?:\s|$)/#
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let match = String(line).firstMatch(of: pattern) else { return nil }
            let id = String(match.1)
            return seen.insert(id).inserted ? id : nil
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

    public func dispatchCandidates(project: String = "") -> [DevelopmentTask] {
        let tasks = developmentTasks ?? []
        let assigned = taskAssignments()
        var occupied = Set(tasks.filter { $0.phase == .opening || $0.phase == .opened }.map { $0.project.path })
        return tasks.filter { task in
            isReady(task) && assigned[task.id] != nil && (project.isEmpty || project == task.project.path)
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

    public mutating func updateTask(_ id: UUID, change: (inout DevelopmentTask) -> Void) {
        guard let index = developmentTasks?.firstIndex(where: { $0.id == id }) else { return }
        if var task = developmentTasks?[index] {
            change(&task)
            developmentTasks?[index] = task
        }
    }
}
