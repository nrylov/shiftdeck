import Foundation

public struct TokenVolume: Codable, Sendable, Equatable {
    public var input = 0
    public var cachedInput = 0
    public var output = 0
    public var total: Int { input + output }

    mutating func add(_ other: Self) {
        input += other.input
        cachedInput += other.cachedInput
        output += other.output
    }
}

public struct LineVolume: Codable, Sendable, Equatable {
    public var added = 0
    public var removed = 0

    mutating func add(_ other: Self) {
        added += other.added
        removed += other.removed
    }
}

public struct WorkVolume: Codable, Sendable {
    public var tokens: TokenVolume?
    public var lines: LineVolume?
    public var activeSessions = 0
    public var completedTurns = 0
    public var edits = 0
    public var checksPassed = 0
    public var commits = 0
    public var outcomes: [String: Int] = [:]
    public var completedOutcomes: Int { outcomes.values.reduce(0, +) }

    mutating func addTokens(_ value: TokenVolume) {
        if tokens == nil { tokens = TokenVolume() }
        tokens?.add(value)
    }

    mutating func addLines(_ value: LineVolume) {
        if lines == nil { lines = LineVolume() }
        lines?.add(value)
    }

    mutating func add(_ other: Self) {
        if let value = other.tokens { addTokens(value) }
        if let value = other.lines { addLines(value) }
        activeSessions += other.activeSessions
        completedTurns += other.completedTurns
        edits += other.edits
        checksPassed += other.checksPassed
        commits += other.commits
        outcomes.merge(other.outcomes, uniquingKeysWith: +)
    }
}

public struct MeasuredOutcome: Codable, Identifiable, Sendable {
    public var id = UUID()
    public let accountID: String
    public let role: Role
    public let date: Date
    public let title: String

    public init(accountID: String, role: Role, date: Date, title: String) {
        self.accountID = accountID
        self.role = role
        self.date = date
        self.title = title
    }
}

public struct AnalyticsReport: Codable, Sendable {
    public struct QuotaPoint: Codable, Sendable {
        public let date: Date
        public let name: String
        public let used: Double
        public let resets: Date?

        public var weekly: Bool {
            let label = name.lowercased()
            return label.contains("week") || label.contains("7 day") || label.contains("7-day")
        }
    }

    public struct Day: Codable, Sendable {
        public let date: Date
        public let work: WorkVolume
    }

    public struct Row: Codable, Identifiable, Sendable {
        public var id: String { account.id }
        public let account: Account
        public let monthlyUSD: Double?
        public let estimatedPeriodUSD: Double?
        public let work: WorkVolume
        public let days: [Day]
        public let quotas: [QuotaPoint]
        public let filesMeasured: Int
        public let filesTruncated: Int
        public let filesPending: Int
        public let filesDeferred: Int
    }

    public let generated: Date
    public let rangeDays: Int
    public let start: Date
    public let timeZone: String
    public let rows: [Row]
    public let outcomes: [MeasuredOutcome]
    public let gitClaudeCommits: [GitClaudeRepository]?
}

extension Deck {
    public func monthlyPrice(for account: String) -> Double? {
        guard let value = analyticsMonthlyUSD?[account], value.isFinite, value >= 0 else { return nil }
        return value
    }
}

public enum Analytics {
    public static func report(store: Store, days requestedDays: Int, now: Date = .now,
                              home: URL = .homeDirectory) throws -> AnalyticsReport {
        let days = min(90, max(1, requestedDays))
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
        let deck = try store.read()
        let coordinatorOutcomes = (deck.developmentTasks ?? []).compactMap { task -> MeasuredOutcome? in
            guard task.phase == .completed, let date = task.completedAt, let account = task.accountID else { return nil }
            var outcome = MeasuredOutcome(accountID: account, role: task.role, date: date, title: task.title)
            outcome.id = task.id
            return outcome
        }
        let outcomes = ((deck.analyticsOutcomes ?? []) + coordinatorOutcomes)
            .filter { $0.date >= start && $0.date <= now }
            .sorted { $0.date > $1.date }
        let logs = AnalyticsLogs(store: store, home: home, start: start, now: now, calendar: calendar)
        let accounts = deck.accounts.filter { account in
            account.enabled || deck.history[account.id] != nil || outcomes.contains { $0.accountID == account.id }
        }
        let measured = logs.measure(accounts)
        let rows = accounts.map { account in
            let source = measured[account.id] ?? AnalyticsLogs.Measurement()
            var byDate = source.days
            for outcome in outcomes where outcome.accountID == account.id {
                byDate[calendar.startOfDay(for: outcome.date), default: WorkVolume()].outcomes[outcome.role.rawValue, default: 0] += 1
            }
            let ordered = byDate.filter { $0.key >= start && $0.key <= today }.sorted { $0.key < $1.key }
            var total = WorkVolume()
            for (_, work) in ordered { total.add(work) }
            total.activeSessions = source.activeSessions
            let quota = (deck.history[account.id] ?? []).filter { $0.date >= start && $0.date <= now }
                .sorted { $0.date < $1.date }.flatMap { reading in
                    reading.quotas.map { AnalyticsReport.QuotaPoint(date: reading.date, name: $0.label,
                                                                   used: $0.used, resets: $0.resets) }
                }
            let monthly = deck.monthlyPrice(for: account.id)
            let billableDays = max(1, now.timeIntervalSince(start) / 86_400)
            return AnalyticsReport.Row(account: account, monthlyUSD: monthly,
                estimatedPeriodUSD: monthly.map { $0 * billableDays / (365.25 / 12) }, work: total,
                days: ordered.map { .init(date: $0.key, work: $0.value) }, quotas: quota,
                filesMeasured: source.filesMeasured, filesTruncated: source.filesTruncated, filesPending: source.filesPending,
                filesDeferred: source.filesDeferred)
        }
        let gitCommits = GitAnalytics.claudeCommits(projects: deck.projects, start: start, now: now)
        return AnalyticsReport(generated: now, rangeDays: days, start: start, timeZone: calendar.timeZone.identifier,
                               rows: rows, outcomes: outcomes, gitClaudeCommits: gitCommits)
    }
}
