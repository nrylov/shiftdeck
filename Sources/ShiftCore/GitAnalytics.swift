import Foundation

public struct GitClaudeRepository: Codable, Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let commits: Int
    public let lastHour: Int
    public let truncated: Bool?
}

enum GitAnalytics {
    private static let account = Account.standard(.claude)

    static func claudeCommits(projects: [WorkspaceProject], start: Date, now: Date) -> [GitClaudeRepository] {
        let limit = 50_000
        var seenRepositories: Set<String> = []
        var results: [GitClaudeRepository] = []
        for project in projects.prefix(60) {
            guard seenRepositories.count < 24 else { break }
            guard let root = run(["-C", project.path, "rev-parse", "--path-format=absolute", "--git-common-dir"], timeout: 2)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  root.hasPrefix("/") else { continue }
            let common = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
            guard seenRepositories.insert(common.path).inserted else { continue }
            let format = "%aI%x1f%ae%x1f%s%x1f%(trailers:key=Co-authored-by,valueonly,unfold,separator=%x1e)"
            guard let log = run(["-C", project.path, "log", "--all",
                "--no-show-signature", "--no-notes", "--since-as-filter=\(ISO8601DateFormatter().string(from: start))",
                "--max-count=\(limit + 1)", "--format=\(format)"], timeout: 5) else { continue }
            let rows = log.split(separator: "\n", maxSplits: limit)
            let dates = authoredDates(rows.prefix(limit).joined(separator: "\n"), start: start, now: now)
            guard !dates.isEmpty else { continue }
            let display = common.lastPathComponent == ".git" ? common.deletingLastPathComponent().path : project.path
            results.append(GitClaudeRepository(path: display, commits: dates.count,
                                               lastHour: dates.filter { now.timeIntervalSince($0) <= 3_600 }.count,
                                               truncated: rows.count > limit))
        }
        return results.sorted {
            $0.commits == $1.commits ? $0.path < $1.path : $0.commits > $1.commits
        }
    }

    static func authoredDates(_ log: String, start: Date, now: Date) -> [Date] {
        struct Signature: Hashable {
            let date: Date
            let author: String
            let subject: String
        }
        var seen: Set<Signature> = []
        let timestamp = ISO8601DateFormatter()
        var dates: [Date] = []
        // An unchanged author, authored date, and subject identifies the usual
        // case of the same commit appearing on multiple rebased refs.
        for line in log.split(separator: "\n") {
            let fields = line.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, let date = timestamp.date(from: String(fields[0])), date >= start, date <= now,
                  fields[3].split(separator: "\u{1e}").contains(where: isClaude) else { continue }
            let signature = Signature(date: date, author: fields[1].lowercased(), subject: String(fields[2]))
            if seen.insert(signature).inserted { dates.append(date) }
        }
        return dates
    }

    private static func run(_ arguments: [String], timeout: Double) -> String? {
        try? Commands.run("/usr/bin/env", ["GIT_NO_LAZY_FETCH=1", "GIT_OPTIONAL_LOCKS=0", "/usr/bin/git"] + arguments,
                          account: account, timeout: timeout)
    }

    private static func isClaude(_ trailer: Substring) -> Bool {
        trailer.wholeMatch(of: #/(?i)\s*Claude(?:\s[^<>]*)?\s*<[^<>\s@]+@anthropic\.com>\s*/#) != nil
    }
}
