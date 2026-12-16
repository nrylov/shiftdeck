import ShiftCore
import SwiftUI

struct SessionInspector: View {
    let session: Handoff
    let demo: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var reader: ActivityReader?
    @State private var activity = SessionActivity()
    @State private var connecting = true
    @State private var relaunch = 0
    @State private var draft = ""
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
                Divider()
                activityRail
            }
            Divider()
            composer
        }
        .frame(minWidth: 770, idealWidth: 1000, minHeight: 560, idealHeight: 690)
        .background(rail)
        .task(id: relaunch) {
            if demo { connecting = false; return }
            await connect()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ProviderGlyph(provider: session.account.provider, size: 40)
            VStack(alignment: .leading, spacing: 5) {
                Text(session.title).font(.title3.weight(.semibold)).lineLimit(1).help(session.title)
                Text([session.account.name, session.directory].filter { !$0.isEmpty }.joined(separator: " · "))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(muted).font(.caption)
            }
            Spacer()
            Button {
                Task {
                    do { try await Launch.reopen(session) }
                    catch { problem = error.localizedDescription }
                }
            } label: {
                Label(openLabel, systemImage: "arrow.up.right.square")
            }.disabled(demo)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(17)
    }

    private var openLabel: String {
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
                    if connecting {
                        ProgressView("Reading session…").controlSize(.small)
                            .padding(20)
                    } else if activity.messages.isEmpty {
                        Text(demo ? "Use live data to inspect a session." : "No local messages available for this session.")
                            .foregroundStyle(muted).padding(20)
                    }
                    ForEach(activity.messages) { row in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(row.author).font(.subheadline.weight(.semibold))
                                    .foregroundStyle(row.author == "You" ? mint : session.account.provider.tint)
                                Spacer()
                                if let time = row.date { Text(time, style: .time).font(.caption).foregroundStyle(muted) }
                            }
                            if row.author == "You" {
                                Text(row.text).font(.body).lineSpacing(3).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ChatMarkdown(source: row.text)
                            }
                        }
                        .padding(14).background(row.author == "You" ? mint.opacity(0.08) : panel,
                                                 in: RoundedRectangle(cornerRadius: 10))
                    }
                    Color.clear.frame(height: 1).id("latest")
                }.padding(17)
            }
            .onChange(of: activity.messages.last?.id) { _, _ in
                if followLatest { proxy.scrollTo("latest", anchor: .bottom) }
            }
            .onChange(of: followLatest) { _, enabled in
                if enabled { proxy.scrollTo("latest", anchor: .bottom) }
            }
        }.background(ink)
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
                    Text(connecting ? "Connecting…" : activity.status).font(.subheadline.weight(.semibold))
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
            if let problem { Text(problem).foregroundStyle(.orange).font(.caption).textSelection(.enabled) }
            if let message { Text(message).foregroundStyle(mint).font(.caption) }
            if reader?.reply != nil {
                HStack(alignment: .bottom, spacing: 12) {
                    TextEditor(text: $draft).font(.body).frame(height: 54)
                        .padding(4).background(ink, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Follow-up message")
                    Button(sending ? "Queueing…" : "Queue follow-up") { send() }
                        .buttonStyle(DeckPrimaryButton()).keyboardShortcut(.return, modifiers: .command)
                        .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("Queues a message in the existing provider session. Review approvals in the provider app.")
                    .font(.caption).foregroundStyle(muted)
            } else if !connecting {
                Text("Use \(openLabel) to reply or approve actions for this session.")
                    .font(.caption).foregroundStyle(muted)
            }
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func connect() async {
        connecting = true
        problem = nil
        do {
            let session = self.session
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
        guard !sending, let reader else { return }
        let text = draft
        sending = true
        problem = nil
        message = nil
        Task {
            defer { sending = false }
            do {
                try await Task.detached { try reader.send(text) }.value
                if draft == text { draft = "" }
                message = "Follow-up queued."
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
