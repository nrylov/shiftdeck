import ShiftCore
import SwiftUI

struct SessionProgressView: View {
    let items: [SessionChecklistItem]
    var note: String?
    let work: [SessionWork]
    @State private var expanded = true

    private var running: [SessionWork] { work.filter(\.isActive) }

    var body: some View {
        if !items.isEmpty || !running.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if let note, !note.isEmpty {
                            ChatMarkdown(source: note).foregroundStyle(muted)
                        }
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            Label(item.isActive ? item.activeText ?? item.text : item.text, systemImage: icon(item))
                                .font(.caption.weight(item.isActive ? .semibold : .regular))
                                .foregroundStyle(item.isActive ? mint : item.isComplete ? muted : .primary)
                                .accessibilityValue(accessibleState(item))
                        }
                        ForEach(running.prefix(12)) { item in
                            Label(item.title, systemImage: item.kind == "Subagent" ? "person.2" : "bolt.horizontal")
                                .font(.caption).foregroundStyle(muted).lineLimit(1).help(item.title)
                                .accessibilityValue(item.state)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: min(138, CGFloat(items.count + min(running.count, 12)) * 22 + (note?.isEmpty == false ? 56 : 12)))
            } label: {
                HStack(spacing: 8) {
                    if !items.isEmpty {
                        Label("Plan · \(items.filter(\.isComplete).count) of \(items.count) complete", systemImage: "checklist")
                    }
                    if !running.isEmpty {
                        Label("\(running.count) active", systemImage: "bolt.horizontal")
                    }
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 15)
            .padding(.top, 9)
            .padding(.bottom, 4)
        }
    }

    private func icon(_ item: SessionChecklistItem) -> String {
        if item.isComplete { return "checkmark.circle.fill" }
        if item.isActive { return "circle.lefthalf.filled" }
        if item.status == "cancelled" { return "minus.circle" }
        if item.status == "failed" { return "exclamationmark.circle" }
        return "circle"
    }

    private func accessibleState(_ item: SessionChecklistItem) -> String {
        item.isActive ? "In progress" : item.status.capitalized
    }
}
