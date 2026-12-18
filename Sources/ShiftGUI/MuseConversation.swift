import ShiftCore
import SwiftUI

struct MuseItem: Identifiable {
    let id: String
    let kind: String
    let title: String
    let status: String
    let revision: Int
    var text: String
    let output: String
    let outputReference: String?
    let date: Date?
    let activity: SessionWork?

    init?(_ item: MuseClient.Object) {
        guard let id = item["itemId"] as? String, let kind = item["kind"] as? String else { return nil }
        self.id = id
        self.kind = kind
        title = item["bashTitle"] as? String ?? item["label"] as? String
            ?? item["tool"] as? String ?? item["objective"] as? String ?? kind
        status = item["status"] as? String ?? ""
        revision = item["revision"] as? Int ?? 0
        text = item["text"] as? String ?? item["displayText"] as? String
            ?? item["commandText"] as? String ?? item["message"] as? String ?? ""
        output = museVisibleOutput(item["visibleOutput"] as? String ?? "")
        outputReference = (item["outputRef"] as? MuseClient.Object)?["id"] as? String
        date = (item["recordedAt"] as? String).flatMap { value in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions.insert(.withFractionalSeconds)
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions.remove(.withFractionalSeconds)
            return formatter.date(from: value)
        }
        if kind == "userMessage" || kind == "agentMessage" {
            activity = nil
        } else {
            let tool = item["tool"] as? String ?? kind
            let args = (item["args"] as? String).flatMap { value in
                (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? MuseClient.Object
            }
            let command = (args?["command"] ?? args?["cmd"] ?? item["commandText"]) as? String
            let path = (args?["file_path"] ?? args?["path"]) as? String
            let labels = item["displayLabel"] as? MuseClient.Object
            let labelKey = status == "completed" ? "done" : status == "inProgress" ? "active" : "neutral"
            let summary = item["patchSummary"] as? MuseClient.Object
            let display = item["bashTitle"] as? String ?? args?["description"] as? String ?? path
                ?? labels?[labelKey] as? String ?? (text.isEmpty ? title : String(text.prefix(160)))
            activity = SessionWork(id: id, title: display, kind: kind == "systemNotice" ? "Notice" : SessionWork.toolKind(tool),
                state: status, updated: date, detail: command ?? item["failureReason"] as? String ?? (text == display ? nil : text),
                output: output, added: summary?["added"] as? Int, removed: summary?["removed"] as? Int,
                durationMs: item["durationMs"] as? Int)
        }
    }

    var isMessage: Bool { kind == "userMessage" || kind == "agentMessage" }
    var isVisible: Bool {
        isMessage || ["toolCall", "userShell", "subagent", "workflow", "systemNotice", "peerMessage", "backgroundTerminalCompletion"].contains(kind)
    }
}

struct MuseApproval: Identifiable {
    let id: String
    let label: String
    let details: String
    let requirement: Any
    let choices: [Choice]

    struct Choice: Identifiable {
        let id: String
        let label: String
        let allow: Bool
    }

    init?(_ data: MuseClient.Object) {
        guard let id = data["approvalId"] as? String,
              let requirement = data["currentRequirementId"] else { return nil }
        self.id = id
        self.requirement = requirement
        let subject = data["subject"] as? MuseClient.Object ?? [:]
        label = subject["command"] as? String ?? subject["path"] as? String
            ?? subject["target"] as? String ?? subject["host"] as? String
            ?? data["toolName"] as? String ?? "Tool action"
        details = [data["reviewerReason"] as? String, data["rawArgs"] as? String].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        choices = (data["availableChoices"] as? [MuseClient.Object] ?? []).compactMap { entry in
            guard let id = entry["choiceId"] as? String, let decision = entry["decision"] as? String,
                  decision == "denied" || (decision == "approved" && entry["scope"] as? String == "once") else { return nil }
            return Choice(id: id, label: decision == "approved" ? "Allow once" : "Deny", allow: decision == "approved")
        }
    }
}

struct MuseQuestionRequest: Identifiable {
    let id: String
    let questions: [Question]

    struct Question: Identifiable {
        let id: String
        let title: String
        let options: [String]
        let multiple: Bool
        let minSelections: Int
        let maxSelections: Int
    }

    init?(_ data: MuseClient.Object) {
        guard let id = data["userInputId"] as? String else { return nil }
        self.id = id
        questions = (data["questions"] as? [MuseClient.Object] ?? []).compactMap { entry in
            guard let id = entry["id"] as? String, let title = entry["question"] as? String else { return nil }
            let selection = entry["selection"] as? MuseClient.Object ?? [:]
            let multiple = selection["mode"] as? String == "multiple"
            let options = (entry["options"] as? [MuseClient.Object] ?? []).compactMap { $0["label"] as? String }
            return Question(id: id, title: title, options: options, multiple: multiple,
                            minSelections: selection["minSelections"] as? Int ?? 1,
                            maxSelections: selection["maxSelections"] as? Int ?? (multiple ? options.count : 1))
        }
        if questions.isEmpty { return nil }
    }
}

struct MuseQueuedTurn: Identifiable {
    let id: String
    let preview: String
    var draft: String?
    var images: [SessionImage] = []
}

struct MuseGoal {
    let objective: String
    let status: String
    let percent: Int
    let currentWork: String?

    init?(_ value: MuseClient.Object?) {
        guard let value, let objective = value["objective"] as? String else { return nil }
        self.objective = objective
        status = value["status"] as? String ?? ""
        percent = min(100, max(0, value["percentComplete"] as? Int ?? 0))
        currentWork = value["currentWork"] as? String
    }
}

struct MuseWorker: Identifiable {
    let id: String
    let name: String
    let status: String
    let objective: String?

    var active: Bool { ["accepted", "starting", "running"].contains(status.lowercased()) }
}

@MainActor
final class MuseConversation: ObservableObject, Identifiable {
    @Published private(set) var session: Handoff
    nonisolated let id: UUID
    @Published private(set) var client: MuseClient?
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var terminalOnly = false
    @Published private(set) var status = "Saved session"
    @Published private(set) var currentModel: String?
    @Published private(set) var turnID: String?
    @Published private(set) var items: [MuseItem] = []
    @Published private(set) var history: [SessionMessage] = []
    @Published private(set) var historyWork: [SessionWork] = []
    @Published private(set) var checklist: [SessionChecklistItem] = []
    @Published private(set) var workers: [MuseWorker] = []
    @Published private(set) var queued: [MuseQueuedTurn] = []
    @Published private(set) var goal: MuseGoal?
    @Published private(set) var context: String?
    @Published private(set) var updatingSession = false
    @Published var images: [SessionImage] = []
    @Published private(set) var liveTasks: [SessionWork] = []
    var progressWork: [SessionWork] {
        guard connected else { return historyWork }
        let activity = items.compactMap(\.activity)
        let itemIDs = Set(activity.map(\.id))
        return activity + liveTasks.filter { !itemIDs.contains($0.id) }
    }

    @Published private(set) var approvals: [MuseApproval] = []
    @Published private(set) var questions: [MuseQuestionRequest] = []
    @Published var draft: String
    @Published var effort: Effort?
    @Published var error: String?
    @Published private(set) var working = false

    private let sessionID: String
    let host: HostAccess
    private var historySource: ActivityReader?
    private var sidebarTask: Task<Void, Never>?
    private var settledQueuedTurns: Set<String> = []

    init(session: Handoff, draft: String = "", host: HostAccess = HostAccess()) {
        self.host = host
        self.session = session
        id = session.id
        self.draft = draft
        effort = session.options?.effort
        sessionID = session.sessionID.lowercased()
    }

    func inspectSaved() async {
        guard !connected, !connecting else { return }
        let account = session.account
        let id = sessionID
        let saved = session
        if let isLegacy = try? await host.call(.museTerminalOnly(account, id: id), as: Bool.self),
           !connected && !connecting {
            terminalOnly = isLegacy
        }
        guard !connected && !connecting else { return }
        do {
            if host.remote != nil {
                let snapshot: HostActivity = try await host.call(.activity(saved))
                guard !connected, !connecting else { return }
                history = snapshot.activity.messages
                historyWork = snapshot.activity.work
                if let plan = snapshot.activity.checklist { checklist = plan }
                status = terminalOnly ? "Running in Muse Terminal" : snapshot.activity.status
                return
            }
            if historySource == nil {
                historySource = try await Task.detached { try ActivityReader.connect(saved) }.value
            }
            guard let source = historySource else { return }
            let activity = try await Task.detached { try source.read() }.value
            guard !connected, !connecting else { return }
            history = activity.messages
            historyWork = activity.work
            if let plan = activity.checklist { checklist = plan }
            status = terminalOnly ? "Running in Muse Terminal" : activity.status
        } catch {
            // A new or recently attached session may not yet be in the saved index.
        }
    }

    func connect(isNew: Bool = false) async throws {
        guard !connected, !connecting else { return }
        connecting = true
        error = nil
        defer { connecting = false }
        let account = session.account
        let id = sessionID
        if !isNew {
            terminalOnly = (try? await host.call(.museTerminalOnly(account, id: id), as: Bool.self)) == true
        }
        if terminalOnly {
            throw DeckError("This Muse session is running in terminal-only mode. Exit it in Muse, then choose Resume here.")
        }
        let connection = try MuseClient(account: account, sessionID: id, remote: host.remote)
        client = connection
        connection.onEvent = { [weak self] method, params in self?.receive(method, params) }
        connection.onDisconnect = { [weak self, weak connection] in
            guard let self, self.client === connection else { return }
            self.connected = false
            self.status = "Disconnected"
            self.sidebarTask?.cancel()
            self.sidebarTask = nil
        }
        do {
            try await connection.initialize()
            var params: MuseClient.Object = command()
            if isNew {
                params["workspaceRoot"] = session.directory
                params["approvalMode"] = "onRequest"
                if let model = session.options?.model.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                    params["modelId"] = model
                }
            } else {
                params["history"] = "snapshot"
            }
            let answer = try await connection.request(isNew ? "session/start" : "session/resume", params, timeout: 35)
            guard let row = answer["session"] as? MuseClient.Object, let cursor = answer["viewCursor"] as? String,
                  (row["sessionId"] as? String)?.lowercased() == id else {
                throw DeckError("Muse did not confirm the selected session.")
            }
            let initial = answer["history"] as? MuseClient.Object
            let snapshot = (initial?["snapshot"] as? MuseClient.Object)?["state"] as? MuseClient.Object
            let savedItems = (initial?["items"] ?? snapshot?["items"]) as? [MuseClient.Object] ?? []
            items = Array(savedItems.compactMap(MuseItem.init).filter(\.isVisible).suffix(120))
            if let list = snapshot?["todoList"] as? MuseClient.Object { replaceChecklist(list) }
            if let snapshot {
                goal = MuseGoal(snapshot["goal"] as? MuseClient.Object)
                readContext(snapshot["contextUsage"] as? MuseClient.Object)
                let previous = Dictionary(queued.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                queued = (snapshot["queuedTurns"] as? [MuseClient.Object] ?? []).compactMap { row in
                    guard let id = row["turnId"] as? String else { return nil }
                    return previous[id] ?? MuseQueuedTurn(id: id, preview: row["displayText"] as? String ?? "Queued message")
                }
            }
            settledQueuedTurns.removeAll()
            if row["nameOrigin"] as? String == "custom", let name = row["name"] as? String { session.title = name }
            currentModel = row["modelId"] as? String
            turnID = row["activeTurnId"] as? String
            status = (row["status"] as? String)?.capitalized ?? "Connected"
            _ = try await connection.request("view/subscribe", ["sessionId": id, "after": cursor])
            connected = true
            await refreshApprovals()
            startSidebarRefresh()
        } catch {
            connection.close()
            client = nil
            throw error
        }
    }

    func send(steer: Bool = false) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client, connected, !working, !text.isEmpty || !images.isEmpty, !steer || turnID != nil else { return }
        guard text.utf8.count <= 95_000, !text.contains("\u{0}") else {
            error = "Keep Muse messages under 95 KB."
            return
        }
        let original = draft
        let attached = images
        working = true
        error = nil
        defer { working = false }
        var params = command()
        var input: [MuseClient.Object] = text.isEmpty ? [] : [["type": "text", "text": text]]
        input += attached.map { ["type": "image", "mediaType": "image/jpeg", "base64Data": $0.base64] }
        params["input"] = input
        if !steer && !attached.isEmpty {
            let note = attached.count == 1 ? "1 attached image" : "\(attached.count) attached images"
            params["displayText"] = text.isEmpty ? note : text + "\n" + note
        }
        if let effort { params["reasoningEffort"] = effort.rawValue }
        let method: String
        if steer, let turnID {
            params["expectedTurnId"] = turnID
            method = "turn/steer"
        } else {
            params["ifBusy"] = "queue"
            method = "turn/start"
        }
        do {
            let result = try await client.request(method, params)
            if draft == original { draft = "" }
            images.removeAll { image in attached.contains { $0.id == image.id } }
            if result["disposition"] as? String == "queued", let id = result["turnId"] as? String,
               !settledQueuedTurns.contains(id) {
                let preview = text.isEmpty ? "Image attachment" : String(text.prefix(200))
                queued.append(MuseQueuedTurn(id: id, preview: preview, draft: original, images: attached))
            }
        } catch { self.error = error.localizedDescription }
    }

    func reclaim(_ item: MuseQueuedTurn, restoreDraft: Bool) async {
        guard !restoreDraft || (draft.isEmpty && images.isEmpty) else { return }
        if let answer = await runAction("turn/unqueue", data: ["turnId": item.id]),
           answer["status"] as? String == "accepted" {
            queued.removeAll { $0.id == item.id }
            if restoreDraft, draft.isEmpty, images.isEmpty {
                draft = item.draft ?? ""
                images = item.images
            }
        }
    }

    func changeGoal(_ action: String, objective: String? = nil) async {
        var data: MuseClient.Object = [:]
        if let objective {
            let text = objective.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            data["objective"] = text
        }
        _ = await runAction("goal/" + action, data: data)
    }

    func rename(_ value: String) async -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let result = await runAction("session/rename", data: ["name": name]) else { return nil }
        if let saved = result["name"] as? String { session.title = saved }
        return result["name"] as? String
    }

    func compact() async {
        guard turnID == nil, queued.isEmpty else { return }
        _ = await runAction("session/compact")
    }

    func stopTask(_ id: String) async {
        _ = await runAction("task/stop", data: ["taskId": id])
    }

    func interruptWorker(_ id: String) async {
        _ = await runAction("subagent/interrupt", data: ["subagentId": id])
    }

    private func runAction(_ method: String, data: MuseClient.Object = [:]) async -> MuseClient.Object? {
        guard connected, let client, !updatingSession else { return nil }
        updatingSession = true
        error = nil
        defer { updatingSession = false }
        do {
            return try await client.request(method, command().merging(data) { _, new in new })
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    private func readContext(_ value: MuseClient.Object?) {
        guard let used = value?["usedTokens"] as? Int else { context = nil; return }
        if let limit = value?["windowTokens"] as? Int, limit > 0 {
            context = "\(used.formatted()) / \(limit.formatted()) tokens"
        } else {
            context = "\(used.formatted()) tokens"
        }
    }

    func interrupt() async {
        guard let client, connected, let turnID else { return }
        var params = command()
        params["turnId"] = turnID
        do { _ = try await client.request("turn/interrupt", params) }
        catch { self.error = error.localizedDescription }
    }

    func changeModel(_ model: String) async {
        guard let client, connected, turnID == nil else { return }
        var params = command()
        params["model"] = ["modelId": model]
        do {
            _ = try await client.request("session/setModel", params)
            currentModel = model
        } catch { self.error = error.localizedDescription }
    }

    func decide(_ approval: MuseApproval, choice: MuseApproval.Choice) async {
        guard connected, let client, approvals.contains(where: { $0.id == approval.id }) else { return }
        var params = command()
        params["approvalId"] = approval.id
        params["requirementId"] = approval.requirement
        params["choiceId"] = choice.id
        do {
            _ = try await client.request("approval/decide", params)
            if let index = approvals.firstIndex(where: { $0.id == approval.id }) { approvals.remove(at: index) }
        } catch { self.error = error.localizedDescription }
    }

    func answer(_ question: MuseQuestionRequest, values: [MuseClient.Object]) async {
        guard connected, let client, questions.contains(where: { $0.id == question.id }) else { return }
        var params = command()
        params["userInputId"] = question.id
        params["answers"] = values
        do {
            _ = try await client.request("userInput/answer", params)
            questions.removeAll { $0.id == question.id }
        } catch { self.error = error.localizedDescription }
    }

    func output(for item: MuseItem) async throws -> String {
        guard let reference = item.outputReference, let client, connected else { return item.output }
        let result = try await client.request("item/readOutput", [
            "sessionId": sessionID, "itemId": item.id, "outputRef": reference, "offsetBytes": 0, "lengthBytes": 48_000
        ])
        guard result["encoding"] as? String != "base64" else { return "Muse returned binary output." }
        let content = museVisibleOutput(result["content"] as? String ?? item.output)
        return result["eof"] as? Bool == false ? content + "\n\n[Output truncated]" : content
    }

    private func command() -> MuseClient.Object { ["sessionId": sessionID, "commandId": MuseClient.newID()] }

    private func receive(_ method: String, _ params: MuseClient.Object) {
        guard (params["sessionId"] as? String)?.lowercased() == sessionID else { return }
        switch method {
        case "item/started", "item/updated", "item/completed":
            guard let row = params["item"] as? MuseClient.Object, let item = MuseItem(row), item.isVisible else { return }
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                if item.revision >= items[index].revision { items[index] = item }
            } else {
                items.append(item)
                if items.count > 120 { items.removeFirst(items.count - 120) }
            }
        case "item/delta":
            guard let id = params["itemId"] as? String, let index = items.firstIndex(where: { $0.id == id }),
                  items[index].isMessage, let delta = params["delta"] as? String,
                  items[index].status != "completed" else { return }
            items[index].text.append(delta)
        case "session/todoListChanged":
            replaceChecklist(params)
        case "session/goalChanged":
            goal = MuseGoal(params["goal"] as? MuseClient.Object)
        case "session/modelChanged":
            currentModel = params["modelId"] as? String ?? currentModel
        case "session/contextUsage":
            readContext(params)
        case "session/nameChanged":
            if params["nameOrigin"] as? String == "custom", let name = params["name"] as? String { session.title = name }
        case "session/statusChanged":
            if let state = params["status"] as? String { status = state.capitalized }
        case "turn/started", "turn/unqueued":
            if let id = params["turnId"] as? String {
                if settledQueuedTurns.count > 256 { settledQueuedTurns.removeAll(keepingCapacity: true) }
                settledQueuedTurns.insert(id)
                queued.removeAll { $0.id == id }
            }
            guard method == "turn/started" else { return }
            turnID = params["turnId"] as? String
            status = "Working"
        case "turn/completed":
            if turnID == params["turnId"] as? String {
                turnID = nil
                status = (params["terminal"] as? String)?.capitalized ?? "Idle"
            }
            if let failure = params["error"] as? MuseClient.Object {
                error = failure["message"] as? String ?? "The Muse turn failed."
            }
        case "approval/request", "approval/requested", "approval/updated":
            addApproval(params)
        case "approval/resolved":
            if let id = params["approvalId"] as? String { approvals.removeAll { $0.id == id } }
        case "userInput/request", "userInput/requested":
            addQuestion(params)
        case "userInput/settled":
            if let id = params["userInputId"] as? String { questions.removeAll { $0.id == id } }
        default: break
        }
    }

    private func replaceChecklist(_ value: MuseClient.Object) {
        if let plan = SessionChecklistItem.decode(value["items"], textKey: "text") { checklist = plan }
    }

    private func addApproval(_ params: MuseClient.Object) {
        guard let approval = MuseApproval(params) else { return }
        if let index = approvals.firstIndex(where: { $0.id == approval.id }) { approvals[index] = approval }
        else { approvals.append(approval) }
    }

    private func addQuestion(_ params: MuseClient.Object) {
        guard let question = MuseQuestionRequest(params), !questions.contains(where: { $0.id == question.id }) else { return }
        questions.append(question)
    }

    private func refreshApprovals() async {
        guard let client, let data = try? await client.request("approval/listPending", ["sessionId": sessionID]) else { return }
        for row in data["approvals"] as? [MuseClient.Object] ?? [] { addApproval(row) }
        for row in data["userInputs"] as? [MuseClient.Object] ?? [] { addQuestion(row) }
    }

    private func startSidebarRefresh() {
        sidebarTask?.cancel()
        sidebarTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let client = self.client, self.connected else { return }
                let id = self.sessionID
                if let state = try? await client.request("subagent/list", ["sessionId": id], timeout: 6) {
                    self.workers = (state["subagents"] as? [MuseClient.Object] ?? []).compactMap { row in
                        guard let id = row["subagentId"] as? String else { return nil }
                        let name = row["name"] as? String ?? row["definitionName"] as? String ?? "Subagent"
                        return MuseWorker(id: id, name: name, status: row["controlStatus"] as? String ?? "Unknown",
                                          objective: row["objective"] as? String)
                    }
                }
                if let state = try? await client.request("task/list", ["sessionId": id], timeout: 6) {
                    self.liveTasks = (state["tasks"] as? [MuseClient.Object] ?? []).compactMap { row in
                        guard let id = row["taskId"] as? String, row["status"] as? String == "inProgress" else { return nil }
                        let name = row["command"] as? String ?? row["tool"] as? String ?? "Task"
                        return SessionWork(id: id, title: String(name.prefix(300)),
                            kind: row["executionMode"] as? String == "foreground" ? "Command" : "Task", state: "Running")
                    }
                }
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
            }
        }
    }
}
