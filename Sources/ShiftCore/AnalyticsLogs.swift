import Foundation

struct AnalyticsLogs {
    struct Measurement {
        var days: [Date: WorkVolume] = [:]
        var activeSessions = 0
        var filesMeasured = 0
        var filesTruncated = 0
        var filesPending = 0
        var filesDeferred = 0
    }

    private struct Sample: Codable {
        let modified: Date
        let size: UInt64
        let short: Bool
        let days: [Date: WorkVolume]
    }

    private struct Cache: Codable {
        let version: Int
        var timeZone: String
        var files: [String: Sample]
    }

    private struct Log {
        let url: URL
        let modified: Date
        let size: UInt64
        var worker: Bool { url.pathComponents.contains("subagents") }
    }

    let store: Store
    let home: URL
    let start: Date
    let now: Date
    let calendar: Calendar

    func measure(_ accounts: [Account]) -> [String: Measurement] {
        let location = store.directory.appending(path: "analytics-v1.json")
        let old = (try? Data(contentsOf: location)).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
        let zone = calendar.timeZone.identifier
        var cache = old.flatMap { $0.timeZone == zone && $0.version == 4 ? $0 : nil }
            ?? Cache(version: 4, timeZone: zone, files: [:])
        cache.files = cache.files.filter { $0.value.modified >= now.addingTimeInterval(-95 * 86_400) }
        let claudeOwners = claudeDesktopOwners(accounts)
        var results: [String: Measurement] = [:]
        for account in accounts {
            var measurement = Measurement()
            let files = candidates(account, desktopOwners: claudeOwners)
            var budget = 128 * 1024 * 1024
            for file in files {
                let key = "\(account.id):\(file.url.path)"
                let sample: Sample
                if let saved = cache.files[key], saved.modified == file.modified, saved.size == file.size {
                    sample = saved
                } else {
                    let limit = min(file.size, 128 * 1024 * 1024)
                    guard budget >= limit else { measurement.filesDeferred += 1; continue }
                    budget -= Int(limit)
                    do {
                        sample = try sampleLog(file, provider: account.provider, bytes: limit)
                        cache.files[key] = sample
                    } catch {
                        measurement.filesPending += 1
                        continue
                    }
                }
                let relevant = sample.days.filter { $0.key >= start && $0.key <= now }
                measurement.filesMeasured += 1
                if sample.short { measurement.filesTruncated += 1 }
                if !file.worker && !relevant.isEmpty { measurement.activeSessions += 1 }
                for (day, work) in relevant { measurement.days[day, default: WorkVolume()].add(work) }
            }
            results[account.id] = measurement
        }
        if !cache.files.isEmpty, let data = try? JSONEncoder().encode(cache) {
            try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true,
                                                       attributes: [.posixPermissions: 0o700])
            try? data.write(to: location, options: .atomic)
        }
        return results
    }

    private func candidates(_ account: Account, desktopOwners: [String: Set<String>]) -> [Log] {
        let roots: [URL]
        switch account.provider {
        case .codex:
            let base = URL(fileURLWithPath: AccountProfiles.profileKey(account, home: home) ?? home.appending(path: ".codex").path)
            roots = [base.appending(path: "sessions"), base.appending(path: "archived_sessions")]
        case .claude:
            let common = home.appending(path: ".claude/projects")
            let profile = account.configDirectory.isEmpty
                ? common
                : URL(fileURLWithPath: (account.configDirectory as NSString).expandingTildeInPath).appending(path: "projects")
            roots = profile == common ? [common] : [profile, common]
        case .antigravity:
            roots = ["antigravity", "antigravity-cli"].map { home.appending(path: ".gemini/\($0)/brain") }
        case .muse:
            let base = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
                ?? home.appending(path: ".local/share")
            roots = [base.appending(path: "muse/sessions")]
        case .grok: return []
        }

        let properties: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        var files: [Log] = []
        var seen: Set<String> = []
        for (index, root) in roots.enumerated() {
            let entries: AnySequence<URL>
            if account.provider == .antigravity {
                let projects = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                             options: [.skipsHiddenFiles])) ?? []
                entries = AnySequence(projects.lazy.flatMap { project in
                    ["transcript_full.jsonl", "transcript.jsonl"].map {
                        project.appending(path: ".system_generated/logs/\($0)")
                    }
                })
            } else {
                guard let scan = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(properties),
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                entries = AnySequence(scan.lazy.compactMap { $0 as? URL })
            }
            for url in entries where url.pathExtension == "jsonl" {
                switch account.provider {
                case .claude:
                    guard scanClaudeLog(url, root: root) else { continue }
                    let parts = url.pathComponents
                    let id = parts.contains("subagents") ? url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                        : url.deletingPathExtension().lastPathComponent
                    if let owners = desktopOwners[id] {
                        if owners != [account.id] { continue }
                    } else if index > 0 { continue }
                case .antigravity:
                    guard url.pathComponents.suffix(3).dropLast().elementsEqual([".system_generated", "logs"]),
                          ["transcript_full.jsonl", "transcript.jsonl"].contains(url.lastPathComponent) else { continue }
                    if url.lastPathComponent == "transcript.jsonl",
                       FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appending(path: "transcript_full.jsonl").path) {
                        continue
                    }
                case .muse:
                    if url.lastPathComponent != "session.jsonl" { continue }
                default: break
                }
                guard let value = try? url.resourceValues(forKeys: properties), value.isRegularFile == true,
                      let date = value.contentModificationDate, date >= start,
                      let size = value.fileSize, size > 0,
                      seen.insert(url.resolvingSymlinksInPath().path).inserted else { continue }
                files.append(Log(url: url, modified: date, size: UInt64(size)))
            }
        }
        var sessions: Set<String> = []
        return files.sorted {
            if $0.worker != $1.worker { return !$0.worker }
            if $0.modified == $1.modified { return $0.url.path < $1.url.path }
            return $0.modified > $1.modified
        }.filter { file in
            let identifier: String
            switch account.provider {
            case .codex: identifier = String(file.url.deletingPathExtension().lastPathComponent.suffix(36))
            case .antigravity:
                identifier = file.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            default: return true
            }
            return sessions.insert(identifier).inserted
        }
    }

    private func scanClaudeLog(_ url: URL, root: URL) -> Bool {
        let relative = Array(url.pathComponents.dropFirst(root.pathComponents.count))
        if relative.count == 2 { return UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil }
        return relative.count == 4 && relative[2] == "subagents" && relative[3].hasPrefix("agent-")
    }

    private func claudeDesktopOwners(_ accounts: [Account]) -> [String: Set<String>] {
        var owners: [String: Set<String>] = [:]
        for account in accounts where account.provider == .claude {
            guard let index = Sessions.claudeIndex(account, home: home), let files = FileManager.default.enumerator(at: index, includingPropertiesForKeys: [.fileSizeKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in files where files.level == 3 && url.lastPathComponent.hasPrefix("local_") {
                guard url.pathExtension == "json",
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000,
                      let data = try? Data(contentsOf: url), let row = (try? JSONSerialization.jsonObject(with: data)) as? Usage.Object,
                      let id = row["cliSessionId"] as? String else { continue }
                owners[id, default: []].insert(account.id)
            }
        }
        return owners
    }

    private func sampleLog(_ file: Log, provider: Provider, bytes: UInt64) throws -> Sample {
        let offset = file.size - bytes
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let parser = AnalyticsLogParser(provider: provider, calendar: calendar, tailOnly: offset > 0, worker: file.worker)
        var buffer = Data()
        var remaining = bytes
        var skipFirst = offset > 0
        let markers = AnalyticsLogParser.markers(provider)
        while remaining > 0, let chunk = try handle.read(upToCount: Int(min(remaining, 256 * 1024))), !chunk.isEmpty {
            remaining -= UInt64(chunk.count)
            buffer.append(chunk)
            let lines = buffer.split(separator: 10, omittingEmptySubsequences: false)
            for line in lines.dropLast() {
                if skipFirst { skipFirst = false; continue }
                if markers.contains(where: { line.range(of: $0) != nil }) { parser.accept(line) }
            }
            buffer = lines.last.map(Data.init(_:)) ?? Data()
        }
        // A growing log may end with a partial record. A complete final record is safe to decode.
        if !skipFirst, markers.contains(where: { buffer.range(of: $0) != nil }) { parser.accept(buffer) }
        return Sample(modified: file.modified, size: file.size, short: offset > 0, days: parser.finish())
    }
}

final class AnalyticsLogParser {
    typealias Object = Usage.Object
    private let provider: Provider
    private let calendar: Calendar
    private let tailOnly: Bool
    private let worker: Bool
    private let fractional = ISO8601DateFormatter()
    private let ordinary = ISO8601DateFormatter()
    private var days: [Date: WorkVolume] = [:]
    private var tokenFallback: [Date: TokenVolume] = [:]
    private var baseline: TokenVolume?
    private var directTokens = false
    private var seen: Set<String> = []
    private var messages: [String: (day: Date, tokens: TokenVolume)] = [:]
    private var commands: [String: String] = [:]
    private var agyCall: (name: String, command: String, index: Int)?
    private var agyTurnOpen = false
    private var agyFinal: Date?
    private var echoOnly = false

    init(provider: Provider, calendar: Calendar, tailOnly: Bool, worker: Bool = false) {
        self.provider = provider
        self.calendar = calendar
        self.tailOnly = tailOnly
        self.worker = worker
        fractional.formatOptions.insert(.withFractionalSeconds)
    }

    static func markers(_ provider: Provider) -> [Data] {
        let types: [String]
        switch provider {
        case .codex: types = ["token_usage_record", "token_count", "task_complete", "FileChange", "CommandExecution"]
        case .claude: types = ["\"assistant\"", "toolUseResult", "tool_result"]
        case .antigravity: types = ["PLANNER_RESPONSE", "GENERIC", "USER_INPUT"]
        case .muse: types = ["model_completed", "tool_output_ref", "\"terminal\"", "runtime.session.metadata"]
        case .grok: types = []
        }
        return types.map { Data($0.utf8) }
    }

    func accept(_ data: Data) {
        guard let row = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              let date = date(row["timestamp"] ?? row["recorded_at"] ?? row["created_at"]) else { return }
        let day = calendar.startOfDay(for: date)
        switch provider {
        case .codex: codex(row, day)
        case .claude: claude(row, day)
        case .antigravity: antigravity(row, day)
        case .muse: muse(row, day)
        case .grok: break
        }
    }

    func finish() -> [Date: WorkVolume] {
        if provider == .muse && echoOnly && !directTokens { return [:] }
        if !directTokens { for (day, value) in tokenFallback { days[day, default: WorkVolume()].addTokens(value) } }
        for (_, value) in messages { days[value.day, default: WorkVolume()].addTokens(value.tokens) }
        if let agyFinal { days[agyFinal, default: WorkVolume()].completedTurns += 1 }
        if !worker {
            for day in days.keys { days[day]?.activeSessions = 1 }
        }
        return days
    }

    private func date(_ raw: Any?) -> Date? {
        if let value = raw as? Double {
            let seconds = value > 100_000_000_000_000 ? value / 1_000_000 : value > 100_000_000_000 ? value / 1_000 : value
            return Date(timeIntervalSince1970: seconds)
        }
        guard let value = raw as? String else { return nil }
        return fractional.date(from: value) ?? ordinary.date(from: value) ?? Sessions.isoDate(value)
    }

    private func count(_ value: Any?) -> Int {
        guard let value = value as? Int, (0...1_000_000_000).contains(value) else { return 0 }
        return value
    }

    private func once(_ id: String?) -> Bool { id.map { seen.insert($0).inserted } ?? true }

    private func codex(_ row: Object, _ day: Date) {
        guard let payload = row["payload"] as? Object else { return }
        if row["type"] as? String == "token_usage_record", let usage = payload["usage"] as? Object,
           once((payload["response_id"] as? String).map { "response:" + $0 }) {
            directTokens = true
            let tokens = codexTokens(usage)
            if tokens.total > 0 { days[day, default: WorkVolume()].addTokens(tokens) }
        }
        switch payload["type"] as? String {
        case "token_count":
            guard !directTokens, let info = payload["info"] as? Object,
                  let usage = info["total_token_usage"] as? Object else { return }
            let next = codexTokens(usage)
            defer { baseline = next }
            let previous = baseline ?? TokenVolume()
            guard (baseline != nil || !tailOnly), next.total > previous.total,
                  next.input >= previous.input, next.output >= previous.output else { return }
            tokenFallback[day, default: TokenVolume()].add(.init(input: next.input - previous.input,
                cachedInput: max(0, next.cachedInput - previous.cachedInput), output: next.output - previous.output))
        case "task_complete":
            guard payload["error"] == nil || payload["error"] is NSNull else { return }
            if once((payload["turn_id"] as? String).map { "turn:" + $0 }) { days[day, default: WorkVolume()].completedTurns += 1 }
        case "item_completed":
            guard let item = payload["item"] as? Object,
                  (item["status"] as? String)?.lowercased() == "completed",
                  once((item["id"] as? String).map { "item:" + $0 }) else { return }
            switch (item["type"] as? String)?.lowercased() {
            case "filechange", "file_change":
                let map = (item["changes"] as? [String: Object])?.values.map { $0 }
                let changes = map ?? (item["changes"] as? [Object]) ?? []
                guard !changes.isEmpty else { return }
                days[day, default: WorkVolume()].edits += 1
                for change in changes {
                    if let diff = (change["unified_diff"] ?? change["diff"]) as? String, let lines = Self.patch(diff) {
                        days[day, default: WorkVolume()].addLines(lines)
                    } else if let content = change["content"] as? String {
                        if change["type"] as? String == "add" {
                            days[day, default: WorkVolume()].addLines(.init(added: Self.lineCount(content)))
                        } else if change["type"] as? String == "delete" {
                            days[day, default: WorkVolume()].addLines(.init(removed: Self.lineCount(content)))
                        }
                    }
                }
            case "commandexecution", "command_execution":
                if item["exit_code"] as? Int == 0, let command = Self.command(item["command"]) {
                    commandResult(command, output: item["aggregated_output"] as? String, day: day)
                }
            default: break
            }
        default: break
        }
    }

    private func codexTokens(_ usage: Object) -> TokenVolume {
        TokenVolume(input: count(usage["input_tokens"]), cachedInput: count(usage["cached_input_tokens"]),
                    output: count(usage["output_tokens"]))
    }

    private func claude(_ row: Object, _ day: Date) {
        guard let message = row["message"] as? Object else { return }
        if row["type"] as? String == "assistant" {
            let identifier = (row["requestId"] as? String ?? "") + "/" + (message["id"] as? String ?? row["uuid"] as? String ?? "")
            if let usage = message["usage"] as? Object, identifier != "/", message["model"] as? String != "<synthetic>" {
                let cached = count(usage["cache_read_input_tokens"])
                let tokens = TokenVolume(input: count(usage["input_tokens"]) + count(usage["cache_creation_input_tokens"]) + cached,
                                         cachedInput: cached, output: count(usage["output_tokens"]))
                if tokens.total > 0 && (messages[identifier]?.tokens.total ?? 0) <= tokens.total {
                    messages[identifier] = (day, tokens)
                }
            }
            if !worker, message["stop_reason"] as? String == "end_turn",
               once(identifier == "/" ? nil : "turn:" + identifier) {
                days[day, default: WorkVolume()].completedTurns += 1
            }
            for part in message["content"] as? [Object] ?? [] where part["type"] as? String == "tool_use" {
                if let id = part["id"] as? String, part["name"] as? String == "Bash",
                   let args = part["input"] as? Object, let command = args["command"] as? String { commands[id] = command }
            }
        } else if row["type"] as? String == "user" {
            let result = row["toolUseResult"] as? Object
            let interrupted = result?["interrupted"] as? Bool == true || result?["isAsync"] as? Bool == true
            let git = result?["gitOperation"] as? Object
            let recordedCommit = (git?["commit"] as? Object)?["sha"] as? String
            for part in message["content"] as? [Object] ?? [] where part["type"] as? String == "tool_result" {
                guard let id = part["tool_use_id"] as? String, once("result:" + id) else { continue }
                let command = commands.removeValue(forKey: id)
                guard part["is_error"] as? Bool != true, !interrupted else { continue }
                // Claude Desktop can record a confirmed commit without retaining its matching Bash call.
                if let recordedCommit { creditCommit(recordedCommit, day: day) }
                if let command {
                    let content = (part["content"] as? [Object])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    let output = (result?["stdout"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? part["content"] as? String ?? content
                    commandResult(command, output: output, day: day, countCommits: recordedCommit == nil)
                }
            }
            guard let result, let id = row["uuid"] as? String, once("edit:" + id),
                  result["interrupted"] as? Bool != true else { return }
            let bashDiff = result["bashEditDiff"] as? Object
            let bash = bashDiff?["shared"] as? Bool == true ? [] : bashDiff?["changedLines"] as? [Object] ?? []
            let patch = result["structuredPatch"] as? [Object] ?? []
            if !bash.isEmpty {
                var lines = LineVolume()
                for file in bash { lines.add(.init(added: count(file["added"]), removed: count(file["removed"]))) }
                days[day, default: WorkVolume()].edits += 1
                days[day, default: WorkVolume()].addLines(lines)
            } else if !patch.isEmpty {
                let lines = patch.flatMap { $0["lines"] as? [String] ?? [] }
                days[day, default: WorkVolume()].edits += 1
                days[day, default: WorkVolume()].addLines(.init(added: lines.filter { $0.hasPrefix("+") }.count,
                                                               removed: lines.filter { $0.hasPrefix("-") }.count))
            } else if result["type"] as? String == "create", let content = result["content"] as? String {
                days[day, default: WorkVolume()].edits += 1
                days[day, default: WorkVolume()].addLines(.init(added: Self.lineCount(content)))
            }
        }
    }

    private func antigravity(_ row: Object, _ day: Date) {
        switch row["type"] as? String {
        case "USER_INPUT":
            if let final = agyFinal { days[final, default: WorkVolume()].completedTurns += 1 }
            agyFinal = nil
            agyCall = nil
            agyTurnOpen = true
        case "PLANNER_RESPONSE":
            if row["input_tokens"] != nil || row["output_tokens"] != nil {
                let cached = count(row["cache_read_tokens"])
                let tokens = TokenVolume(input: count(row["input_tokens"]) + cached, cachedInput: cached,
                                         output: count(row["output_tokens"]))
                if tokens.total > 0 { days[day, default: WorkVolume()].addTokens(tokens) }
            }
            let calls = row["tool_calls"] as? [Object] ?? []
            agyCall = nil
            if calls.count == 1, let call = calls.first, let name = call["name"] as? String,
               let index = row["step_index"] as? Int {
                agyCall = (name, (call["args"] as? Object)?["CommandLine"] as? String ?? "", index)
            }
            let finalText = (row["content"] as? String)?.isEmpty == false
            agyFinal = agyTurnOpen && calls.isEmpty && finalText && row["status"] as? String == "DONE" ? day : nil
        case "GENERIC":
            guard let call = agyCall else { return }
            agyCall = nil
            guard row["step_index"] as? Int == call.index + 1, row["status"] as? String == "DONE",
                  row["source"] as? String == "MODEL" else { return }
            if ["edit_file", "write_file"].contains(call.name) {
                days[day, default: WorkVolume()].edits += 1
                if let content = row["content"] as? String, let lines = Self.patch(content) {
                    days[day, default: WorkVolume()].addLines(lines)
                }
            }
            if call.name == "run_command", row["exit_code"] as? Int == 0 {
                commandResult(call.command, output: row["content"] as? String, day: day)
            }
        default: break
        }
    }

    private func muse(_ row: Object, _ day: Date) {
        guard let payload = row["payload"] as? Object else { return }
        if row["payload_type"] as? String == "runtime.session.metadata" {
            let metadata = (payload["event"] ?? payload["record"]) as? Object ?? payload
            if metadata["provider_id"] as? String == "echo" { echoOnly = true }
        }
        guard let event = payload["event"] as? Object, let kind = event["kind"] as? String else { return }
        if payload["kind"] as? String == "run" {
            if kind == "model_completed", let usage = event["usage"] as? Object,
               once(payload["source_run_record_id"] as? String ?? row["id"] as? String) {
                if event["model"] as? String == "echo" { echoOnly = true; return }
                let cached = count(usage["cache_read_tokens"] ?? usage["cached_input_tokens"] ?? usage["cached_tokens"])
                let tokens = TokenVolume(input: count(usage["input_tokens"]), cachedInput: cached,
                                         output: count(usage["output_tokens"]))
                if tokens.total > 0 { directTokens = true; days[day, default: WorkVolume()].addTokens(tokens) }
            }
            if kind == "terminal", event["terminal"] as? String == "completed",
               once((payload["run_id"] as? String).map { "run:" + $0 }) {
                days[day, default: WorkVolume()].completedTurns += 1
            }
        }
        if kind == "tool_output_ref", let ref = event["output_ref"] as? Object,
           let patch = ref["patch_summary"] as? Object, once((ref["id"] as? String).map { "patch:" + $0 }) {
            days[day, default: WorkVolume()].edits += 1
            days[day, default: WorkVolume()].addLines(.init(added: count(patch["added"]), removed: count(patch["removed"])))
        }
    }

    private static func command(_ value: Any?) -> String? {
        guard let arguments = value as? [String], let executable = arguments.first else { return value as? String }
        if ["sh", "bash", "zsh"].contains(URL(fileURLWithPath: executable).lastPathComponent), arguments.count == 3,
           ["-c", "-lc", "-cl"].contains(arguments[1]) {
            return arguments[2]
        }
        return arguments.joined(separator: " ")
    }

    private func creditCommit(_ sha: String, day: Date) {
        let hash = sha.lowercased()
        guard hash.wholeMatch(of: #/[0-9a-f]{7,64}/#) != nil, once("commit:" + hash) else { return }
        days[day, default: WorkVolume()].commits += 1
    }

    private func commandResult(_ shell: String, output: String?, day: Date, countCommits: Bool = true) {
        var command = shell.trimmingCharacters(in: .whitespacesAndNewlines)
        if let shell = command.range(of: #"^(/bin/)?(ba|z)?sh -[l]?c ["']"#, options: .regularExpression),
           command.last == "\"" || command.last == "'" {
            command = String(command[shell.upperBound...].dropLast())
        }
        let git = #"(?m)(^|[;|(&\n])\s*(?:command\s+)?git\s+(?:(?:-C|--git-dir|--work-tree|-c)\s+(?:"[^"]+"|'[^']+'|\S+)\s+)*commit(?:\s|$)"#
        if countCommits, command.range(of: git, options: .regularExpression) != nil, let output {
            let headers = output.matches(of: #/(?m)^[ \t]*\[[^\]\n]+[ \t]([0-9a-fA-F]{7,64})\]/#)
            for header in headers { creditCommit(String(header.1), day: day) }
        }

        // A runner summary can confirm a passing check inside a script or compound command.
        let passingSummary = #"(?m)^(?:\s*Test Files\s+[1-9]\d*\s+passed\b|Test Suite .+ passed at\b|=+ [1-9]\d* passed[, =]|# pass [1-9]\d*\r?$)"#
        if let output, output.range(of: passingSummary, options: .regularExpression) != nil {
            days[day, default: WorkVolume()].checksPassed += 1
            return
        }

        let chain = command.components(separatedBy: "&&").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let final = chain.last, chain.dropLast().allSatisfy({ $0.hasPrefix("cd ") }),
              !chain.contains(where: { $0.contains(where: { ";&|\n".contains($0) }) }) else { return }
        let check = #"^(swift\s+(test|build)|xcodebuild\b.*\b(test|build)|npm\s+test|npm\s+run\s+(test|lint|check|build)|pnpm\s+(test|lint|check|build)|yarn\s+(test|lint|check|build)|bun\s+test|pytest|python[3]?\s+-m\s+pytest|cargo\s+(test|check|build)|go\s+(test|build)|ruff\s+check|eslint|tsc\s+--noEmit|dotnet\s+test)(\s|$)"#
        if final.range(of: check, options: .regularExpression) != nil {
            days[day, default: WorkVolume()].checksPassed += 1
        }
    }

    static func lineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return text.filter { $0 == "\n" }.count + (text.last == "\n" ? 0 : 1)
    }

    static func patch(_ diff: String) -> LineVolume? {
        var inHunk = false
        var found = false
        var lines = LineVolume()
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") { inHunk = false }
            if line.hasPrefix("@@ ") { inHunk = true; found = true; continue }
            if !inHunk { continue }
            if line.hasPrefix("+") { lines.added += 1 }
            else if line.hasPrefix("-") { lines.removed += 1 }
        }
        return found ? lines : nil
    }
}
