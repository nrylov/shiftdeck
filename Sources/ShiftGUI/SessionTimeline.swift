import AppKit
import ShiftCore
import SwiftUI

struct TimelineEvent: Identifiable {
    enum Content {
        case message(SessionMessage)
        case activity(SessionWork)
    }

    let content: Content

    init(_ message: SessionMessage) { content = .message(message) }
    init(_ work: SessionWork) { content = .activity(work) }

    var id: String {
        switch content {
        case .message(let row): "message:" + row.id
        case .activity(let row): "activity:" + row.id
        }
    }

    var date: Date? {
        switch content {
        case .message(let row): row.date
        case .activity(let row): row.started ?? row.updated
        }
    }

    static func history(_ messages: [SessionMessage], _ work: [SessionWork]) -> [Self] {
        let events = messages.map(Self.init) + work.filter { $0.started != nil || $0.updated != nil }.map(Self.init)
        guard messages.allSatisfy({ $0.date != nil }) else { return events }
        return events.enumerated().sorted {
            let lhs = $0.element.date ?? .distantPast
            let rhs = $1.element.date ?? .distantPast
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map(\.element)
    }
}

struct SessionTimeline: View {
    private struct Row: Identifiable {
        let id: String
        var message: SessionMessage?
        var activities: [SessionWork] = []
        var authorHeading = false
    }

    let events: [TimelineEvent]
    let tint: Color
    let emptyLabel: String
    let loading: Bool
    @Binding var follow: Bool
    var outputLoader: ((String) async throws -> String)?
    var hasOutput: (String) -> Bool = { _ in false }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var matchingEvents: [TimelineEvent] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searching, !term.isEmpty else { return events }
        return events.filter { event in
            switch event.content {
            case .message(let message):
                return message.text.localizedCaseInsensitiveContains(term)
            case .activity(let work):
                return work.title.localizedCaseInsensitiveContains(term)
                    || work.detail?.localizedCaseInsensitiveContains(term) == true
            }
        }
    }

    private var rows: [Row] {
        var rows: [Row] = []
        var author: String?
        for event in matchingEvents {
            switch event.content {
            case .message(let message):
                guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                rows.append(Row(id: event.id, message: message, authorHeading: message.author != author || message.author == "You"))
                author = message.author
            case .activity(let work):
                if let last = rows.indices.last, rows[last].activities.last?.kind == work.kind {
                    rows[last].activities.append(work)
                } else {
                    rows.append(Row(id: event.id, activities: [work]))
                }
            }
        }
        return rows
    }

    private var tail: String {
        guard let event = events.last else { return "" }
        switch event.content {
        case .message(let message): return event.id + String(message.text.utf8.count)
        case .activity(let work): return event.id + work.state
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if searching { searchBar }
            transcript
        }
        .background(ink)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if events.isEmpty {
                        if loading {
                            ProgressView(emptyLabel).controlSize(.small)
                        } else {
                            Text(emptyLabel).foregroundStyle(muted)
                        }
                    }
                    if searching && !query.isEmpty && matchingEvents.isEmpty {
                        Text("No matches in the loaded history.").foregroundStyle(muted)
                    }
                    ForEach(rows) { row in
                        if let message = row.message {
                            messageLine(message, heading: row.authorHeading)
                        } else {
                            activityGroup(row.activities)
                                .padding(.leading, 18)
                        }
                    }
                    Color.clear.frame(height: 1).id("timeline-bottom")
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: tail) { _, _ in if follow && !searching { proxy.scrollTo("timeline-bottom", anchor: .bottom) } }
            .onChange(of: follow) { _, enabled in
                if enabled && !searching {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        proxy.scrollTo("timeline-bottom", anchor: .bottom)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !searching && !follow && !events.isEmpty {
                    Button { follow = true } label: { Label("Jump to latest", systemImage: "arrow.down") }
                        .padding(12)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !searching && !events.isEmpty {
                    Menu {
                        Button("Find in session…") { searching = true }
                            .keyboardShortcut("f", modifiers: .command)
                        Button("Copy loaded conversation") { copyConversation() }
                    } label: { Image(systemName: "magnifyingglass").padding(5) }
                        .menuStyle(.borderlessButton).fixedSize()
                        .background(rail, in: RoundedRectangle(cornerRadius: 6))
                        .padding(.trailing, 14).padding(.top, 7)
                        .accessibilityLabel("Find or copy the conversation")
                }
            }
        }.background(ink)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(muted)
            TextField("Find in loaded history", text: $query)
                .textFieldStyle(.plain).focused($searchFocused)
            if !query.isEmpty { Text("\(matchingEvents.count) matches").font(.caption).foregroundStyle(muted) }
            Button("Done") { query = ""; searching = false }.keyboardShortcut(.escape, modifiers: [])
        }
        .padding(10)
        .background(rail)
        .onAppear { searchFocused = true }
    }

    private func copyConversation() {
        let text = events.compactMap { event -> String? in
            if case .message(let message) = event.content { return "\(message.author)\n\(message.text)" }
            return nil
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func messageLine(_ message: SessionMessage, heading: Bool) -> some View {
        let user = message.author == "You"
        return VStack(alignment: .leading, spacing: 6) {
            if heading {
                HStack(spacing: 7) {
                    Image(systemName: user ? "person.crop.circle" : "sparkle")
                        .font(.system(size: 11, weight: .semibold))
                    Text(message.author).font(.caption.weight(.semibold))
                    if let date = message.date {
                        Text(date, style: .time).font(.caption2).foregroundStyle(muted)
                    }
                }.foregroundStyle(user ? mint : tint).accessibilityAddTraits(.isHeader)
            }
            if user {
                Text(message.text).textSelection(.enabled)
                    .lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ChatMarkdown(source: message.text)
            }
        }
        .padding(.leading, user ? 12 : 18)
        .padding(.trailing, user ? 12 : 0)
        .padding(.vertical, user ? 10 : 4)
        .background(user ? mint.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .padding(.top, heading ? 12 : 0)
        .padding(.bottom, user ? 5 : 0)
    }

    @ViewBuilder
    private func activityGroup(_ work: [SessionWork]) -> some View {
        if work.count == 1, let item = work.first {
            workRow(item)
        } else if let first = work.first {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(work) { workRow($0) }
                }.padding(.top, 4)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: symbol(first.kind)).foregroundStyle(muted)
                    Text("\(work.count) \(ActivityLabel.plural(first.kind))").fontWeight(.medium)
                    Text(work.prefix(2).map(\.title).joined(separator: " · "))
                        .foregroundStyle(muted).lineLimit(1)
                    Spacer(minLength: 6)
                    if let issue = work.first(where: { ActivityLabel.stateColor($0.state) != muted }) {
                        Text(ActivityLabel.state(issue.state)).foregroundStyle(ActivityLabel.stateColor(issue.state))
                    }
                }.font(.caption)
            }
        }
    }

    private func workRow(_ item: SessionWork) -> some View {
        TimelineWorkRow(item: item, icon: symbol(item.kind),
            load: hasOutput(item.id) ? outputLoader.map { loader in { try await loader(item.id) } } : nil)
    }

    private func symbol(_ kind: String) -> String {
        switch kind {
        case "Command": "terminal"
        case "Edit": "square.and.pencil"
        case "Read": "doc.text"
        case "Subagent": "person.2"
        case "Notice": "info.circle"
        default: "bolt.horizontal"
        }
    }
}

enum ActivityLabel {
    static func plural(_ kind: String) -> String {
        switch kind {
        case "Command": "commands"
        case "Edit": "edits"
        case "Read": "reads"
        case "Subagent": "subagents"
        case "Notice": "notices"
        default: "actions"
        }
    }

    static func state(_ raw: String) -> String {
        switch raw.lowercased().replacingOccurrences(of: "_", with: "") {
        case "inprogress", "in progress", "running", "started": "Running"
        case "done", "completed", "success", "succeeded": "Completed"
        case "failed", "error": "Failed"
        case "timedout", "timed out": "Timed Out"
        case "canceled", "cancelled": "Cancelled"
        case "status unavailable", "": ""
        default: raw.capitalized
        }
    }

    static func stateColor(_ raw: String) -> Color {
        let status = state(raw)
        if ["Running", "In Progress"].contains(status) { return mint }
        if ["Failed", "Cancelled", "Rejected", "Timed Out"].contains(status) { return .orange }
        return muted
    }
}

private struct TimelineWorkRow: View {
    let item: SessionWork
    let icon: String
    let load: (() async throws -> String)?
    @State private var loaded: String?
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        if item.detail?.isEmpty == false || item.output?.isEmpty == false || load != nil {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    if let detail = item.detail, !detail.isEmpty {
                        Text(detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    if let output = loaded ?? item.output, !output.isEmpty { ChatCodeBlock(code: output) }
                    if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
                    if let load, loaded == nil {
                        Button(loading ? "Loading…" : "Load full output") {
                            Task {
                                loading = true
                                defer { loading = false }
                                do { loaded = try await load(); problem = nil }
                                catch { problem = error.localizedDescription }
                            }
                        }.disabled(loading).controlSize(.small)
                    }
                }.padding(.top, 6)
            } label: { label }
        } else {
            label.padding(.leading, 15)
        }
    }

    private var label: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).frame(width: 15).foregroundStyle(muted)
            Text(item.title).lineLimit(1).help(item.title)
            if let added = item.added, let removed = item.removed {
                Text("+\(added)").foregroundStyle(mint)
                Text("−\(removed)").foregroundStyle(.pink)
            }
            Spacer(minLength: 6)
            if let duration = item.durationMs, duration > 0 {
                Text((Double(duration) / 1_000).formatted(.number.precision(.fractionLength(1))) + "s")
                    .monospacedDigit().foregroundStyle(muted)
            }
            let status = ActivityLabel.state(item.state)
            if !status.isEmpty {
                if status == "Completed" {
                    Image(systemName: "checkmark").foregroundStyle(muted).accessibilityLabel("Completed")
                } else {
                    Text(status).foregroundStyle(ActivityLabel.stateColor(item.state))
                }
            }
        }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 3)
    }
}
