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
        if FileManager.default.fileExists(atPath: file.path) {
            var deck = try JSONDecoder().decode(Deck.self, from: Data(contentsOf: file))
            AccountProfiles.migrate(&deck)
            return deck
        }
        var deck = Deck()
        deck.accounts = []
        AccountProfiles.discover(in: &deck, store: directory)
        return deck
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
        let outcomes = await withTaskGroup(of: (Account, Result<Reading, Error>, Subscriptions.Identity?).self) { group in
            for account in deck.accounts where account.enabled {
                group.addTask {
                    async let plan = try? Subscriptions.inspect(account)
                    let reading = Result { try Usage.read(account) }
                    return (account, reading, await plan)
                }
            }
            var values: [(Account, Result<Reading, Error>, Subscriptions.Identity?)] = []
            for await value in group { values.append(value) }
            return values
        }
        _ = try update { current in
            current.lastRefresh = Date.now
            var plans = current.detectedPlans ?? [:]
            var duplicates = current.duplicateAccountIDs ?? []
            var seenIdentity: Set<String> = []
            let valid = outcomes.filter { outcome in current.accounts.contains(outcome.0) }
            for account in current.accounts {
                guard let (_, result, identity) = valid.first(where: { $0.0.id == account.id }) else { continue }
                if let identity {
                    duplicates.remove(account.id)
                    if let email = identity.email,
                       !seenIdentity.insert(account.provider.rawValue + ":" + email.lowercased()).inserted {
                        duplicates.insert(account.id)
                        plans[account.id] = nil
                        current.errors[account.id] = "This sign-in is already used by another enabled profile."
                        continue
                    }
                }
                plans[account.id] = identity?.plan
                if let latest = current.latest(account.id), latest.date > started { continue }
                switch result {
                case .success(let reading): current.record(reading, for: account.id)
                case .failure(let error): current.errors[account.id] = error.localizedDescription
                }
            }
            current.duplicateAccountIDs = duplicates
            current.detectedPlans = plans
        }
        return try await refreshSessions()
    }

    public func discoverAccounts() throws -> Deck {
        try update { AccountProfiles.discover(in: &$0, store: directory) }
    }

    public func refreshSessions() async throws -> Deck {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = open(directory.appending(path: ".session-scan").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw DeckError("Could not open the session scan lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return try read() }
        defer { flock(lock, LOCK_UN) }
        let accounts = try discoverAccounts().accounts.filter(\.enabled)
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
