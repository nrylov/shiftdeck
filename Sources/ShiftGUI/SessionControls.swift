import Combine

import Foundation
import ShiftCore

@MainActor
final class SessionControls: ObservableObject {
    typealias Object = ProviderRPC.Object

    struct Entry: Identifiable {
        let id: String
        let author: String
        var text: String
        var date = Date.now
    }

    struct Permission: Identifiable {
        struct Choice: Identifiable {
            let id: String
            let title: String
            let result: Object
        }

        let id = UUID()
        let requestID: Any
        let title: String
        let details: String
        let choices: [Choice]
    }

    @Published private(set) var session: Handoff
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var working = false
    @Published private(set) var turnID: String?
    @Published private(set) var messages: [Entry] = []
    @Published private(set) var tools: [SessionWork] = []
    @Published private(set) var checklist: [SessionChecklistItem]?
    @Published private(set) var planNote: String?
    @Published private(set) var permissions: [Permission] = []
    @Published var history: [SessionMessage] = []
    @Published var historyWork: [SessionWork] = []
    @Published var draft = ""
    @Published var images: [SessionImage] = []
    @Published private(set) var supportsImages = false
    @Published var error: String?

    let host: HostAccess
    private var client: ProviderRPC?
    private var streamID: String?
    private var starting = false
    private var completedTurnID: String?
    private var filePaths: [String: [String]] = [:]
    private var isCodex: Bool { session.account.provider == .codex }

    var available: Bool {
        isCodex || [.antigravity, .grok].contains(session.account.provider) && !session.desktop
    }

    init(session: Handoff, draft: String = "", host: HostAccess = HostAccess()) {
        self.host = host
        self.session = session
        self.draft = draft
    }

    func connect(new: Bool = false) async throws {
        guard available, !connecting, !connected else { return }
        connecting = true
        error = nil
        defer { connecting = false }
        let account = session.account
        let existing = URL(string: session.sessionID)?.lastPathComponent ?? session.sessionID
        if !new && UUID(uuidString: existing) == nil {
            throw DeckError("Add a local provider session ID first.")
        }
        if !isCodex {
            let _: WorkspaceProject = try await host.call(.project(session.directory))
        }

        // Use the existing Codex daemon when available. Its threads retain their live turn.
        // Fall back only if the daemon connection itself is unavailable.
        if isCodex, account.configDirectory.isEmpty, !new || host.remote != nil {
            do {
                try await initialize(account: account, arguments: ["app-server", "proxy"])
            } catch {
                if let client { disconnect(client) }
            }
        }
        do {
            if client == nil {
                let arguments: [String]
                switch account.provider {
                case .codex: arguments = ["app-server", "--stdio"]
                case .grok: arguments = try (new ? session.options ?? .init() : .init()).grokACPArguments()
                default: arguments = ["acp"]
                }
                try await initialize(account: account, arguments: arguments)
            }
            guard let client else { throw DeckError("The connection closed.") }
            if isCodex {
                var parameters: Object = new ? ["cwd": session.directory] : ["threadId": existing, "excludeTurns": true]
                if new, let options = session.options {
                    if !options.model.isEmpty { parameters["model"] = options.model }
                    if let effort = options.effort { parameters["config"] = ["model_reasoning_effort": effort.rawValue] }
                }
                let response = try await client.request(new ? "thread/start" : "thread/resume", parameters)
                guard let thread = response["thread"] as? Object, let id = thread["id"] as? String,
                      new || id.lowercased() == existing.lowercased() else {
                    throw DeckError("Codex did not confirm the requested thread.")
                }
                if new { session.sessionID = id }
                let active = (thread["status"] as? Object)?["type"] as? String == "active"
                if active, turnID == nil,
                   let recent = try? await client.request("thread/turns/list", ["threadId": id, "limit": 1]),
                   let turn = (recent["data"] as? [Object])?.first, turn["status"] as? String == "inProgress" {
                    turnID = turn["id"] as? String
                }
                working = turnID != nil
            } else {
                var parameters: Object = ["cwd": session.directory, "mcpServers": [Object]()]
                if !new { parameters["sessionId"] = existing }
                let response = try await client.request(new ? "session/new" : "session/load", parameters, timeout: 45)
                if new {
                    guard let id = response["sessionId"] as? String, UUID(uuidString: id) != nil else {
                        throw DeckError("\(account.provider.name) did not return a session ID.")
                    }
                    session.sessionID = id
                    if account.provider == .antigravity { try await configureAntigravity(client, response: response) }
                }
            }
            guard self.client === client else { throw DeckError("The connection closed.") }
            connected = true
        } catch {
            if let client { disconnect(client) }
            if !isCodex { messages.removeAll(); tools.removeAll(); checklist = nil; planNote = nil; streamID = nil }
            throw error
        }
    }

    private func initialize(account: Account, arguments: [String]) async throws {
        let bridge = try ProviderRPC(account: account, arguments: arguments,
                                     directory: isCodex ? nil : session.directory, remote: host.remote)
        client = bridge
        bridge.onDisconnect = { [weak self, weak bridge] in
            guard let self, let bridge, self.client === bridge else { return }
            self.client = nil
            if self.connected { self.error = "The provider connection closed. Check the session before retrying a message." }
            self.connected = false
            self.working = false
            self.turnID = nil
            self.permissions.removeAll()
        }
        bridge.onEvent = { [weak self] method, params in self?.receive(method, params) }
        bridge.onRequest = { [weak self] method, params, id in self?.receiveRequest(method, params, id) }
        let info = ["name": "turnspan", "version": "0.13.0"]
        if isCodex {
            _ = try await bridge.request("initialize", ["clientInfo": info], timeout: 8)
            supportsImages = true
            try bridge.notify("initialized")
        } else {
            let result = try await bridge.request("initialize", [
                "protocolVersion": 1, "clientCapabilities": Object(), "clientInfo": info
            ])
            let capabilities = result["agentCapabilities"] as? Object
            guard result["protocolVersion"] as? Int == 1,
                  session.sessionID.isEmpty || capabilities?["loadSession"] as? Bool == true else {
                throw DeckError("This \(account.provider.name) CLI doesn’t support the required session protocol.")
            }
            supportsImages = (capabilities?["promptCapabilities"] as? Object)?["image"] as? Bool == true
        }
    }

    func release() async {
        guard let client, connected, !working, !starting, permissions.isEmpty else { return }
        connected = false
        if isCodex { _ = try? await client.request("thread/unsubscribe", ["threadId": providerID], timeout: 4) }
        disconnect(client)
        messages.removeAll()
        tools.removeAll()
        checklist = nil
        planNote = nil
        streamID = nil
    }

    private func disconnect(_ bridge: ProviderRPC) {
        client = nil
        bridge.close()
        turnID = nil
        working = false
        permissions.removeAll()
    }

    private func configureAntigravity(_ bridge: ProviderRPC, response: Object) async throws {
        guard let options = session.options, options.isConfigured else { return }
        let config = response["configOptions"] as? [Object] ?? []
        let arguments = try options.arguments(for: .antigravity, prompt: "")
        let model = arguments.first == "--model" ? arguments[1] : ""
        let values = [("model", model), ("thought_level", options.effort?.rawValue ?? "")]
        for (category, value) in values where !value.isEmpty {
            guard let id = config.first(where: {
                $0["category"] as? String == category || $0["id"] as? String == category
            })?["id"] as? String else {
                throw DeckError("This Antigravity CLI doesn’t provide the selected \(category == "model" ? "model" : "effort") through ACP.")
            }
            _ = try await bridge.request("session/set_config_option", [
                "sessionId": session.sessionID, "configId": id, "value": value
            ])
        }
    }

    func send(steer: Bool = false) async {
        guard let client, connected, !starting,
              !working || (isCodex && steer && turnID != nil) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = images
        guard (!text.isEmpty || !attached.isEmpty), attached.isEmpty || supportsImages else { return }
        starting = true
        working = true
        error = nil
        streamID = nil
        let outgoing = draft
        let entry = UUID().uuidString
        let display = attached.isEmpty ? outgoing : ([outgoing] + attached.map { "Attached image: \($0.name)" })
            .filter { !$0.isEmpty }.joined(separator: "\n")
        messages.append(Entry(id: entry, author: "You", text: display))
        draft = ""
        do {
            if isCodex {
                var content: [Object] = text.isEmpty ? [] : [["type": "text", "text": outgoing, "text_elements": [Object]()]]
                content += attached.map { ["type": "image", "url": "data:image/jpeg;base64," + $0.base64] }
                var parameters: Object = ["threadId": providerID, "input": content]
                if steer { parameters["expectedTurnId"] = turnID }
                let result = try await client.request(steer ? "turn/steer" : "turn/start", parameters)
                if !steer, let turn = result["turn"] as? Object, let id = turn["id"] as? String,
                   id != completedTurnID && turn["status"] as? String == "inProgress" {
                    turnID = id
                }
            } else {
                var content: [Object] = text.isEmpty ? [] : [["type": "text", "text": outgoing]]
                content += attached.map { ["type": "image", "mimeType": "image/jpeg", "data": $0.base64] }
                _ = try await client.request("session/prompt", ["sessionId": providerID, "prompt": content], timeout: 86_400)
            }
            images.removeAll { image in attached.contains { $0.id == image.id } }
        } catch {
            if draft.isEmpty { draft = outgoing }
            messages.removeAll { $0.id == entry }
            self.error = error.localizedDescription
        }
        starting = false
        if !isCodex || turnID == nil { working = false }
    }

    func stop() async {
        guard let client, working else { return }
        do {
            if isCodex, let turnID {
                _ = try await client.request("turn/interrupt", ["threadId": providerID, "turnId": turnID])
            } else if !isCodex {
                try client.notify("session/cancel", ["sessionId": providerID])
            }
        } catch { self.error = error.localizedDescription }
    }

    func decide(_ permission: Permission, choice: Permission.Choice) {
        do {
            try client?.reply(to: permission.requestID, result: choice.result)
            permissions.removeAll { $0.id == permission.id }
        } catch { self.error = error.localizedDescription }
    }

    private var providerID: String { URL(string: session.sessionID)?.lastPathComponent ?? session.sessionID }

    private func receive(_ method: String, _ params: Object) {
        let id = params[isCodex ? "threadId" : "sessionId"] as? String
        guard id?.lowercased() == providerID.lowercased() else { return }
        if isCodex {
            let turn = params["turn"] as? Object
            let item = params["item"] as? Object
            let itemID = params["itemId"] as? String ?? item?["id"] as? String
            switch method {
            case "turn/started":
                turnID = turn?["id"] as? String
                working = true
            case "turn/completed":
                completedTurnID = turn?["id"] as? String
                turnID = nil
                working = false
                permissions.removeAll()
                if let failure = (turn?["error"] as? Object)?["message"] as? String { error = failure }
            case "turn/plan/updated":
                if let plan = SessionChecklistItem.decode(params["plan"], textKey: "step") {
                    checklist = plan
                    planNote = params["explanation"] as? String
                }
            case "item/plan/delta":
                if let itemID, let delta = params["delta"] as? String { append(delta, to: itemID, author: "Codex plan") }
            case "item/commandExecution/outputDelta":
                if let itemID, let delta = params["delta"] as? String,
                   let index = tools.firstIndex(where: { $0.id == itemID }) {
                    tools[index].output = String(((tools[index].output ?? "") + delta).suffix(8_000))
                }
            case "item/agentMessage/delta":
                if let itemID, let delta = params["delta"] as? String { append(delta, to: itemID, author: "Codex") }
            case "item/completed", "item/started":
                if let item, let itemID, let type = item["type"] as? String {
                    if type == "agentMessage", method == "item/completed", let text = item["text"] as? String {
                        messages.removeAll { $0.id == itemID && $0.text.isEmpty }
                        if let index = messages.firstIndex(where: { $0.id == itemID }) { messages[index].text = text }
                        else { append(text, to: itemID, author: "Codex") }
                    } else if type == "plan", method == "item/completed", let text = item["text"] as? String {
                        if let index = messages.firstIndex(where: { $0.id == itemID }) { messages[index].text = text }
                        else { append(text, to: itemID, author: "Codex plan") }
                    } else if ["commandExecution", "fileChange", "mcpToolCall", "collabAgentToolCall", "collabToolCall"].contains(type) {
                        if type == "fileChange", let changes = item["changes"] as? [Object] {
                            filePaths[itemID] = changes.compactMap { $0["path"] as? String }
                        }
                        let kind = type == "collabAgentToolCall" ? "Subagent" : SessionWork.toolKind(type)
                        let files = filePaths[itemID]?.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                        updateTool(id: itemID, title: item["command"] as? String ?? files ?? item["tool"] as? String ?? kind,
                                   state: item["status"] as? String ?? (method == "item/started" ? "Running" : "Completed"),
                                   kind: kind, output: item["aggregatedOutput"] as? String, durationMs: item["durationMs"] as? Int)
                        if let children = item["agentsStates"] as? [String: Object] {
                            for (id, child) in children {
                                updateTool(id: id, title: child["nickname"] as? String, state: child["status"] as? String, kind: "Subagent")
                            }
                        }
                    }
                }
            case "serverRequest/resolved":
                if let id = params["requestId"] { permissions.removeAll { String(describing: $0.requestID) == String(describing: id) } }
            default: break
            }
        } else if method == "session/update", let update = params["update"] as? Object {
            switch update["sessionUpdate"] as? String {
            case "user_message_chunk", "agent_message_chunk":
                guard let content = update["content"] as? Object, let text = content["text"] as? String else { return }
                let author = update["sessionUpdate"] as? String == "user_message_chunk" ? "You" : session.account.provider.name
                if author == "You" && working { return }
                if streamID == nil || messages.last?.author != author { streamID = UUID().uuidString }
                if let streamID { append(text, to: streamID, author: author) }
            case "plan":
                if let plan = SessionChecklistItem.decode(update["entries"], textKey: "content") { checklist = plan }
            case "tool_call", "tool_call_update":
                if let id = update["toolCallId"] as? String {
                    if update["sessionUpdate"] as? String == "tool_call" { streamID = nil }
                    let previous = tools.first { $0.id == id }
                    if let work = SessionWork.acp(update, previous: previous, date: .now) { saveTool(work) }
                }
            default: break
            }
        }
    }

    private func append(_ delta: String, to id: String, author: String) {
        if let index = messages.firstIndex(where: { $0.id == id }) { messages[index].text += delta }
        else { messages.append(Entry(id: id, author: author, text: delta)) }
    }

    private func updateTool(id: String, title: String?, state: String?, kind: String, output: String? = nil, durationMs: Int? = nil) {
        let previous = tools.first { $0.id == id }
        let date = Date.now
        saveTool(SessionWork(id: id, title: title ?? previous?.title ?? kind, kind: kind,
            state: state ?? previous?.state ?? "", updated: date, started: previous?.started ?? date,
            output: output.map { String($0.suffix(8_000)) } ?? previous?.output,
            durationMs: durationMs ?? previous?.durationMs))
    }

    private func saveTool(_ work: SessionWork) {
        if let index = tools.firstIndex(where: { $0.id == work.id }) {
            tools[index] = work
        } else {
            tools.insert(work, at: 0)
            if tools.count > 120 { tools.removeLast() }
        }
    }

    private func receiveRequest(_ method: String, _ params: Object, _ id: Any) {
        let sessionID = params[isCodex ? "threadId" : "sessionId"] as? String
        guard sessionID?.lowercased() == providerID.lowercased() else { client?.reject(id); return }
        if isCodex, ["item/commandExecution/requestApproval", "item/fileChange/requestApproval"].contains(method) {
            let fileChange = method.contains("fileChange")
            let itemID = params["itemId"] as? String ?? ""
            let network = (params["networkApprovalContext"] as? Object)?["host"] as? String
            let command = params["command"] as? String
            let paths = filePaths[itemID] ?? []
            let canAllow = fileChange ? !paths.isEmpty && params["grantRoot"] as? String == nil : command != nil || network != nil
            let options = canAllow ? [("accept", "Allow once"), ("decline", "Deny")] : [("decline", "Deny")]
            let choices = options.map { Permission.Choice(id: $0.0, title: $0.1, result: ["decision": $0.0]) }
            let details = [command, network.map { "Network host \($0)" }, params["cwd"] as? String,
                           params["reason"] as? String].compactMap { $0 } + paths
            permissions.append(Permission(requestID: id,
                title: fileChange ? "File change approval" : "Command approval",
                details: details.joined(separator: "\n"), choices: choices))
        } else if !isCodex, method == "session/request_permission" {
            let tool = params["toolCall"] as? Object
            var choices = (params["options"] as? [Object] ?? []).compactMap { option -> Permission.Choice? in
                guard let id = option["optionId"] as? String, let kind = option["kind"] as? String,
                      ["allow_once", "reject_once"].contains(kind) else { return nil }
                return Permission.Choice(id: id, title: option["name"] as? String ?? kind,
                    result: ["outcome": ["outcome": "selected", "optionId": id]])
            }
            choices.append(Permission.Choice(id: "cancel", title: "Cancel", result: ["outcome": ["outcome": "cancelled"]]))
            let details = tool?["rawInput"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .fragmentsAllowed]) }
                .flatMap { String(data: $0, encoding: .utf8) } ?? ""
            permissions.append(Permission(requestID: id, title: tool?["title"] as? String ?? "Tool permission",
                                          details: details, choices: choices))
        } else {
            client?.reject(id)
            error = "This provider request requires its native app: \(method)."
        }
    }
}
