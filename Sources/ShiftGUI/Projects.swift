import AppKit
import ShiftCore
import SwiftUI

struct ProjectInput: View {
    @ObservedObject var model: Dashboard
    @Binding var path: String

    var body: some View {
        HStack(spacing: 7) {
            TextField("Project folder on \(Host.current().localizedName ?? "this Mac")", text: $path)
                .textFieldStyle(.roundedBorder).help(path)
            if !model.deck.projects.isEmpty {
                Menu("Projects") {
                    ForEach(model.deck.projects.prefix(24)) { project in
                        Button(project.name + "  ·  " + (project.path as NSString).deletingLastPathComponent) {
                            path = project.path
                        }
                    }
                }.fixedSize()
            }
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                if panel.runModal() == .OK, let folder = panel.url {
                    path = folder.path
                    model.save { $0.remember(folder.path) }
                }
            }
        }
    }
}
