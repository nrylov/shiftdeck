import Foundation

public struct SessionMessage: Codable, Identifiable, Sendable {
    public let id: String
    public let author: String
    public let text: String
    public let date: Date?
}

public struct SessionWork: Codable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let kind: String
    public let state: String
    public let updated: Date?
}

public struct SessionActivity: Codable, Sendable {
    public var messages: [SessionMessage] = []
    public var work: [SessionWork] = []
    public var status = "Status unavailable"
    public var updated: Date?
    public init() {}
}

public enum SessionReply: Sendable {
    case codex(String)
    case claude(String)
}

public struct ActivityReader: Sendable {
    public let session: Handoff
    public let reply: SessionReply?
    let file: URL?
    let workerDirectory: URL?
    let initialStatus: String?
    let antigravityDB: URL?

    public static func connect(_ session: Handoff, home: URL = .homeDirectory) throws -> Self {
        let account = session.account
        switch account.provider {
        case .claude:
            return try claude(session, home: home)
        case .codex:
            guard let id = identifier(session.sessionID) else { throw DeckError("Add a Codex thread link or UUID.") }
            let result = try Commands.rpc(account, arguments: ["app-server", "--listen", "stdio://"],
                                          method: "thread/read", params: ["threadId": id, "includeTurns": false])
            guard let thread = result["thread"] as? Usage.Object else { throw DeckError("Codex thread unavailable on this Mac.") }
            let file = (thread["path"] as? String).map { URL(fileURLWithPath: $0) }
            let status = (thread["status"] as? Usage.Object)?["type"] as? String
            let reply: SessionReply? = thread["canAcceptDirectInput"] as? Bool == false ? nil : .codex(id)
            return Self(session: session, reply: reply, file: file, workerDirectory: nil,
                        initialStatus: status == "notLoaded" ? nil : stateLabel(status), antigravityDB: nil)
        case .antigravity:
            guard let id = identifier(session.sessionID) else { throw DeckError("A local Antigravity session ID is needed to read activity.") }
            let source = session.desktop ? "antigravity" : "antigravity-cli"
            let logs = home.appending(path: ".gemini/\(source)/brain/\(id)/.system_generated/logs")
            let full = logs.appending(path: "transcript_full.jsonl")
            let file = FileManager.default.fileExists(atPath: full.path) ? full : logs.appending(path: "transcript.jsonl")
            let db = home.appending(path: ".gemini/\(source)/conversation_summaries.db")
            return Self(session: session, reply: nil, file: file, workerDirectory: nil, initialStatus: nil, antigravityDB: db)
        case .muse:
            guard let id = identifier(session.sessionID) else { throw DeckError("A Muse session ID is needed to read activity.") }
            let metadata = try Commands.rpc(account, arguments: ["serve"], method: "session/read",
                                            params: ["sessionId": id, "excludeItems": true])
            let state = metadata["session"] as? Usage.Object ?? [:]
            let path = (state["path"] as? String).map { URL(fileURLWithPath: $0) }
            let file = path.map { $0.lastPathComponent == "session.jsonl" ? $0 : $0.appending(path: "session.jsonl") }
            return Self(session: session, reply: nil, file: file, workerDirectory: nil, initialStatus: "Saved session", antigravityDB: nil)
        case .grok:
            return Self(session: session, reply: nil, file: nil, workerDirectory: nil,
                        initialStatus: "Open the provider terminal to inspect this session.", antigravityDB: nil)
        }
    }

    public func read() throws -> SessionActivity {
        var result = SessionActivity()
        result.status = initialStatus ?? result.status
        guard let file, FileManager.default.fileExists(atPath: file.path) else {
            if result.status == "Status unavailable" { result.status = "No local transcript available." }
            return result
        }
        let rows = try Self.tail(file)
        switch session.account.provider {
        case .claude:
            result = Self.parseClaude(rows)
            if let initialStatus { result.status = initialStatus }
            if let workerDirectory { result.work += Self.claudeWorkers(in: workerDirectory) }
            if result.work.contains(where: { $0.state == "Active recently" }) && result.status != "Working" {
                result.status = "Subagent activity"
            }
        case .codex:
            result = Self.parseCodex(rows)
            if result.status == "Status unavailable", let initialStatus { result.status = initialStatus }
        case .antigravity:
            result = Self.parseAntigravity(rows)
            if let antigravityDB, let id = Self.identifier(session.sessionID) {
                let summary = try? Sessions.summaryRows(db: antigravityDB, query: """
                    SELECT conversation_id,title,status,last_modified_time,not_fully_idle
                    FROM conversation_summaries
                    WHERE conversation_id = '\(id)' OR parent_conversation_id = '\(id)'
                    ORDER BY last_modified_time DESC LIMIT 30
                    """, account: session.account)
                for item in summary ?? [] {
                    guard let child = item["conversation_id"] as? String else { continue }
                    let state = (item["not_fully_idle"] as? Int) == 1
                        ? "Activity reported" : Self.stateLabel(item["status"] as? String)
                    if child == id {
                        result.status = state
                    } else {
                        result.work.insert(SessionWork(id: child, title: item["title"] as? String ?? "Subagent",
                                                       kind: "Subagent", state: state,
                                                       updated: Sessions.isoDate(item["last_modified_time"] as? String)), at: 0)
                    }
                }
            }
        case .muse: result = Self.parseMuse(rows)
        default: break
        }
        return result
    }

    public func send(_ text: String) throws {
        guard let reply, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.contains("\u{0}"), text.utf8.count < 80_000 else {
            throw DeckError("Enter a follow-up under 80 KB for a connected session.")
        }
        let account = session.account
        let binary = try Commands.binary(account)
        switch reply {
        case .codex(let id):
            do { _ = try Commands.run(binary, ["queue", "--thread", id, "--message=\(text)"], account: account) }
            catch { throw DeckError("Codex didn’t confirm the queue request. Check the native thread before retrying.") }
        case .claude(let id):
            let output: String
            do {
                output = try Commands.run(binary, ["-p", "--cloud", id, "--output-format", "json"],
                                          account: account, input: text + "\n")
            } catch {
                throw DeckError("Claude didn’t confirm delivery. Verify the matching CLI account and check Remote Control before retrying.")
            }
            guard let response = Usage.json(output), response["ok"] as? Bool == true,
                  response["session_id"] as? String == id else {
                throw DeckError("Claude didn’t confirm the target session. Check the native session before retrying.")
            }
        }
    }

    static func identifier(_ reference: String) -> String? {
        let value = URL(string: reference)?.lastPathComponent ?? reference
        return UUID(uuidString: value) != nil ? value : nil
    }

    static func claudeRemoteID(_ reference: String?) -> String? {
        guard let reference else { return nil }
        let value: String
        if reference.contains("://") {
            guard let link = URLComponents(string: reference), link.scheme == "https", link.host == "claude.ai",
                  link.path.hasPrefix("/code/") else { return nil }
            value = String(link.path.dropFirst("/code/".count))
        } else { value = reference }
        guard value.wholeMatch(of: #/(cse|session)_[A-Za-z0-9]{12,80}/#) != nil else { return nil }
        return value
    }

    private static func claude(_ session: Handoff, home: URL) throws -> Self {
        if let remote = claudeRemoteID(session.sessionID) {
            return Self(session: session, reply: .claude(remote), file: nil, workerDirectory: nil,
                        initialStatus: "Remote session · open Claude for its transcript", antigravityDB: nil)
        }
        let value = URL(string: session.sessionID)?.lastPathComponent ?? session.sessionID
        let account = session.account
        let index = Sessions.claudeIndex(account, home: home)
        var cliID = identifier(value)
        var remoteID: String?
        var status: String?
        if value.hasPrefix("local_"), identifier(String(value.dropFirst(6))) != nil,
           let matches = FileManager.default.enumerator(at: index, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) {
            for case let file as URL in matches where matches.level == 3 && file.lastPathComponent == value + ".json" {
                guard let row = readObject(file), row["sessionId"] as? String == value else { continue }
                cliID = (row["cliSessionId"] as? String).flatMap(identifier)
                let spawn = row["remoteControlSpawn"] as? Usage.Object
                let bridge = (row["bridgeSessionIds"] as? [String])?.last
                remoteID = claudeRemoteID(spawn?["ccrSessionId"] as? String) ?? claudeRemoteID(bridge)
                if row["interruptedAwaitingPerson"] as? Bool == true { status = "Awaiting input" }
                break
            }
        }
        let reply = remoteID.map(SessionReply.claude)
        let roots = [Commands.profile(account).map { URL(fileURLWithPath: $0).appending(path: "projects") },
                     home.appending(path: ".claude/projects")].compactMap { $0 }
        var transcript: URL?
        if let cliID {
            for root in roots where transcript == nil {
                let projects = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                             options: [.skipsHiddenFiles])) ?? []
                transcript = projects.lazy.map { $0.appending(path: "\(cliID).jsonl") }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
            }
        }
        return Self(session: session, reply: reply, file: transcript,
                    workerDirectory: transcript?.deletingPathExtension().appending(path: "subagents"),
                    initialStatus: status, antigravityDB: nil)
    }

    static func tail(_ file: URL) throws -> [Usage.Object] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let limit: UInt64 = 2 * 1024 * 1024
        let start = end > limit ? end - limit : 0
        try handle.seek(toOffset: start)
        let bytes = try handle.read(upToCount: Int(end - start)) ?? Data()
        let lines = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline)
        return lines.dropFirst(start > 0 ? 1 : 0).compactMap { Usage.json(String($0)) }
    }

    static func parseClaude(_ rows: [Usage.Object], now: Date = .now) -> SessionActivity {
        var activity = SessionActivity()
        var shell: [String: SessionWork] = [:]
        var headlines: [String: String] = [:]
        for row in rows {
            let type = row["type"] as? String
            let date = Sessions.isoDate(row["timestamp"] as? String)
            if type == "system", row["subtype"] as? String == "stop_hook_summary" {
                activity.status = "Last turn ended"
            }
            let message = row["message"] as? Usage.Object ?? [:]
            let blocks = message["content"] as? [Usage.Object] ?? []
            for block in blocks where block["type"] as? String == "tool_use" && block["name"] as? String == "Bash" {
                if let id = block["id"] as? String, let input = block["input"] as? Usage.Object {
                    headlines[id] = input["description"] as? String ?? "Background command"
                }
            }
            if type == "user", let result = row["toolUseResult"] as? Usage.Object,
               let task = (result["backgroundTaskId"] ?? result["taskId"]) as? String,
               result["backgroundTaskId"] != nil || result["isBackground"] as? Bool == true {
                let callID = blocks.first?["tool_use_id"] as? String ?? ""
                shell[task] = SessionWork(id: task, title: headlines[callID] ?? "Background command",
                                         kind: "Task", state: "Started", updated: date)
            }
            let text = messageText(message)
            if let tag = text.firstMatch(of: #/<task-notification>[\s\S]*?<task-id>([^<]+)</task-id>[\s\S]*?<status>([^<]+)</status>/#),
               let old = shell[String(tag.1)] {
                shell[old.id] = SessionWork(id: old.id, title: old.title, kind: old.kind, state: stateLabel(String(tag.2)), updated: date)
            }
            guard (type == "user" || type == "assistant"), !text.isEmpty, !isInternalText(text) else { continue }
            activity.messages.append(SessionMessage(id: row["uuid"] as? String ?? "claude-\(activity.messages.count)",
                author: type == "user" ? "You" : "Claude", text: bound(text), date: date))
            activity.updated = date ?? activity.updated
            if let date, now.timeIntervalSince(date) < 90 {
                activity.status = message["stop_reason"] as? String == "end_turn" ? "Last turn ended" : "Recent activity"
            }
        }
        activity.work = shell.values.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
        activity.messages = Array(activity.messages.suffix(60))
        return activity
    }

    static func claudeWorkers(in folder: URL, now: Date = .now) -> [SessionWork] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.compactMap { url -> SessionWork? in
            guard url.lastPathComponent.hasSuffix(".meta.json"), let row = readObject(url) else { return nil }
            let id = String(url.lastPathComponent.dropLast(".meta.json".count))
            let log = folder.appending(path: id + ".jsonl")
            let date = (try? log.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            let state: String
            if row["finished"] as? Bool == true { state = "Finished" }
            else if let date, now.timeIntervalSince(date) < 120 { state = "Active recently" }
            else { state = "No completion recorded" }
            return SessionWork(id: id, title: row["description"] as? String ?? row["agentType"] as? String ?? "Subagent",
                               kind: "Subagent", state: state, updated: date)
        }.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    static func parseCodex(_ rows: [Usage.Object]) -> SessionActivity {
        var activity = SessionActivity()
        var work: [String: SessionWork] = [:]
        for row in rows {
            guard let value = row["payload"] as? Usage.Object else { continue }
            let date = Sessions.isoDate(row["timestamp"] as? String)
            if row["type"] as? String == "event_msg" {
                switch value["type"] as? String {
                case "task_started": activity.status = "Turn started"
                case "task_complete": activity.status = "Last turn ended"
                case "turn_aborted": activity.status = "Turn interrupted"
                default: break
                }
                if let item = value["item"] as? Usage.Object, let type = item["type"] as? String {
                    parseCodexWork(item, type: type.replacingOccurrences(of: "_", with: "").lowercased(), date: date, into: &work)
                }
            }
            guard row["type"] as? String == "response_item", value["type"] as? String == "message",
                  let role = value["role"] as? String, ["assistant", "user"].contains(role) else { continue }
            let text = messageText(value)
            guard !text.isEmpty, !isInternalText(text) else { continue }
            activity.messages.append(SessionMessage(id: value["id"] as? String ?? "codex-\(activity.messages.count)",
                author: role == "user" ? "You" : "Codex", text: bound(text), date: date))
            activity.updated = date ?? activity.updated
        }
        activity.work = work.values.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
        activity.messages = Array(activity.messages.suffix(60))
        return activity
    }

    private static func parseCodexWork(_ item: Usage.Object, type: String, date: Date?, into work: inout [String: SessionWork]) {
        if type == "commandexecution", let id = item["id"] as? String {
            work[id] = SessionWork(id: id, title: item["command"] as? String ?? "Shell command", kind: "Command",
                                  state: stateLabel(item["status"] as? String), updated: date)
        }
        if type == "collabagenttoolcall" || type == "subagentactivity",
           let states = (item["agentsStates"] ?? item["agents_states"]) as? [String: Usage.Object] {
            for (id, state) in states {
                let title = work[id]?.title ?? state["nickname"] as? String ?? "Codex subagent"
                work[id] = SessionWork(id: id, title: title, kind: "Subagent",
                                      state: stateLabel(state["status"] as? String), updated: date)
            }
        }
    }

    static func parseAntigravity(_ rows: [Usage.Object]) -> SessionActivity {
        var activity = SessionActivity()
        for row in rows {
            let date = Sessions.isoDate(row["created_at"] as? String)
            let source = (row["source"] as? String ?? "").lowercased()
            let type = (row["type"] as? String ?? "").lowercased()
            let id = "agy-\(row["step_index"] as? Int ?? activity.messages.count)"
            if let text = row["content"] as? String, !text.isEmpty, !isInternalText(text),
               source.contains("user") || type.contains("response") || type.contains("model_response") {
                activity.messages.append(SessionMessage(id: id, author: source.contains("user") ? "You" : "Antigravity",
                                                        text: bound(text), date: date))
            }
            if let calls = row["tool_calls"] as? [Usage.Object] {
                for (index, call) in calls.enumerated() {
                    activity.work.append(SessionWork(id: "\(id)-\(index)", title: call["name"] as? String ?? "Tool call",
                        kind: "Tool", state: stateLabel(call["status"] as? String), updated: date))
                }
            }
            activity.updated = date ?? activity.updated
            if let status = row["status"] as? String { activity.status = stateLabel(status) }
        }
        activity.messages = Array(activity.messages.suffix(60))
        activity.work = Array(activity.work.suffix(12).reversed())
        return activity
    }

    static func parseMuse(_ rows: [Usage.Object]) -> SessionActivity {
        var activity = SessionActivity()
        var work: [String: SessionWork] = [:]
        for row in rows {
            let date = Sessions.isoDate(row["recorded_at"] as? String)
            let payload = row["payload"] as? Usage.Object ?? [:]
            guard let event = (payload["event"] ?? payload["record"]) as? Usage.Object,
                  let kind = event["kind"] as? String else { continue }
            if payload["kind"] as? String == "run", ["started", "terminal", "assistant_message_committed"].contains(kind) {
                let text: String?
                if kind == "started" {
                    text = event["prompt"] as? String ?? (event["prompt"] as? Usage.Object).map(messageText)
                    activity.status = "Turn started"
                } else {
                    text = event["text"] as? String
                    if kind == "terminal" { activity.status = "Last turn ended" }
                }
                if let text, !text.isEmpty, !isInternalText(text) {
                    activity.messages.append(SessionMessage(id: row["id"] as? String ?? "muse-\(activity.messages.count)",
                        author: kind == "started" ? "You" : "Muse", text: bound(text), date: date))
                }
                activity.updated = date ?? activity.updated
            }
            if row["payload_type"] as? String == "tool_batch.effect.started", let task = event["task_id"] as? String {
                work[task] = SessionWork(id: task, title: event["tool_name"] as? String ?? "Tool", kind: "Tool", state: "Started", updated: date)
            }
            if row["payload_type"] as? String == "tool_batch.effect.terminal",
               let task = event["task_id"] as? String, let item = work[task] {
                work[task] = SessionWork(id: task, title: item.title, kind: item.kind, state: "Ended", updated: date)
            }
        }
        activity.messages = Array(activity.messages.suffix(60))
        activity.work = work.values.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
        return activity
    }

    private static func messageText(_ row: Usage.Object) -> String {
        if let text = (row["text"] ?? row["content"]) as? String { return text }
        let content = row["content"] as? [Usage.Object] ?? []
        return content.compactMap { item -> String? in
            if let type = item["type"] as? String, !["text", "input_text", "output_text"].contains(type) { return nil }
            return item["text"] as? String
        }.joined(separator: "\n")
    }

    private static func isInternalText(_ text: String) -> Bool {
        ["<system-reminder>", "<task-notification>", "<local-command", "<environment_context>", "# AGENTS.md instructions"]
            .contains { text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix($0) }
    }

    private static func bound(_ text: String) -> String {
        text.count > 14_000 ? String(text.prefix(14_000)) + "\n…" : text
    }

    static func stateLabel(_ state: String?) -> String {
        guard let state, !state.isEmpty else { return "Status unavailable" }
        return state.replacingOccurrences(of: "CASCADE_", with: "")
            .replacingOccurrences(of: "RUN_STATUS_", with: "")
            .replacingOccurrences(of: "CORTEX_STEP_STATUS_", with: "")
            .replacingOccurrences(of: "_", with: " ").lowercased().capitalized
    }

    private static func readObject(_ file: URL) -> Usage.Object? {
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize), size <= 1_000_000,
              let data = try? Data(contentsOf: file) else { return nil }
        return Usage.json(String(decoding: data, as: UTF8.self))
    }
}
