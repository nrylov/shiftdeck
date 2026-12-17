import AppKit
import Darwin
import Foundation
import ShiftCore

private let help = """
Usage
  turnspan [watch] [--demo]    Live terminal dashboard
  turnspan status [--demo]     Print one snapshot
  turnspan analytics [--days N] [--json]   Compare recorded usage and outcomes
  turnspan refresh [--if-due]  Poll installed subscription CLIs
  turnspan pin TITLE URL [--account ID]   Save a provider session link
  turnspan sessions [--scan]   List recent sessions and saved links
  turnspan inspect ID [--messages]   Inspect a locally discovered session
  turnspan cutoff ID PERCENT    Update a subscription cutoff
  turnspan usage ID PERCENT [LABEL] [RESET-ISO8601]
  turnspan run --title TITLE --task FILE [options]
  turnspan wrap               Print a wrap-up request for the outgoing agent

Run options
  --handoff FILE   Markdown notes from the outgoing session
  --from ACCOUNT   Keep this account while it is below its cutoff
  --switch         Select a different account from --from
  --account ID     Select an account manually
  --role ROLE      Implementer, Independent reviewer, Planner, or Coordinator
  --author VENDOR  Exclude the author's provider for an independent review
  --workspace DIR  Workspace on this host (defaults to the current directory)
  --model ID       Model ID or alias for the selected provider
  --effort LEVEL   low, medium, high, xhigh, or max

Use 'ssh -t studio turnspan watch' for the Studio dashboard and
'ssh -t studio turnspan run …' to work in an agent TUI on the Studio.
"""

@main
struct CLI {
    static func main() async {
        do {
            try await execute(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func execute(_ arguments: [String]) async throws {
        let store = Store()
        let demo = arguments.contains("--demo")
        switch arguments.first {
        case "--help", "-h", "help": print(help)
        case HostCommand.request.rawValue: try await HostAccess.serveRequest()
        case HostCommand.provider.rawValue: try HostAccess.serveProvider()
        case "status":
            print(render(demo ? .demo() : try store.read(), color: false, demo: demo))
        case "analytics":
            let dayOption = arguments.firstIndex(of: "--days")
            let raw = dayOption.flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil }
            guard dayOption == nil || raw.map({ (1...90).contains($0) }) == true else {
                throw DeckError("Choose a period from 1 to 90 days.")
            }
            let report = try Analytics.report(store: store, days: raw ?? 30)
            if arguments.contains("--json") {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([0x0a]))
            } else {
                for row in report.rows {
                    let tokens = row.work.tokens.map { String($0.total) } ?? "unknown"
                    let lines = row.work.lines.map { "+\($0.added)/−\($0.removed)" } ?? "unknown"
                    print("\(clean(row.account.name)) · \(row.work.completedOutcomes) outcomes · \(row.work.checksPassed) passed checks · \(row.work.commits) session commits · \(tokens) tokens · \(lines) lines")
                    if row.filesPending + row.filesDeferred + row.filesTruncated > 0 {
                        print("  Partial file coverage · \(row.filesDeferred) pending · \(row.filesPending) unavailable · \(row.filesTruncated) tails")
                    }
                }
                for repo in report.gitClaudeCommits ?? [] {
                    let suffix = repo.truncated == true ? "+" : ""
                    print("\(clean(repo.path)) · \(repo.commits)\(suffix) Claude co-authored commits in Git · \(repo.lastHour)\(suffix) in the last hour")
                }
            }
        case "refresh":
            let deck = try await store.refresh(force: !arguments.contains("--if-due"))
            print(render(deck, color: false, demo: false))
        case "wrap":
            print("Write a concise Markdown handoff with exact paths, verification results and the first pending step.\n\n" + Continuation.template)
        case "pin":
            guard arguments.count == 3 || (arguments.count == 5 && arguments[3] == "--account") else {
                throw DeckError("Usage: turnspan pin TITLE URL [--account ID]")
            }
            let provider = try Launch.bookmark(arguments[2])
            let accountID = arguments.count == 5 ? arguments[4] : nil
            try store.update { deck in
                let accounts = deck.accounts.filter { $0.provider == provider }
                let selected = accountID.flatMap { id in accounts.first { $0.id == id } }
                guard let account = accountID == nil && accounts.count == 1 ? accounts.first : selected else {
                    throw DeckError(accounts.isEmpty ? "Add a \(provider.name) account first." : "Choose the matching profile with --account ID.")
                }
                if deck.handoffs.contains(where: { $0.sessionID == arguments[2] && $0.account.id == account.id }) { return }
                var entry = Handoff(account: account, role: .implementer, title: arguments[1], directory: "", desktop: true)
                entry.sessionID = arguments[2]
                deck.handoffs.append(entry)
            }
            print("Bookmarked \(clean(arguments[1])).")
        case "sessions":
            let deck = if arguments.contains("--scan") { try await store.refreshSessions() } else { try store.read() }
            for session in deck.handoffs.reversed() {
                print("\(clean(session.title))  ·  \(session.account.provider.name)  \(clean(session.sessionID))")
            }
            let recent = Sessions.sorted(deck.recentSessions?.values.flatMap { $0 } ?? [])
            for session in recent where deck.accounts.contains(where: { $0.id == session.accountID && $0.enabled }) {
                print("\(clean(session.title))  ·  \(session.accountID)  \(clean(session.reference))")
            }
            for (account, error) in (deck.sessionErrors ?? [:]).sorted(by: { $0.key < $1.key }) {
                FileHandle.standardError.write(Data("\(clean(account)): \(clean(error))\n".utf8))
            }
        case "inspect":
            guard arguments.count >= 2 else { throw DeckError("Usage: turnspan inspect ID [--messages]") }
            let deck = try store.read()
            let term = arguments[1]
            let local = Sessions.sorted(deck.recentSessions?.values.flatMap { $0 } ?? []).filter {
                $0.id == term || $0.reference == term || URL(string: $0.reference)?.lastPathComponent == term
                    || $0.title.caseInsensitiveCompare(term) == .orderedSame
            }
            var handoff: Handoff
            if local.count == 1, let item = local.first,
               let account = deck.accounts.first(where: { $0.id == item.accountID }) {
                handoff = item.handoff(for: account)
            } else if let item = deck.handoffs.first(where: { $0.sessionID == term || $0.id.uuidString == term }) {
                handoff = item
            } else {
                throw DeckError("Choose a unique session ID or exact title from turnspan sessions --scan.")
            }
            if let account = deck.accounts.first(where: { $0.id == handoff.account.id }) { handoff.account = account }
            let reader = try ActivityReader.connect(handoff)
            let activity = try reader.read()
            print("\(clean(handoff.title)) · \(clean(activity.status))")
            if let plan = activity.checklist, !plan.isEmpty {
                print("Plan · \(plan.filter(\.isComplete).count) of \(plan.count) complete")
                for item in plan {
                    let mark = item.isComplete ? "✓" : item.isActive ? "◐" : item.status == "cancelled" ? "−" : "○"
                    print("  \(mark) \(clean(item.isActive ? item.activeText ?? item.text : item.text))")
                }
            }
            for row in activity.work.prefix(20) {
                print("  \(clean(row.kind)) · \(clean(row.state)) · \(clean(row.title))")
            }
            if arguments.contains("--messages") {
                for item in activity.messages { print("\n\(clean(item.author))\n\(item.text.split(separator: "\n", omittingEmptySubsequences: false).map { clean(String($0)) }.joined(separator: "\n"))") }
            }
        case "cutoff":
            guard arguments.count == 3, let stop = Int(arguments[2]), (1...100).contains(stop) else {
                throw DeckError("Usage: turnspan cutoff ID PERCENT (1–100)")
            }
            try store.update { deck in
                guard let index = deck.accounts.firstIndex(where: { $0.id == arguments[1] }) else {
                    throw DeckError("Unknown account ID.")
                }
                deck.accounts[index].stopAt = stop
            }
        case "usage":
            guard (3...5).contains(arguments.count), let percent = Double(arguments[2]),
                  (0...100).contains(percent) else {
                throw DeckError("Usage: turnspan usage ID PERCENT [LABEL] [RESET-ISO8601]")
            }
            let label = arguments.count >= 4 ? arguments[3] : "Weekly"
            var reset: Date?
            if arguments.count == 5 {
                reset = ISO8601DateFormatter().date(from: arguments[4])
                if reset == nil { throw DeckError("Enter an ISO 8601 reset time, including the time zone.") }
            }
            try store.update { deck in
                let id = arguments[1]
                guard deck.accounts.contains(where: { $0.id == id }) else { throw DeckError("Unknown account ID.") }
                deck.recordManual(id, quota: Quota(label, used: percent, resets: reset))
            }
        case "run":
            try await runAgent(Array(arguments.dropFirst()), store: store)
        case "watch", "--demo", nil:
            guard isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0 else {
                print(render(demo ? .demo() : try store.read(), color: false, demo: demo))
                return
            }
            try await watch(store, demo: demo)
        default: throw DeckError(help)
        }
    }

    static func runAgent(_ arguments: [String], store: Store) async throws {
        var values: [String: String] = [:]
        var switches = false
        var index = 0
        let keys = ["--title", "--task", "--handoff", "--from", "--account", "--role", "--author", "--workspace", "--model", "--effort"]
        while index < arguments.count {
            let flag = arguments[index]
            if flag == "--switch" { switches = true; index += 1; continue }
            guard keys.contains(flag), index + 1 < arguments.count else { throw DeckError("Unknown or incomplete option \(flag).") }
            values[flag] = arguments[index + 1]
            index += 2
        }
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 else {
            throw DeckError("Run in an interactive terminal. For SSH, pass -t.")
        }
        guard let title = values["--title"], !title.isEmpty, let taskPath = values["--task"] else {
            throw DeckError("Supply --title and --task FILE.")
        }
        let role: Role
        if let roleName = values["--role"] {
            guard let match = Role.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(roleName) == .orderedSame }) else {
                throw DeckError("Unknown role \(roleName).")
            }
            role = match
        } else { role = .implementer }
        let author = values["--author"].flatMap { Provider(rawValue: $0.lowercased()) }
        if values["--author"] != nil && author == nil { throw DeckError("Unknown author provider.") }

        func notes(_ file: String) throws -> String {
            try Continuation.readNotes(at: URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
        }
        let task = try notes(taskPath)
        let handoff = try values["--handoff"].map(notes) ?? ""
        guard !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DeckError("The task file is empty.")
        }
        let workspace = URL(fileURLWithPath: ((values["--workspace"] ?? FileManager.default.currentDirectoryPath) as NSString).expandingTildeInPath).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DeckError("The workspace does not exist on this host.")
        }

        let deck = if values["--account"] == nil { try await store.refresh() } else { try store.read() }
        if let from = values["--from"], !deck.accounts.contains(where: { $0.id == from }) {
            throw DeckError("Unknown outgoing account \(from).")
        }
        let account: Account
        if let explicit = values["--account"] {
            guard let chosen = deck.accounts.first(where: { $0.id == explicit && $0.enabled }),
                  role != .reviewer || chosen.provider != author else {
                throw DeckError("Choose an enabled account that matches the role.")
            }
            account = chosen
        } else {
            guard let route = deck.route(role, avoiding: author, keeping: values["--from"], forceSwitch: switches) else {
                throw DeckError("No account has a usable reading below its cutoff. Check status or select --account.")
            }
            account = route.account
        }

        let prompt = "Role: \(role.rawValue)\n\n" + (handoff.isEmpty && values["--from"] == nil
            ? task : Continuation.prompt(task: task, handoff: handoff))
        guard !prompt.contains("\u{0}"), prompt.utf8.count < 100_000 else {
            throw DeckError("Keep the combined prompt under 100 KB and remove any null characters.")
        }
        let effort = values["--effort"].flatMap(Effort.init(rawValue:))
        if values["--effort"] != nil && effort == nil { throw DeckError("Unknown effort level.") }
        let options = SessionOptions(model: values["--model"] ?? "", effort: effort)
        let arguments = try options.arguments(for: account.provider, prompt: prompt)
        let binary = try Commands.binary(account)
        guard FileManager.default.changeCurrentDirectoryPath(workspace.path) else {
            throw DeckError("Could not enter the workspace.")
        }
        var record = Handoff(account: account, role: role, title: title, directory: workspace.path, desktop: false)
        if options.isConfigured { record.options = options }
        try store.update { deck in
            deck.remember(workspace.path)
            deck.handoffs.append(record)
        }
        FileHandle.standardError.write(Data(("Opening \(clean(account.name)) on \(Host.current().localizedName ?? "this host")\n").utf8))
        let environment = Commands.environment(account)
        for key in ProcessInfo.processInfo.environment.keys where environment[key] == nil { unsetenv(key) }
        for (key, value) in environment where key != "NO_COLOR" { setenv(key, value, 1) }
        let args: [UnsafeMutablePointer<CChar>?] = ([binary] + arguments).map { strdup($0) } + [nil]
        defer { args.forEach { free($0) } }
        let outcome = args.withUnsafeBufferPointer { execv(binary, $0.baseAddress!) }
        if outcome == -1 {
            try store.update { $0.handoffs.removeAll { $0.id == record.id } }
            throw DeckError("Could not launch \(account.provider.executable).")
        }
    }

    static func watch(_ store: Store, demo: Bool) async throws {
        var original = termios()
        guard tcgetattr(STDIN_FILENO, &original) == 0 else { throw DeckError("Could not initialize the terminal.") }
        var mode = original
        mode.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG)
        guard tcsetattr(STDIN_FILENO, TCSANOW, &mode) == 0 else { throw DeckError("Could not prepare terminal input.") }
        write("\u{1b}[?1049h\u{1b}[?25l")
        defer {
            tcsetattr(STDIN_FILENO, TCSANOW, &original)
            write("\u{1b}[?25h\u{1b}[?1049l")
        }

        while true {
            let deck = demo ? .demo() : try store.read()
            var size = winsize()
            _ = ioctl(STDOUT_FILENO, TIOCGWINSZ, &size)
            let width = size.ws_col == 0 ? 100 : Int(size.ws_col)
            write("\u{1b}[H\u{1b}[2J" + render(deck, color: true, demo: demo, width: width) + "\n\n  [r] Refresh   [q] Quit")
            var pending = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            if poll(&pending, 1, 1000) > 0 {
                var key: UInt8 = 0
                if read(STDIN_FILENO, &key, 1) != 1 || key == 113 || key == 3 || key == 4 { break }
                if key == 114 && !demo {
                    write("\r\u{1b}[2K  Checking subscriptions…")
                    _ = try await store.refresh()
                }
            }
            if !demo, deck.lastRefresh.map({ Date.now.timeIntervalSince($0) >= Double(deck.interval * 60) }) ?? true {
                _ = try await store.refresh(force: false)
            }
        }
    }

    static func write(_ value: String) {
        FileHandle.standardOutput.write(Data(value.utf8))
    }

    static func clean(_ value: String) -> String {
        String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
    }

    static func render(_ deck: Deck, color: Bool, demo: Bool, width: Int = 100) -> String {
        func styled(_ value: String, _ code: String) -> String { color ? "\u{1b}[\(code)m\(value)\u{1b}[0m" : value }
        func cell(_ value: String, _ size: Int) -> String {
            let text = String(clean(value).prefix(size))
            return text + String(repeating: " ", count: max(0, size - text.count))
        }
        let host = clean(Host.current().localizedName ?? "This Mac")
        var lines = ["  " + styled("TURNSPAN", "1;38;5;121") + "  /  " + (demo ? "Demo data" : host), ""]
        lines.append("  " + styled("SUBSCRIPTION HEADROOM", "1;38;5;121"))
        if width >= 76 {
            lines.append("  " + cell("Account", 22) + cell("Quota window", 19) + cell("Used", 19) + cell("Reset", 10) + "pp/h")
        }
        for account in deck.accounts where account.enabled {
            let last = deck.latest(account.id)
            if let last {
                for quota in last.quotas {
                    let filled = Int(quota.used.rounded(.down)) / 10
                    let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: 10 - filled)
                    let rate = deck.burn(account.id, quota: quota).map { String(format: "%+.1f", $0) } ?? "—"
                    if width >= 76 {
                        lines.append("  " + cell(account.name, 22) + cell(quota.label, 19)
                                     + styled(cell("\(bar) \(Int(quota.used))%", 19), quota.used >= Double(account.ceiling) ? "33" : "36")
                                     + cell(countdown(quota.resets), 10) + rate)
                    } else {
                        lines.append("  \(clean(account.name)) · \(clean(quota.label))  \(Int(quota.used))% · \(countdown(quota.resets))")
                    }
                }
                if Date.now.timeIntervalSince(last.date) > Double(deck.interval * 120 + 300) {
                    lines.append("    Reading stale")
                }
            } else {
                lines.append("  " + cell(account.name, 22) + "Awaiting usage")
            }
            if deck.detectedPlans?[account.id] != nil || !account.plan.isEmpty {
                lines.append("    Plan · " + clean(deck.subscriptionLabel(for: account)))
            }
            if let error = deck.errors[account.id] {
                lines.append("    " + styled(String(clean(error).prefix(max(20, width - 4))), "33"))
            }
        }
        lines += ["", "  " + styled("NEXT ASSIGNMENTS", "1;38;5;121")]
        for role in Role.allCases {
            if let route = deck.assignment(role) {
                let text = cell(role.rawValue, 22) + cell(route.account.name, 22) + clean(route.reason)
                lines.append("  " + String(text.prefix(max(20, width - 2))))
            } else {
                lines.append("  " + cell(role.rawValue, 22) + "Waiting for usable quota")
            }
        }
        if let updated = deck.lastRefresh {
            lines += ["", "  Checked \(updated.formatted(date: .abbreviated, time: .shortened)) · every \(deck.interval)m"]
        }
        return lines.joined(separator: "\n")
    }
}
