import CryptoKit
import Foundation

public extension Provider {
    var profileVariable: String? {
        switch self {
        case .codex: "CODEX_HOME"
        case .claude: "CLAUDE_CONFIG_DIR"
        default: nil
        }
    }

    var defaultAccountID: String {
        switch self {
        case .claude: "claude-a"
        case .antigravity: "google"
        default: rawValue
        }
    }
}

public extension Account {
    var supportsDesktop: Bool {
        provider.desktop && (configDirectory.isEmpty || provider == .claude && desktopAppPath?.isEmpty == false)
    }

    static func standard(_ provider: Provider) -> Account {
        let label: String
        switch provider {
        case .codex: label = "Codex"
        case .claude: label = "Claude Code"
        case .antigravity: label = "Antigravity"
        case .muse: label = "Muse Code"
        case .grok: label = "Grok Build"
        }
        return Account(id: provider.defaultAccountID, provider: provider, name: label, plan: "", enabled: provider != .grok)
    }
}

enum AccountProfiles {
    private static let fm = FileManager.default
    private static let legacyProfile = "~/.config/shiftdeck/claude-secondary"

    static func expand(_ value: String, home: URL = .homeDirectory) -> String {
        value.hasPrefix("~/") ? home.appending(path: String(value.dropFirst(2))).path : value
    }

    static func canonical(_ value: String, home: URL = .homeDirectory) -> String {
        URL(fileURLWithPath: expand(value, home: home)).standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func defaultDirectory(_ provider: Provider, home: URL = .homeDirectory) -> String? {
        switch provider {
        case .codex:
            let configured = ProcessInfo.processInfo.environment["CODEX_HOME"]
            return configured.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? home.appending(path: ".codex").path
        case .claude: return home.appending(path: ".claude").path
        default: return nil
        }
    }

    static func profileKey(_ account: Account, home: URL = .homeDirectory) -> String? {
        let path = account.configDirectory.isEmpty ? defaultDirectory(account.provider, home: home) : account.configDirectory
        return path.map { canonical($0, home: home) }
    }

    static func newAccount(_ provider: Provider, existing: [Account], store: URL) throws -> Account {
        let peers = existing.filter { $0.provider == provider }
        var account = Account.standard(provider)
        account.enabled = true
        if !peers.isEmpty {
            guard provider.profileVariable != nil else {
                throw DeckError("Turnspan uses the host’s active \(provider.name) sign-in.")
            }
            account = isolated(provider, name: account.name, store: store)
        }
        return account
    }

    private static func isolated(_ provider: Provider, name: String, store: URL) -> Account {
        let id = provider.rawValue + "-" + UUID().uuidString.lowercased()
        return Account(id: id, provider: provider, name: name, plan: "",
                       configDirectory: store.appending(path: "profiles/\(id)").path)
    }

    static func migrate(_ deck: inout Deck, home: URL = .homeDirectory) {
        guard deck.profileMigrationComplete != true else { return }
        deck.profileMigrationComplete = true
        guard let index = deck.accounts.firstIndex(where: { $0.id == "claude-b" && $0.provider == .claude }) else { return }
        var account = deck.accounts[index]
        let desktops = extraClaudeDesktops(home: home)
        let matched = account.desktopDataDirectory.flatMap { path in
            desktops.first { canonical($0.data.path, home: home) == canonical(path, home: home) }
        } ?? (account.desktopDataDirectory == nil && desktops.count == 1 ? desktops.first : nil)
        if account.desktopDataDirectory == nil { account.desktopDataDirectory = matched?.data.path }
        if account.desktopAppPath == nil { account.desktopAppPath = matched?.app?.path }
        let pristine = account.name == "Claude · Secondary" && account.plan.isEmpty && account.enabled
            && account.binary.isEmpty && account.stopAt == nil && account.configDirectory == legacyProfile
            && account.desktopDataDirectory == nil && account.desktopAppPath == nil
        if pristine && !isDirectory(home.appending(path: ".config/shiftdeck/claude-secondary"))
            && deck.history[account.id]?.isEmpty != false && deck.recentSessions?[account.id]?.isEmpty != false
            && deck.handoffs.allSatisfy({ $0.account.id != account.id })
            && deck.developmentTasks?.contains(where: { $0.accountID == account.id }) != true
            && deck.detectedPlans?[account.id] == nil && deck.monthlyPrice(for: account.id) == nil {
            deck.accounts.remove(at: index)
        } else {
            deck.accounts[index] = account
        }
    }

    static func discover(in deck: inout Deck, store: URL, home: URL = .homeDirectory,
                         installed: (Provider) -> Bool = { (try? Commands.binary(.standard($0))) != nil }) {
        for provider in Provider.allCases where !deck.accounts.contains(where: { $0.id == provider.defaultAccountID }) {
            guard installed(provider) || provider == .claude && isDirectory(home.appending(path: "Library/Application Support/Claude/claude-code-sessions")) else {
                continue
            }
            if let key = profileKey(.standard(provider), home: home),
               deck.accounts.contains(where: { $0.provider == provider && profileKey($0, home: home) == key }) { continue }
            if provider.profileVariable == nil && deck.accounts.contains(where: { $0.provider == provider }) { continue }
            var account = Account.standard(provider)
            account.enabled = true
            deck.accounts.append(account)
        }

        for desktop in extraClaudeDesktops(home: home) {
            let key = canonical(desktop.data.path, home: home)
            guard !deck.accounts.contains(where: {
                $0.provider == .claude && $0.desktopDataDirectory.map { canonical($0, home: home) } == key
            }) else { continue }
            let identifier = "claude-" + stableID(key)
            var account = Account(id: identifier, provider: .claude, name: desktop.data.lastPathComponent, plan: "",
                                  configDirectory: store.appending(path: "profiles/\(identifier)").path)
            account.desktopDataDirectory = desktop.data.path
            account.desktopAppPath = desktop.app?.path
            deck.accounts.append(account)
        }
    }

    static func save(_ account: Account, to deck: inout Deck) throws {
        var edited = account
        edited.name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.name.isEmpty else { throw DeckError("Enter a display name.") }
        edited.configDirectory = edited.configDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !edited.configDirectory.isEmpty {
            guard edited.provider.profileVariable != nil, expand(edited.configDirectory).hasPrefix("/") else {
                throw DeckError("Choose an absolute profile directory or a path starting with ~/.")
            }
            edited.configDirectory = canonical(edited.configDirectory)
            if edited.configDirectory == profileKey(.standard(edited.provider)) { edited.configDirectory = "" }
        }
        let peers = deck.accounts.filter { $0.provider == edited.provider && $0.id != edited.id }
        if !peers.isEmpty && (edited.provider.profileVariable == nil ||
            peers.contains(where: { profileKey($0) == profileKey(edited) })) {
            throw DeckError("Give each \(edited.provider.name) account a different CLI profile.")
        }

        if let path = edited.desktopAppPath, !path.isEmpty {
            let app = expand(path)
            guard app.hasPrefix("/"), app.hasSuffix(".app"), Bundle(path: app)?.executableURL != nil else {
                throw DeckError("Choose an installed macOS application bundle.")
            }
            edited.desktopAppPath = app
        }
        if edited.desktopAppPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { edited.desktopAppPath = nil }
        if edited.desktopDataDirectory?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { edited.desktopDataDirectory = nil }
        if let path = edited.desktopDataDirectory, !path.isEmpty {
            let data = expand(path)
            guard data.hasPrefix("/"), isDirectory(URL(fileURLWithPath: data)) else { throw DeckError("Choose an existing desktop data directory.") }
            let canonicalData = canonical(data)
            guard !peers.contains(where: { peer in
                let desktop = Sessions.claudeIndex(peer)?.deletingLastPathComponent().path
                return desktop.map { canonical($0) } == canonicalData
            }) else { throw DeckError("This desktop data folder is already linked to another Claude account.") }
            edited.desktopDataDirectory = canonicalData
        }
        if let index = deck.accounts.firstIndex(where: { $0.id == edited.id }) {
            let old = deck.accounts[index]
            guard edited.provider == old.provider else { throw DeckError("This account’s provider cannot change.") }
            if old.binary != edited.binary || profileKey(old) != profileKey(edited) {
                deck.history[edited.id] = nil
                deck.detectedPlans?[edited.id] = nil
                deck.errors[edited.id] = nil
            }
            if old.desktopDataDirectory != edited.desktopDataDirectory || profileKey(old) != profileKey(edited) {
                deck.recentSessions?[edited.id] = nil
            }
            deck.accounts[index] = edited
            for index in deck.handoffs.indices where deck.handoffs[index].account.id == edited.id {
                deck.handoffs[index].account = edited
            }
        } else {
            deck.accounts.append(edited)
        }
        deck.duplicateAccountIDs?.remove(edited.id)
        deck.lastRefresh = nil
    }

    private static func extraClaudeDesktops(home: URL) -> [(data: URL, app: URL?)] {
        let support = home.appending(path: "Library/Application Support")
        let apps = directories(home.appending(path: "Applications")) + directories(URL(fileURLWithPath: "/Applications"))
        return directories(support).compactMap { folder in
            guard folder.lastPathComponent != "Claude", isDirectory(folder.appending(path: "claude-code-sessions")) else { return nil }
            let app = apps.first {
                $0.pathExtension == "app" && matchName($0.deletingPathExtension().lastPathComponent) == matchName(folder.lastPathComponent)
                    && Bundle(url: $0)?.executableURL != nil
            }
            return (folder, app)
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func directories(_ url: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter(isDirectory)
            .sorted { $0.path < $1.path }
    }

    private static func matchName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func stableID(_ path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
