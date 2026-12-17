import ShiftCore
import SwiftUI

struct MuseSessionView: View {
    @ObservedObject var conversation: MuseConversation
    let demo: Bool
    let back: () -> Void
    let handoff: () -> Void
    @State private var showActivity = false
    @State private var follow = true
    @State private var providerModels: [AgentModel] = []

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                transcript
                if showActivity {
                    Divider()
                    sidebar
                }
            }
            Divider()
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rail)
        .task {
            guard !demo else { return }
            while !Task.isCancelled {
                if !conversation.connected { await conversation.inspectSaved() }
                try? await Task.sleep(for: .seconds(6))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SessionBackButton(action: back)
            ProviderGlyph(provider: .muse, size: 39)
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.session.title).font(.title3.weight(.semibold)).lineLimit(1)
                Text(conversation.session.directory.isEmpty ? "Muse Code" : conversation.session.directory)
                    .font(.caption).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if !conversation.terminalOnly {
                Button {
                    Task {
                        do {
                            var session = conversation.session
                            session.attachInTerminal = conversation.connected || session.attachInTerminal == true
                            try await conversation.host.perform(.reopen(session))
                        } catch { conversation.error = error.localizedDescription }
                    }
                } label: { Label(conversation.host.remote == nil ? "Open in Terminal" : "Open on host", systemImage: "terminal") }.disabled(demo)
            }
            Button("Handoff…", action: handoff)
            Button { showActivity.toggle() } label: { Label("Activity", systemImage: "sidebar.right") }
        }.padding(16)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    if conversation.items.isEmpty && conversation.history.isEmpty {
                        Text(conversation.connecting ? "Connecting to Muse…" : "No messages yet.")
                            .foregroundStyle(muted).padding(18)
                    }
                    if conversation.items.isEmpty {
                        ForEach(conversation.history) { message in
                            messageCard(author: message.author, text: message.text)
                        }
                    } else {
                        ForEach(conversation.items) { item in
                            if item.isMessage {
                                messageCard(author: item.kind == "userMessage" ? "You" : "Muse", text: item.text)
                            } else {
                                MuseToolRow(item: item, conversation: conversation)
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(16)
            }
            .onChange(of: conversation.items.last?.id) { _, _ in
                if follow { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: conversation.items.last?.text.count) { _, _ in
                if follow { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: conversation.history.last?.id) { _, _ in
                if follow { proxy.scrollTo("end", anchor: .bottom) }
            }
        }.background(ink)
    }

    private func messageCard(author: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(author).font(.subheadline.weight(.semibold))
                .foregroundStyle(author == "You" ? mint : Provider.muse.tint)
            if author == "You" {
                Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ChatMarkdown(source: text)
            }
        }.padding(13).background(author == "You" ? mint.opacity(0.075) : panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Text("Session").font(.headline)
                Text(conversation.connecting ? "Connecting…" : conversation.status)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(mint)
                if conversation.connected {
                    Menu(conversation.currentModel ?? "Change model") {
                        ForEach(providerModels.isEmpty ? AgentModel.presets(for: .muse) : providerModels) { model in
                            Button(model.name) { Task { await conversation.changeModel(model.id) } }
                        }
                    }.disabled(conversation.turnID != nil).task {
                        let account = conversation.session.account
                        if let models = try? await conversation.host.call(.models(account), as: [AgentModel].self) {
                            providerModels = models
                        }
                    }
                    Picker("Effort", selection: $conversation.effort) {
                        Text("Provider default").tag(nil as Effort?)
                        ForEach(Effort.supported(by: .muse), id: \.self) { effort in
                            Text(effort.label).tag(Optional(effort))
                        }
                    }
                }
                Toggle("Follow replies", isOn: $follow).toggleStyle(.switch).controlSize(.small)
                statusList("Subagents", conversation.workers)
                statusList("Tasks", conversation.tasks)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(width: 218)
    }

    @ViewBuilder
    private func statusList(_ title: String, _ rows: [String]) -> some View {
        if !rows.isEmpty {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(Array(rows.prefix(24).enumerated()), id: \.offset) { _, value in
                Text(value).font(.caption).lineLimit(3).help(value)
                    .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let problem = conversation.error { Text(problem).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if conversation.connected {
                if !conversation.approvals.isEmpty || !conversation.questions.isEmpty {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(conversation.approvals) { approval in
                                MuseApprovalCard(approval: approval) { choice in
                                    await conversation.decide(approval, choice: choice)
                                }
                            }
                            ForEach(conversation.questions) { question in
                                MuseQuestionCard(request: question) { answers in
                                    await conversation.answer(question, values: answers)
                                }
                            }
                        }
                    }.frame(maxHeight: 240)
                }
                HStack(alignment: .bottom, spacing: 9) {
                    TextEditor(text: $conversation.draft).font(.body).frame(height: 60)
                        .padding(4).background(ink, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Message Muse")
                    if conversation.turnID != nil {
                        Button("Stop") { Task { await conversation.interrupt() } }
                        Button("Steer") { Task { await conversation.send(steer: true) } }
                            .disabled(!canSend)
                    }
                    Button(conversation.turnID == nil ? "Send" : "Queue") { Task { await conversation.send() } }
                        .buttonStyle(DeckPrimaryButton()).keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSend)
                }
            } else {
                HStack {
                    Text(conversation.terminalOnly
                        ? "Exit this session in Muse’s terminal, then resume it here."
                        : "Connect to send messages and manage this Muse session.")
                        .font(.caption).foregroundStyle(muted)
                    Spacer()
                    Button(conversation.connecting ? "Connecting…" : "Resume here") {
                        Task {
                            do { try await conversation.connect() }
                            catch { conversation.error = error.localizedDescription }
                        }
                    }.buttonStyle(DeckPrimaryButton()).disabled(demo || conversation.connecting)
                }
            }
        }.padding(14)
    }

    private var canSend: Bool {
        !conversation.working && !conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private struct MuseToolRow: View {
    let item: MuseItem
    @ObservedObject var conversation: MuseConversation
    @State private var fullOutput: String?

    var body: some View {
        DisclosureGroup {
            if !item.text.isEmpty { Text(item.text).font(.caption).textSelection(.enabled).padding(.top, 4) }
            if let output = fullOutput ?? (item.output.isEmpty ? nil : item.output) { ChatCodeBlock(code: output) }
            if item.outputReference != nil && fullOutput == nil && conversation.connected {
                Button("Load tool output") {
                    Task {
                        do { fullOutput = try await conversation.output(for: item) }
                        catch { conversation.error = error.localizedDescription }
                    }
                }.controlSize(.small)
            }
        } label: {
            HStack {
                Label(item.title, systemImage: item.kind == "subagent" ? "person.2" : "wrench")
                    .foregroundStyle(muted).lineLimit(1)
                Spacer()
                Text(item.status.capitalized).foregroundStyle(muted)
            }.font(.caption)
        }.padding(9).background(panel, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct MuseApprovalCard: View {
    let approval: MuseApproval
    let choose: (MuseApproval.Choice) async -> Void
    @State private var waiting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Muse requests approval", systemImage: "hand.raised").font(.headline).foregroundStyle(.orange)
            Text(approval.label).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            if !approval.details.isEmpty {
                DisclosureGroup("Request details") {
                    Text(approval.details).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.font(.caption)
            }
            HStack {
                ForEach(approval.choices) { choice in
                    Button(choice.label) {
                        waiting = true
                        Task { await choose(choice); waiting = false }
                    }.disabled(waiting)
                }
            }
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MuseQuestionCard: View {
    let request: MuseQuestionRequest
    let submit: ([MuseClient.Object]) async -> Void
    @State private var selections: [String: Set<String>] = [:]
    @State private var replies: [String: String] = [:]
    @State private var waiting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Muse requests input", systemImage: "questionmark.bubble").font(.headline)
            ForEach(request.questions) { question in
                Text(question.title).font(.subheadline)
                if question.options.isEmpty {
                    TextField("Answer", text: Binding(get: { replies[question.id, default: ""] },
                                                       set: { replies[question.id] = $0 })).textFieldStyle(.roundedBorder)
                } else {
                    ForEach(question.options, id: \.self) { label in
                        Toggle(label, isOn: Binding(get: { selections[question.id, default: []].contains(label) },
                                                     set: { selected in change(question, label, selected: selected) }))
                    }
                }
            }
            Button("Answer") {
                waiting = true
                Task { await submit(answers); waiting = false }
            }.disabled(waiting || !complete)
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .background(mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private var complete: Bool {
        request.questions.allSatisfy { question in
            if question.options.isEmpty { return !replies[question.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let count = selections[question.id, default: []].count
            return count >= question.minSelections && count <= question.maxSelections
        }
    }

    private var answers: [MuseClient.Object] {
        request.questions.map { question in
            var value: MuseClient.Object = ["questionId": question.id]
            let selected = question.options.filter { selections[question.id, default: []].contains($0) }
            if question.options.isEmpty { value["freeText"] = replies[question.id] }
            else if question.multiple { value["selectedLabels"] = selected }
            else { value["selectedLabel"] = selected.first }
            return value
        }
    }

    private func change(_ question: MuseQuestionRequest.Question, _ label: String, selected: Bool) {
        if !selected { selections[question.id, default: []].remove(label) }
        else if !question.multiple { selections[question.id] = [label] }
        else if selections[question.id, default: []].count < question.maxSelections { selections[question.id, default: []].insert(label) }
    }
}
