import Foundation

public enum Provider: String, Codable, CaseIterable, Sendable {
    case codex, claude, antigravity, muse, grok

    public var name: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .antigravity: "Antigravity"
        case .muse: "Muse Code"
        case .grok: "Grok Build"
        }
    }

    public var executable: String { self == .antigravity ? "agy" : rawValue }
    public var desktop: Bool { self == .codex || self == .claude || self == .antigravity }
}

public enum Role: String, CaseIterable, Codable, Identifiable, Sendable {
    case implementer = "Implementer"
    case reviewer = "Independent reviewer"
    case planner = "Planner"
    case coordinator = "Coordinator"
    public var id: Self { self }
}

public struct Account: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var provider: Provider
    public var name: String
    public var plan: String
    public var enabled: Bool = true
    public var stopAt: Int?
    public var ceiling: Int { stopAt ?? 85 }
    public var binary: String = ""
    public var configDirectory: String = ""
    public var desktopAppPath: String?
    public var desktopDataDirectory: String?

    public init(id: String, provider: Provider, name: String, plan: String, enabled: Bool = true, configDirectory: String = "") {
        self.id = id
        self.provider = provider
        self.name = name
        self.plan = plan
        self.enabled = enabled
        self.configDirectory = configDirectory
    }
}

public struct Quota: Codable, Equatable, Identifiable, Sendable {
    public var id: String { label }
    public var label: String
    public var used: Double
    public var resets: Date?

    public init(_ label: String, used: Double, resets: Date? = nil) {
        self.label = label
        self.used = min(100, max(0, used))
        self.resets = resets
    }
}

public struct Reading: Codable, Equatable, Sendable {
    public let date: Date
    public let source: String
    public let quotas: [Quota]

    public init(date: Date = .now, source: String, quotas: [Quota]) {
        self.date = date
        self.source = source
        self.quotas = quotas
    }
}

public struct Handoff: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var date = Date.now
    public var account: Account
    public var role: Role
    public var title: String
    public var directory: String
    public var desktop: Bool
    public var sessionID: String = ""
    public var attachInTerminal: Bool?
    public var options: SessionOptions?

    public init(account: Account, role: Role, title: String, directory: String, desktop: Bool) {
        self.account = account
        self.role = role
        self.title = title
        self.directory = directory
        self.desktop = desktop
    }
}

public struct Deck: Codable, Sendable {
    public var accounts: [Account] = [
        Account(id: "codex", provider: .codex, name: "Codex", plan: "Pro"),
        Account(id: "claude-a", provider: .claude, name: "Claude · Primary", plan: ""),
        Account(id: "claude-b", provider: .claude, name: "Claude · Secondary", plan: "", configDirectory: "~/.config/shiftdeck/claude-secondary"),
        Account(id: "google", provider: .antigravity, name: "Antigravity", plan: "Google AI Pro"),
        Account(id: "muse", provider: .muse, name: "Muse Code", plan: ""),
        Account(id: "grok", provider: .grok, name: "Grok Build", plan: "", enabled: false)
    ]
    public var preferences: [String: [String]] = [
        Role.implementer.rawValue: ["codex", "claude-a", "claude-b", "google", "muse", "grok"],
        Role.reviewer.rawValue: ["google", "claude-a", "claude-b", "codex", "muse", "grok"],
        Role.planner.rawValue: ["claude-a", "claude-b", "codex", "google", "muse", "grok"],
        Role.coordinator.rawValue: ["codex", "claude-a", "claude-b", "google", "muse", "grok"]
    ]
    public var history: [String: [Reading]] = [:]
    public var errors: [String: String] = [:]
    public var handoffs: [Handoff] = []
    public var savedProjects: [WorkspaceProject]?
    public var developmentTasks: [DevelopmentTask]?
    public var plannerConfiguration: PlannerConfiguration?
    public var detectedPlans: [String: DetectedPlan]?
    public var analyticsMonthlyUSD: [String: Double]?
    public var analyticsOutcomes: [MeasuredOutcome]?
    public var recentSessions: [String: [RecentSession]]?
    public var sessionErrors: [String: String]?
    public var lastRefresh: Date?
    public var interval: Int = 120

    public init() {}

    public func latest(_ id: String) -> Reading? { history[id]?.last }

    public mutating func record(_ reading: Reading, for id: String) {
        var readings = history[id, default: []]
        readings.append(reading)
        history[id] = Array(readings.suffix(180))
        errors[id] = nil
    }

    public mutating func recordManual(_ id: String, quota: Quota) {
        var quotas = latest(id)?.quotas.filter {
            $0.label.caseInsensitiveCompare(quota.label) != .orderedSame && ($0.resets.map { $0 > .now } ?? true)
        } ?? []
        quotas.append(quota)
        record(Reading(source: "Manual", quotas: quotas), for: id)
    }

    public func order(for role: Role) -> [String] {
        let ids = accounts.map(\.id)
        let saved = (preferences[role.rawValue] ?? []).filter { ids.contains($0) }
        return saved + ids.filter { !saved.contains($0) }
    }

    public func burn(_ id: String, quota: Quota, now: Date = .now) -> Double? {
        guard let latest = latest(id), now.timeIntervalSince(latest.date) < 86_400 else { return nil }
        let prior = history[id]?.first { entry in
            let elapsed = latest.date.timeIntervalSince(entry.date)
            return elapsed >= 900 && elapsed <= 86_400 && entry.quotas.contains {
                $0.label == quota.label && $0.resets == quota.resets && $0.used <= quota.used
            }
        }
        guard let prior, let previous = prior.quotas.first(where: { $0.label == quota.label }) else { return nil }
        return (quota.used - previous.used) / (latest.date.timeIntervalSince(prior.date) / 3600)
    }

    public func route(_ role: Role, avoiding author: Provider? = nil, keeping current: String? = nil, forceSwitch: Bool = false, loads: [String: Int] = [:], now: Date = .now) -> Route? {
        let ranked = order(for: role)
        let candidates = accounts.filter { $0.enabled && (role != .reviewer || $0.provider != author) }
        let routes = candidates.compactMap { account -> Route? in
            if forceSwitch && account.id == current { return nil }
            guard let reading = latest(account.id),
                  now.timeIntervalSince(reading.date) <= Double(interval * 120 + 300) else { return nil }
            let active = reading.quotas.filter { $0.resets.map { $0 > now } ?? true }
            guard active.count == reading.quotas.count,
                  let limiting = active.max(by: { $0.used < $1.used }),
                  limiting.used < Double(account.ceiling) else { return nil }

            let projected = active.map { quota in
                let hoursToReset = quota.resets.map { max(0, $0.timeIntervalSince(now) / 3600) } ?? 2
                return quota.used + (burn(account.id, quota: quota, now: now) ?? 0) * min(2, hoursToReset)
            }.max() ?? limiting.used
            let rank = ranked.firstIndex(of: account.id) ?? ranked.count
            let resetBonus = limiting.resets.map { $0.timeIntervalSince(now) < 7200 ? 5.0 : 0 } ?? 0
            let reason = "\(Int(100 - limiting.used))% left · \(limiting.label)"
                + (projected >= 100 ? " · projected to hit limit" : "")
                + (resetBonus > 0 ? " · resets soon" : "")
            let assigned = loads[account.id, default: 0]
            return Route(account: account, reason: reason + (assigned > 0 ? " · \(assigned) assigned" : ""),
                         score: 100 - projected - Double(rank) * 6 + resetBonus - Double(assigned) * 24)
        }
        if let current, let held = routes.first(where: { $0.account.id == current }) { return held }
        return routes.max(by: { $0.score < $1.score })
    }

    public func assignment(_ role: Role) -> Route? {
        let author = role == .reviewer ? route(.implementer)?.account.provider : nil
        return route(role, avoiding: author)
    }

    public static func demo(now: Date = .now) -> Deck {
        var deck = Deck()
        for (index, account) in deck.accounts.enumerated() where account.enabled {
            let used = [23.0, 62, 26, 40, 78][index]
            let reset = now.addingTimeInterval([493_200.0, 15_600, 218_000, 330_200, 74_400][index])
            for hour in [6.0, 3, 0] {
                let date = now.addingTimeInterval(-hour * 3600)
                deck.record(Reading(date: date, source: "Demo", quotas: [
                    Quota("Weekly", used: used - hour * Double(index + 1) / 2, resets: reset),
                    Quota("Short window", used: used / 2 - hour, resets: now.addingTimeInterval(14_400))
                ]), for: account.id)
            }
        }
        deck.lastRefresh = now
        return deck
    }
}

public struct Route: Sendable {
    public let account: Account
    public let reason: String
    public let score: Double
}

public func countdown(_ date: Date?, now: Date = .now) -> String {
    guard let date else { return "—" }
    let minutes = Int(ceil(date.timeIntervalSince(now) / 60))
    guard minutes > 0 else { return "Due" }
    if minutes >= 1440 { return "\(minutes / 1440)d \(minutes % 1440 / 60)h" }
    if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
    return "\(minutes)m"
}
