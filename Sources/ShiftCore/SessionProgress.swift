import Foundation

public extension SessionChecklistItem {
    var isComplete: Bool { Self.normalized(status) == "completed" }
    var isActive: Bool { Self.normalized(status) == "inProgress" }

    static func decode(_ value: Any?, textKey: String) -> [Self]? {
        guard let rows = value as? [[String: Any]] else { return nil }
        return rows.prefix(150).compactMap { row in
            guard let text = (row[textKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            let meta = row["_meta"] as? [String: Any]
            let status = meta?["cancelled"] as? Bool == true ? "cancelled" : row["status"] as? String ?? "pending"
            return Self(text: String(text.prefix(1_000)), status: status,
                        activeText: (row["activeForm"] ?? row["active_form"]) as? String)
        }
    }

    static func normalized(_ status: String) -> String {
        switch status.lowercased().filter(\.isLetter) {
        case "inprogress", "running", "active", "doing": "inProgress"
        case "complete", "completed", "done", "finished": "completed"
        case "cancelled", "canceled", "deleted", "skipped": "cancelled"
        case "failed", "error": "failed"
        default: status.lowercased()
        }
    }
}

public extension SessionWork {
    var isActive: Bool {
        ["running", "inprogress", "queued", "pending", "started", "active", "activerecently", "activityreported", "working"]
            .contains(state.lowercased().filter(\.isLetter))
    }

    static func acp(_ update: [String: Any], previous: Self? = nil, date: Date? = nil) -> Self? {
        guard let id = update["toolCallId"] as? String else { return nil }
        let meta = (update["_meta"] as? [String: Any])?["x.ai/tool"] as? [String: Any]
        let name = (meta?["name"] ?? update["kind"]) as? String
        let input = update["rawInput"] as? [String: Any]
        let output = update["rawOutput"] as? [String: Any]
        let chunks = (update["content"] as? [[String: Any]])?.compactMap { chunk in
            (chunk["content"] as? [String: Any])?["text"] as? String
        }.joined(separator: "\n")
        let command = (input?["command"] ?? output?["command"]) as? String
        let kind = name.map(toolKind)
        let path = input?["path"] as? String
        return Self(id: id, title: String(((input?["description"] ?? update["title"]) as? String
                    ?? previous?.title ?? name ?? "Tool").prefix(300)),
                    kind: kind ?? previous?.kind ?? "Tool",
                    state: update["status"] as? String ?? previous?.state ?? "Pending",
                    updated: date, started: previous?.started ?? date,
                    detail: (command ?? path).map { String($0.prefix(4_000)) } ?? previous?.detail,
                    output: chunks.flatMap { $0.isEmpty ? nil : String($0.suffix(8_000)) } ?? previous?.output,
                    durationMs: previous?.durationMs)
    }
}

extension ActivityReader {
    static func parseGrokHistory(_ rows: [Usage.Object]) -> SessionActivity {
        var activity = SessionActivity()
        for (index, row) in rows.enumerated() {
            guard let type = row["type"] as? String, ["user", "assistant"].contains(type),
                  row["synthetic_reason"] == nil else { continue }
            let parts = row["content"] as? [Usage.Object] ?? []
            let text = row["content"] as? String ?? parts.compactMap { part in
                part["type"] as? String == "text" ? part["text"] as? String : nil
            }.joined(separator: "\n")
            if !text.isEmpty {
                activity.messages.append(SessionMessage(id: "grok-history-\(index)", author: type == "user" ? "You" : "Grok",
                                                        text: String(text.prefix(14_000))))
            }
        }
        activity.messages = Array(activity.messages.suffix(100))
        return activity
    }

    static func parseGrok(_ rows: [Usage.Object], sessionID: String) -> SessionActivity {
        var activity = SessionActivity()
        var work: [String: SessionWork] = [:]
        var lastMessageAuthor: String?
        for (index, row) in rows.enumerated() {
            guard row["method"] as? String == "session/update",
                  let params = row["params"] as? Usage.Object,
                  (params["sessionId"] as? String)?.lowercased() == sessionID.lowercased(),
                  let update = params["update"] as? Usage.Object,
                  let type = update["sessionUpdate"] as? String else { continue }
            let date = (row["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0 / 1_000) }
            activity.updated = date ?? activity.updated
            switch type {
            case "plan":
                activity.checklist = SessionChecklistItem.decode(update["entries"], textKey: "content") ?? activity.checklist
            case "user_message_chunk", "agent_message_chunk":
                if type == "user_message_chunk", activity.status != "Working" { activity.status = "Working" }
                let author = type == "user_message_chunk" ? "You" : "Grok"
                let content = update["content"] as? Usage.Object
                guard let text = content?["text"] as? String, !text.isEmpty else { continue }
                if lastMessageAuthor == author, let last = activity.messages.popLast() {
                    activity.messages.append(SessionMessage(id: last.id, author: author, text: String((last.text + text).suffix(14_000)), date: last.date))
                } else {
                    activity.messages.append(SessionMessage(id: "grok-\(index)", author: author, text: String(text.prefix(14_000)), date: date))
                }
                lastMessageAuthor = author
            case "tool_call", "tool_call_update":
                guard let id = update["toolCallId"] as? String,
                      let tool = SessionWork.acp(update, previous: work[id], date: date) else { continue }
                work[id] = tool
                if type == "tool_call" { lastMessageAuthor = nil }
            case "turn_completed":
                activity.status = "Last turn ended"
                lastMessageAuthor = nil
            case "subagent_spawned", "subagent_finished":
                guard let id = update["subagent_id"] as? String else { continue }
                work[id] = SessionWork(id: id, title: update["description"] as? String ?? work[id]?.title ?? "Grok subagent",
                    kind: "Subagent", state: type == "subagent_spawned" ? "Running" : update["status"] as? String ?? "Ended",
                    updated: date, started: work[id]?.started ?? date, durationMs: update["duration_ms"] as? Int)
            case "task_backgrounded", "task_completed":
                let task = update["task_snapshot"] as? Usage.Object ?? update
                guard let id = task["task_id"] as? String else { continue }
                let state: String
                if type == "task_backgrounded" { state = "Running" }
                else if task["explicitly_killed"] as? Bool == true { state = "Cancelled" }
                else if let code = task["exit_code"] as? Int { state = code == 0 ? "Completed" : "Failed" }
                else { state = "Ended" }
                work[id] = SessionWork(id: id, title: task["description"] as? String ?? work[id]?.title ?? "Background task",
                    kind: "Task", state: state, updated: date, started: work[id]?.started ?? date,
                    detail: task["command"] as? String, output: (task["output"] as? String).map { String($0.suffix(8_000)) })
            default: break
            }
        }
        activity.messages = Array(activity.messages.suffix(100))
        activity.work = Array(work.values.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }.prefix(120))
        return activity
    }
}

public func museVisibleOutput(_ value: String) -> String {
    guard let object = Usage.json(value), object["chunk_id"] is String,
          let output = object["output"] as? String else { return value }
    return output
}
