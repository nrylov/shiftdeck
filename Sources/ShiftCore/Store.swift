import Darwin
import Foundation

public struct DeckError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public struct Store: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        let environment = ProcessInfo.processInfo.environment
        let override = (environment["TURNSPAN_DATA_DIR"] ?? environment["SHIFTDECK_DATA_DIR"])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.directory = directory ?? override ?? Self.defaultDirectory(in: .applicationSupportDirectory)
    }

    static func defaultDirectory(in applicationSupport: URL) -> URL {
        let current = applicationSupport.appending(path: "Turnspan", directoryHint: .isDirectory)
        let legacy = applicationSupport.appending(path: "Shiftdeck", directoryHint: .isDirectory)
        // Keep existing installs and their background refresh jobs on the same store.
        if FileManager.default.fileExists(atPath: legacy.path), !FileManager.default.fileExists(atPath: current.path) {
            return legacy
        }
        return current
    }

    private var file: URL { directory.appending(path: "deck.json") }

    public func read() throws -> Deck {
        guard FileManager.default.fileExists(atPath: file.path) else { return Deck() }
        return try JSONDecoder().decode(Deck.self, from: Data(contentsOf: file))
    }

    @discardableResult
    public func update(_ change: (inout Deck) throws -> Void) throws -> Deck {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.appending(path: ".lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw DeckError("Could not open the deck lock.") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw DeckError("Could not lock the deck.") }
        defer { flock(descriptor, LOCK_UN) }
        var deck = try read()
        try change(&deck)
        try JSONEncoder().encode(deck).write(to: file, options: .atomic)
        return deck
    }

    public func refresh(force: Bool = false) async throws -> Deck {
        let initial = try read()
        if !force, let last = initial.lastRefresh, Date.now.timeIntervalSince(last) < Double(initial.interval * 60) {
            return initial
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = open(directory.appending(path: ".refresh").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw DeckError("Could not open the refresh lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return try read() }
        let deck = try read()
        if !force, let last = deck.lastRefresh, Date.now.timeIntervalSince(last) < Double(deck.interval * 60) {
            return deck
        }
        let started = Date.now
        let primary = deck.accounts.first { $0.id == "claude-a" }
        let outcomes = await withTaskGroup(of: (Account, Result<Reading, Error>, DetectedPlan?).self) { group in
            for account in deck.accounts where account.enabled {
                group.addTask {
                    async let plan = try? Subscriptions.detect(account, primary: account.id == "claude-b" ? primary : nil)
                    let reading = Result { try Usage.read(account) }
                    return (account, reading, await plan)
                }
            }
            var values: [(Account, Result<Reading, Error>, DetectedPlan?)] = []
            for await value in group { values.append(value) }
            return values
        }
        _ = try update { current in
            current.lastRefresh = Date.now
            var plans = current.detectedPlans ?? [:]
            for (account, result, plan) in outcomes where current.accounts.contains(account) {
                plans[account.id] = plan
                if let latest = current.latest(account.id), latest.date > started { continue }
                switch result {
                case .success(let reading): current.record(reading, for: account.id)
                case .failure(let error): current.errors[account.id] = error.localizedDescription
                }
            }
            current.detectedPlans = plans
        }
        return try await refreshSessions()
    }

    public func refreshSessions() async throws -> Deck {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = open(directory.appending(path: ".session-scan").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw DeckError("Could not open the session scan lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return try read() }
        defer { flock(lock, LOCK_UN) }
        let accounts = try read().accounts.filter(\.enabled)
        let outcomes = await withTaskGroup(of: (Account, Result<[RecentSession], Error>).self) { group in
            for account in accounts {
                group.addTask { (account, Result { try Sessions.scan(account) }) }
            }
            var rows: [(Account, Result<[RecentSession], Error>)] = []
            for await row in group { rows.append(row) }
            return rows
        }
        return try update { deck in
            var recents = deck.recentSessions ?? [:]
            var errors = deck.sessionErrors ?? [:]
            for (account, result) in outcomes where deck.accounts.contains(account) {
                switch result {
                case .success(let sessions):
                    recents[account.id] = sessions
                    errors[account.id] = nil
                case .failure(let error):
                    errors[account.id] = error.localizedDescription
                }
            }
            deck.recentSessions = recents
            deck.sessionErrors = errors
        }
    }
}
