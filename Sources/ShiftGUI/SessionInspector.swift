import ShiftCore
import SwiftUI

struct SessionBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("Back", systemImage: "chevron.left") }
            .keyboardShortcut("[", modifiers: .command)
            .help("Return to the previous view")
    }
}

struct SessionInspector: View {
    @ObservedObject var controls: SessionControls
    let demo: Bool
    let back: () -> Void
    let handoff: () -> Void
    private var session: Handoff { controls.session }
    @State private var showActivity = false
    @State private var reader: ActivityReader?
    @State private var remoteCanReply = false
    @State private var activity = SessionActivity()
    @State private var connecting = true
    @State private var relaunch = 0
    @State private var sending = false
    @State private var followLatest = true
    @State private var message: String?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                transcript
                if showActivity {
                    Divider()
                    activityRail
                }
            }
            Divider()
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rail)
        .task(id: relaunch) {
            if demo { connecting = false; return }
            await connect()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            SessionBackButton(action: back)
            ProviderGlyph(provider: session.account.provider, size: 40)
            VStack(alignment: .leading, spacing: 5) {
                Text(session.title).font(.title3.weight(.semibold)).lineLimit(1).help(session.title)
                Text([session.account.name, session.directory].filter { !$0.isEmpty }.joined(separator: " · "))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(muted).font(.caption)
            }
            Spacer()
            Button {
                Task {
                    do { try await controls.host.perform(.reopen(session)) }
                    catch { problem = error.localizedDescription }
                }
            } label: {
                Label(openLabel, systemImage: "arrow.up.right.square")
            }.disabled(demo)
            Button("Handoff…", action: handoff)
            Button {
                showActivity.toggle()
            } label: { Label("Activity", systemImage: "sidebar.right") }
            if controls.connected {
                Menu {
                    Button("Disconnect from session") { Task { await controls.release(); relaunch += 1 } }
                        .disabled(controls.working || !controls.permissions.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Session options")
            }
        }.padding(17)
    }

    private var openLabel: String {
        if controls.host.remote != nil { return "Open on host" }
        if session.account.provider == .claude && Launch.desktopApplication(for: session.account) != nil {
            return "Open profile"
        }
        if session.account.provider == .antigravity && session.desktop { return "Open Antigravity" }
        return session.desktop ? "Open in \(session.account.provider.name)" : "Open in Terminal"
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    let history = controls.connected ? controls.history : activity.messages
                    if connecting && !controls.connected {
                        ProgressView("Reading session…").controlSize(.small).padding(20)
                    } else if history.isEmpty && controls.messages.isEmpty {
                        Text(demo ? "Use live data to open a session." : "No local messages available for this session.")
                            .foregroundStyle(muted).padding(20)
                    }
                    ForEach(history) { row in
                        messageCard(author: row.author, text: row.text, date: row.date)
                    }
                    if controls.connected || history.isEmpty {
                        ForEach(controls.messages) { row in
                            messageCard(author: row.author, text: row.text, date: nil)
                        }
                    }
                    Color.clear.frame(height: 1).id("latest")
                }.padding(17)
            }
            .onChange(of: activity.messages.last?.id) { _, _ in
                if followLatest { proxy.scrollTo("latest", anchor: .bottom) }
            }
            .onChange(of: controls.messages.last?.text) { _, _ in
                if followLatest { proxy.scrollTo("latest", anchor: .bottom) }
            }
            .onChange(of: followLatest) { _, enabled in
                if enabled { proxy.scrollTo("latest", anchor: .bottom) }
            }
        }.background(ink)
    }

    private func messageCard(author: String, text: String, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(author).font(.subheadline.weight(.semibold))
                    .foregroundStyle(author == "You" ? mint : session.account.provider.tint)
                Spacer()
                if let date { Text(date, style: .time).font(.caption).foregroundStyle(muted) }
            }
            if author == "You" {
                Text(text).font(.body).lineSpacing(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ChatMarkdown(source: text)
            }
        }
        .padding(14).background(author == "You" ? mint.opacity(0.08) : panel,
                                 in: RoundedRectangle(cornerRadius: 10))
    }

    private var activityRail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Activity").font(.headline)
                    Spacer()
                    Button { relaunch += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(demo || connecting).help("Reconnect and refresh")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(controls.connected ? (controls.working ? "Running" : "Ready") : connecting ? "Connecting…" : activity.status).font(.subheadline.weight(.semibold))
                    if let updated = activity.updated {
                        Text(updated, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.caption).foregroundStyle(muted)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel, in: RoundedRectangle(cornerRadius: 8))
                Toggle("Follow latest message", isOn: $followLatest).toggleStyle(.switch).controlSize(.small)
                let children = activity.work.filter { $0.kind == "Subagent" }
                let tasks = activity.work.filter { $0.kind != "Subagent" }
                if !children.isEmpty { workList("Subagents", children) }
                if !tasks.isEmpty { workList("Tasks and tools", tasks) }
                ForEach(controls.tools.prefix(30)) { tool in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tool.author).font(.caption).lineLimit(3).help(tool.author)
                        Text(tool.text).font(.caption2).foregroundStyle(muted)
                    }
                }
                if !connecting && activity.work.isEmpty {
                    Text("No task activity in the available records.").font(.caption).foregroundStyle(muted)
                }
            }.padding(15)
        }.frame(width: 248)
    }

    private func workList(_ title: String, _ items: [SessionWork]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(items.prefix(30)) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.caption.weight(.medium)).lineLimit(3).help(item.title)
                    Text(item.state).font(.caption2)
                        .foregroundStyle(["Active recently", "Running", "In Progress"].contains(item.state) ? mint : muted)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let issue = controls.error ?? problem { Text(issue).foregroundStyle(.orange).font(.caption).textSelection(.enabled) }
            if let message { Text(message).foregroundStyle(mint).font(.caption) }
            if controls.connected {
                if !controls.permissions.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(controls.permissions) { permission in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(permission.title).font(.subheadline.weight(.semibold))
                                    if !permission.details.isEmpty {
                                        Text(permission.details).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                    }
                                    HStack {
                                        ForEach(permission.choices) { choice in
                                            Button(choice.title) { controls.decide(permission, choice: choice) }
                                        }
                                    }
                                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(panel, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.frame(maxHeight: 175)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    draftEditor()
                    if controls.working {
                        Button("Stop") { Task { await controls.stop() } }
                            .disabled(session.account.provider == .codex && controls.turnID == nil)
                        if controls.turnID != nil {
                            Button("Steer") { Task { await controls.send(steer: true) } }
                                .disabled(draftEmpty)
                        }
                    } else {
                        Button("Send") { Task { await controls.send() } }
                            .buttonStyle(DeckPrimaryButton()).keyboardShortcut(.return, modifiers: .command)
                            .disabled(draftEmpty)
                    }
                }
            } else if !connecting || controls.available {
                if (reader?.reply != nil || remoteCanReply) {
                    HStack(alignment: .bottom, spacing: 10) {
                        draftEditor()
                        Button(sending ? "Sending…" : session.account.provider == .codex ? "Queue follow-up" : "Send follow-up") { send() }
                            .disabled(sending || draftEmpty)
                    }
                }
                if controls.available && !demo {
                    HStack {
                        Text(session.account.provider == .codex
                             ? "Connect to send, steer, stop, and review approvals. If another app owns the thread, release it there first."
                             : "Exit any running copy in Antigravity CLI before resuming it here.")
                            .font(.caption).foregroundStyle(muted)
                        Spacer()
                        Button(controls.connecting ? "Connecting…" : "Control here") {
                            controls.history = session.account.provider == .codex ? activity.messages : []
                            Task {
                                do { try await controls.connect() }
                                catch { controls.error = error.localizedDescription }
                            }
                        }.disabled(controls.connecting).buttonStyle(DeckPrimaryButton())
                    }
                } else if (reader?.reply == nil && !remoteCanReply) {
                    Text("Use \(openLabel) to send messages and review approvals for this session.")
                        .font(.caption).foregroundStyle(muted)
                }
            }

        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var draftEmpty: Bool { controls.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func draftEditor() -> some View {
        TextEditor(text: $controls.draft).font(.body).frame(height: 58)
            .padding(4).background(ink, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("Message \(session.account.provider.name)")
    }

    private func connect() async {
        connecting = true
        problem = nil
        do {
            let session = self.session
            if controls.host.remote != nil {
                repeat {
                    let remote: HostActivity = try await controls.host.call(.activity(session))
                    guard !Task.isCancelled else { return }
                    activity = remote.activity
                    remoteCanReply = remote.canReply
                    connecting = false
                    try await Task.sleep(for: .seconds(7))
                } while !Task.isCancelled
                return
            }
            let source = try await Task.detached { try ActivityReader.connect(session) }.value
            guard !Task.isCancelled else { return }
            reader = source
            let interval: Double = session.account.provider == .muse ? 15 : 4
            repeat {
                do {
                    let snapshot = try await Task.detached { try source.read() }.value
                    guard !Task.isCancelled else { return }
                    activity = snapshot
                    connecting = false
                } catch {
                    connecting = false
                    problem = error.localizedDescription
                    return
                }
                try await Task.sleep(for: .seconds(interval))
            } while !Task.isCancelled
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            connecting = false
            problem = error.localizedDescription
        }
    }

    private func send() {
        guard !sending else { return }
        let text = controls.draft
        sending = true
        problem = nil
        message = nil
        Task {
            defer { sending = false }
            do {
                if let reader { try await Task.detached { try reader.send(text) }.value }
                else { try await controls.host.perform(.reply(session, text: text)) }
                if controls.draft == text { controls.draft = "" }
                message = session.account.provider == .codex ? "Follow-up queued." : "Follow-up sent."
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
