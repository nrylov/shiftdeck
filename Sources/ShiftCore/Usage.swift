import Darwin
import Foundation

public enum Commands {
    public static func binary(_ account: Account) throws -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let searchPath = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let paths = searchPath.filter { $0.hasPrefix("/") } + [
            "\(home)/.local/bin", "\(home)/bin", "\(home)/.grok/bin",
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"
        ]
        let candidates = account.binary.isEmpty
            ? paths.map { "\($0)/\(account.provider.executable)" }
            : [(account.binary as NSString).expandingTildeInPath]
        guard let path = candidates.first(where: { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw DeckError("Install \(account.provider.executable) or set its path in Accounts.")
        }
        return path
    }

    public static func profile(_ account: Account) -> String? {
        guard account.provider.profileVariable != nil, !account.configDirectory.isEmpty else { return nil }
        return AccountProfiles.expand(account.configDirectory)
    }

    public static func environment(_ account: Account) -> [String: String] {
        var values = ProcessInfo.processInfo.environment
        for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN",
                    "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
                    "CLAUDE_CODE_USE_FOUNDRY", "GOOGLE_API_KEY", "GEMINI_API_KEY", "META_API_KEY",
                    "XAI_API_KEY", "GROK_API_KEY"] {
            values[key] = nil
        }
        values["CLAUDE_CONFIG_DIR"] = nil
        if let variable = account.provider.profileVariable, let profile = profile(account) { values[variable] = profile }
        values["LC_ALL"] = "en_US.UTF-8"
        values["NO_COLOR"] = "1"
        return values
    }

    static func rpc(_ account: Account, arguments: [String], method: String,
                    params: [String: Any], timeout: Double = 12) throws -> [String: Any] {
        let requests: [[String: Any]] = [
            ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "turnspan", "version": "0.12.1"]]],
            ["method": "initialized"],
            ["id": 2, "method": method, "params": params]
        ].map { request in
            var request = request
            if account.provider == .muse { request["jsonrpc"] = "2.0" }
            return request
        }
        let input = try requests.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            .joined(separator: "\n") + "\n"
        let output = try run(try binary(account), arguments, account: account, input: input, timeout: timeout) {
            $0.split(whereSeparator: \.isNewline).contains { Usage.json(String($0))?["id"] as? Int == 2 }
        }
        guard let reply = output.split(whereSeparator: \.isNewline).compactMap({ Usage.json(String($0)) })
            .first(where: { $0["id"] as? Int == 2 }), let result = reply["result"] as? [String: Any] else {
            throw DeckError("\(account.provider.name) didn’t return \(method) for this session.")
        }
        return result
    }

    static func run(_ binary: String, _ arguments: [String], account: Account, input: String = "",
                    directory: URL? = nil, timeout: Double = 25, acceptOutputOnError: Bool = false,
                    finished: ((String) -> Bool)? = nil) throws -> String {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let outputFile = scratch.appending(path: "stdout")
        let inputFile = scratch.appending(path: "stdin")
        try Data().write(to: outputFile)
        try Data(input.utf8).write(to: inputFile)
        let output = try FileHandle(forWritingTo: outputFile)
        let stdin = try FileHandle(forReadingFrom: inputFile)
        defer { try? output.close(); try? stdin.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.currentDirectoryURL = directory ?? scratch
        process.environment = environment(account)
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let requestPipe = finished == nil ? nil : Pipe()
        process.standardInput = requestPipe.map { $0 as Any } ?? stdin
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if let requestPipe, let finished {
            defer {
                try? requestPipe.fileHandleForWriting.close()
                if process.isRunning {
                    process.terminate()
                    if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
                }
            }
            try requestPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            repeat {
                let value = String(decoding: try Data(contentsOf: outputFile), as: UTF8.self)
                if finished(value) || !process.isRunning { return value }
                Thread.sleep(forTimeInterval: 0.05)
            } while ProcessInfo.processInfo.systemUptime < deadline
            throw DeckError("\(account.provider.name) took too long to respond.")
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw DeckError("\(account.provider.name) took too long to respond.")
        }
        let value = String(decoding: try Data(contentsOf: outputFile), as: UTF8.self)
        if process.terminationStatus != 0 && !(acceptOutputOnError && !value.isEmpty) {
            throw DeckError("Check subscription sign-in and the usage command for \(account.provider.name).")
        }
        return value
    }
}

public enum Usage {
    public static func read(_ account: Account) throws -> Reading {
        let cli = try Commands.binary(account)
        if let profile = Commands.profile(account),
           !FileManager.default.fileExists(atPath: profile) {
            throw DeckError("Sign in to this \(account.provider.name) profile from Accounts.")
        }
        let output: String
        let quotas: [Quota]
        switch account.provider {
        case .codex:
            let request = """
            {"id":1,"method":"initialize","params":{"clientInfo":{"name":"turnspan","version":"0.12.1"}}}
            {"method":"initialized"}
            {"id":2,"method":"account/rateLimits/read"}
            """
            output = try Commands.run(cli, ["app-server", "--listen", "stdio://"], account: account, input: request + "\n") { value in
                value.split(whereSeparator: \.isNewline).contains { json(String($0))?["id"] as? Int == 2 }
            }
            quotas = codex(output)
        case .claude:
            try requireVersion([2, 1, 329], command: cli, account: account)
            output = try Commands.run(cli, ["-p", "--no-session-persistence", "/usage"], account: account)
            quotas = claude(output)
        case .muse, .grok, .antigravity:
            if account.provider == .antigravity {
                try requireVersion([1, 5, 22], command: cli, account: account)
            }
            output = try Commands.run(cli, ["usage", "--json"], account: account, acceptOutputOnError: true)
            guard let root = json(output) else { throw DeckError("The CLI did not return usage JSON.") }
            switch account.provider {
            case .muse:
                guard let allowance = root["allowance"] as? Object else {
                    throw DeckError("Muse returned no subscription allowance.")
                }
                quotas = [("window", "Short window"), ("weekly", "Weekly")].compactMap {
                    field, label in (allowance[field] as? Object).flatMap { quota($0, label: label) }
                }
            case .grok:
                let plan = root["config"] as? Object ?? root
                quotas = quota(plan, label: "Plan allowance").map { [$0] } ?? []
            default:
                quotas = antigravity(root)
            }
        }
        guard !quotas.isEmpty else {
            throw DeckError("No subscription percentage available. Enter a manual reading if needed.")
        }
        return Reading(source: "Live · \(account.provider.executable)", quotas: quotas)
    }

    private static func requireVersion(_ minimum: [Int], command: String, account: Account) throws {
        let version = try Commands.run(command, ["--version"], account: account, timeout: 5)
        let token = version.split(whereSeparator: \.isWhitespace).first ?? ""
        let parts = token.drop(while: { $0 == "v" }).split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3, !numbers.lexicographicallyPrecedes(minimum) else {
            let required = minimum.map(String.init).joined(separator: ".")
            throw DeckError("Update \(account.provider.name) to \(required) or newer for automatic usage.")
        }
    }

    typealias Object = [String: Any]

    static func json(_ text: String) -> Object? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object
    }

    static func codex(_ output: String) -> [Quota] {
        let response = output.split(whereSeparator: \.isNewline).compactMap { json(String($0)) }
            .first { $0["id"] as? Int == 2 }
        guard let result = response?["result"] as? Object else { return [] }
        if result["ordinaryUsageAllowed"] as? Bool == false {
            return [Quota("Subscription restricted", used: 100)]
        }
        guard let limits = result["rateLimits"] as? Object else { return [] }
        return ["primary", "secondary"].compactMap { field in
            guard let value = limits[field] as? Object else { return nil }
            let minutes = value["windowDurationMins"] as? Int
            let label = switch minutes {
            case 10080: "Weekly"
            case 300: "5-hour"
            case let n?: "\(n)m · \(field)"
            case nil: field.capitalized
            }
            return quota(value, label: label)
        }
    }

    static func claude(_ output: String, now: Date = .now) -> [Quota] {
        let regex = #/(?m)^(Current (?:week|session|day|month)[^:\n]*):\s*(\d+(?:\.\d+)?)% used(?:[^\n]*?resets ([^\n]+))?/#
        return output.matches(of: regex).compactMap { match in
            guard let used = Double(match.output.2) else { return nil }
            let label = String(match.output.1).replacingOccurrences(of: "Current ", with: "").capitalized
            return Quota(label, used: used, resets: match.output.3.flatMap { claudeDate(String($0), now: now) })
        }
    }

    static func claudeDate(_ text: String, now: Date) -> Date? {
        let parts = text.split(separator: "(", maxSplits: 1)
        let dateText = parts[0].trimmingCharacters(in: .whitespaces)
        let zone = parts.count == 2 ? TimeZone(identifier: String(parts[1].dropLast())) : nil
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.defaultDate = calendar.startOfDay(for: now)
        for format in ["MMM d 'at' ha", "MMM d 'at' h:mma", "MMM d 'at' h a", "MMM d 'at' h:mm a",
                       "ha", "h:mma", "h a", "h:mm a"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: dateText) {
                guard date < now.addingTimeInterval(-60) else { return date }
                return calendar.date(byAdding: format.hasPrefix("MMM") ? .year : .day, value: 1, to: date)
            }
        }
        return nil
    }

    static func antigravity(_ root: Object) -> [Quota] {
        var readings: [Quota] = []
        func visit(_ value: Any, _ context: [String]) {
            if let rows = value as? [Object] {
                for row in rows { visit(row, context) }
            } else if let row = value as? Object {
                let fields = ["modelGroup", "group", "groupName", "model", "modelName", "limitName", "limit", "name", "label"]
                guard row["enabled"] as? Bool != false, row["disabled"] as? Bool != true else { return }
                var names = fields.compactMap { row[$0] as? String }
                if names.isEmpty, let window = row["window"] as? String { names.append(window) }
                let path = context + names
                if let reading = quota(row, label: path.isEmpty ? "Model quota" : path.joined(separator: " · ")) {
                    readings.append(reading)
                } else {
                    for key in row.keys.sorted() {
                        guard let nested = row[key], nested is Object || nested is [Object] else { continue }
                        let wrappers = ["command", "data", "groups", "buckets", "limits", "quotas", "models", "usage", "result", "rows", "modelQuotas"]
                        visit(nested, path + (wrappers.contains(key) ? [] : [key]))
                    }
                }
            }
        }
        if let command = root["command"] as? Object, let data = command["data"] as? Object {
            visit(data, [])
        } else {
            visit(root, [])
        }
        var counts: [String: Int] = [:]
        return readings.map { reading in
            let index = counts[reading.label, default: 0]
            counts[reading.label] = index + 1
            return index == 0 ? reading : Quota("\(reading.label) · \(index + 1)", used: reading.used, resets: reading.resets)
        }
    }

    static func quota(_ row: Object, label: String) -> Quota? {
        func number(_ keys: [String]) -> Double? {
            for key in keys {
                if let value = row[key] as? Double { return value }
                if let value = row[key] as? Int { return Double(value) }
                if let value = row[key] as? String, let parsed = Double(value.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) {
                    return parsed
                }
            }
            return nil
        }
        var used = number(["usedPercent", "usedPercentage", "used_percentage", "creditUsagePercent", "usagePercent"])
        if used == nil, let left = number(["remainingPercent", "remainingPercentage", "percentRemaining", "percentageRemaining"]) { used = 100 - left }
        if used == nil, let fraction = number(["remainingFraction", "remaining_fraction"]) { used = 100 * (1 - fraction) }
        if used == nil, let remaining = row["remaining"] as? String, remaining.hasSuffix("%"),
           let left = Double(remaining.dropLast().trimmingCharacters(in: .whitespaces)) { used = 100 - left }
        guard let used, used.isFinite, used >= 0 else { return nil }

        let dates = ["resetsAt", "resetsAtMs", "resetTime", "reset_time", "resetAt", "resets_at", "reset", "periodEnd", "billingPeriodEnd"]
        var reset: Date?
        if let stamp = number(dates), stamp.isFinite, stamp > 0 {
            reset = Date(timeIntervalSince1970: stamp > 100_000_000_000 ? stamp / 1000 : stamp)
        } else {
            let timestamp = dates.compactMap { row[$0] as? String }.first
                ?? (row["currentPeriod"] as? Object)?["end"] as? String
            if let timestamp {
                let parser = ISO8601DateFormatter()
                reset = parser.date(from: timestamp)
                if reset == nil {
                    parser.formatOptions.insert(.withFractionalSeconds)
                    reset = parser.date(from: timestamp)
                }
            }
        }
        return Quota(label, used: used, resets: reset)
    }
}
