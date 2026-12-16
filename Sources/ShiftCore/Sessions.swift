import Foundation

public struct RecentSession: Codable, Identifiable, Sendable {
    public let accountID: String
    public let reference: String
    public let title: String
    public let directory: String
    public let updated: Date?
    public let desktop: Bool
    public var id: String { "\(accountID):\(reference)" }

    public func handoff(for account: Account, reference override: String? = nil) -> Handoff {
        var value = Handoff(account: account, role: .implementer, title: title, directory: directory, desktop: desktop)
        value.date = updated ?? .now
        value.sessionID = override ?? reference
        return value
    }
}

public enum Sessions {
    public static func scan(_ account: Account) throws -> [RecentSession] {
        switch account.provider {
        case .codex: return try codex(account)
        case .claude: return try claude(account)
        case .muse:
            let output = try Commands.run(try Commands.binary(account), ["sessions", "--json"], account: account)
            guard let rows = Usage.json(output)?["sessions"] as? [Usage.Object] else {
                throw DeckError("Muse did not return a session list.")
            }
            return rows.compactMap { row in
                guard let id = uuid(row["sessionId"]), row["attachable"] as? Bool == true else { return nil }
                return RecentSession(accountID: account.id, reference: id,
                    title: row["name"] as? String ?? row["workspaceLabel"] as? String ?? "Muse session",
                    directory: "", updated: nil, desktop: false)
            }
        case .antigravity:
            let binary = try Commands.binary(account)
            let help = try Commands.run(binary, ["conversations", "list", "--help"], account: account, timeout: 5)
            guard help.contains("--sort"), help.contains("--limit") else {
                throw DeckError("Update agy for saved conversations.")
            }
            let output = try Commands.run(binary, ["conversations", "list", "--limit", "0"], account: account)
            return antigravityRows(output, account: account)
        case .grok:
            let output = try Commands.run(try Commands.binary(account), ["sessions", "list", "--all", "--limit", "30"], account: account)
            return output.split(whereSeparator: \.isNewline).compactMap { line in
                let parts = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard let first = parts.first, let id = uuid(String(first)) else { return nil }
                return RecentSession(accountID: account.id, reference: id, title: parts.count > 1 ? String(parts[1]) : "Grok session",
                                     directory: "", updated: nil, desktop: false)
            }
        }
    }

    private static func codex(_ account: Account) throws -> [RecentSession] {
        let request = """
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"shiftdeck","version":"0.2.0"}}}
        {"method":"initialized"}
        {"id":2,"method":"thread/list","params":{"limit":40,"sortKey":"updated_at","useStateDbOnly":true}}
        """
        let binary = try Commands.binary(account)
        let output = try Commands.run(binary, ["app-server", "--listen", "stdio://"], account: account,
                                      input: request + "\n", timeout: 15) { value in
            value.split(whereSeparator: \.isNewline).contains { Usage.json(String($0))?["id"] as? Int == 2 }
        }
        let response = output.split(whereSeparator: \.isNewline).compactMap { Usage.json(String($0)) }
            .first { $0["id"] as? Int == 2 }
        guard let result = response?["result"] as? Usage.Object, let rows = result["data"] as? [Usage.Object] else {
            throw DeckError("Codex did not return a thread list.")
        }
        return rows.compactMap { row in
            guard let id = uuid(row["id"]), row["ephemeral"] as? Bool != true else { return nil }
            return RecentSession(accountID: account.id, reference: "codex://threads/\(id)",
                                 title: title(row["name"], row["preview"], fallback: "Codex session"),
                                 directory: row["cwd"] as? String ?? "", updated: date(row["updatedAt"]), desktop: true)
        }
    }

    static func claude(_ account: Account, home: URL = .homeDirectory) throws -> [RecentSession] {
        let root: URL
        if let path = account.desktopDataDirectory, !path.isEmpty {
            root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        } else {
            let folder = account.id == "claude-b" ? "Claude-Account2" : "Claude"
            root = home.appending(path: "Library/Application Support/\(folder)")
        }
        let index = root.appending(path: "claude-code-sessions", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: index.path) { return [] }
        guard let entries = FileManager.default.enumerator(at: index, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw DeckError("Claude’s desktop session index is unavailable.")
        }
        let rows: [RecentSession] = entries.compactMap { entry in
            guard entries.level == 3, let file = entry as? URL, file.lastPathComponent.hasPrefix("local_"),
                  file.pathExtension == "json", let props = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  props.isRegularFile == true, (props.fileSize ?? Int.max) < 1_000_000,
                  let data = try? Data(contentsOf: file),
                  let row = (try? JSONSerialization.jsonObject(with: data)) as? Usage.Object,
                  row["isArchived"] as? Bool != true,
                  let identifier = row["sessionId"] as? String,
                  identifier.hasPrefix("local_"), uuid(String(identifier.dropFirst(6))) != nil else { return nil }
            return RecentSession(accountID: account.id, reference: "claude://claude.ai/epitaxy/\(identifier)",
                                 title: title(row["title"], nil, fallback: "Claude Code session"),
                                 directory: row["cwd"] as? String ?? "",
                                 updated: date(row["lastActivityAt"] ?? row["createdAt"]), desktop: true)
        }
        return Array(sorted(rows).prefix(30))
    }

    static func antigravityRows(_ output: String, account: Account) -> [RecentSession] {
        let regex = #/^([a-fA-F0-9-]{36})\s+\S+\s+\S+\s+(\d{4}-\d{2}-\d{2} \d{2}:\d{2})\s+(active|idle)\s+(.*)$/#
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH:mm"
        let rows = output.split(whereSeparator: \.isNewline).compactMap { line -> RecentSession? in
            guard let match = String(line).firstMatch(of: regex) else { return nil }
            return RecentSession(accountID: account.id, reference: String(match.1), title: String(match.4),
                                 directory: "", updated: date.date(from: String(match.2)), desktop: false)
        }
        return Array(sorted(rows).prefix(30))
    }

    public static func sorted(_ rows: [RecentSession]) -> [RecentSession] {
        rows.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    private static func uuid(_ value: Any?) -> String? {
        guard let id = value as? String, UUID(uuidString: id) != nil else { return nil }
        return id
    }

    private static func title(_ primary: Any?, _ alternate: Any?, fallback: String) -> String {
        for value in [primary, alternate] {
            if let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
            }
        }
        return fallback
    }

    private static func date(_ value: Any?) -> Date? {
        guard let stamp = (value as? NSNumber)?.doubleValue, stamp.isFinite, stamp > 0 else { return nil }
        return Date(timeIntervalSince1970: stamp > 100_000_000_000 ? stamp / 1000 : stamp)
    }
}
