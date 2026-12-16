import AppKit
import ShiftCore
import SwiftUI

struct ProjectInput: View {
    @ObservedObject var model: Dashboard
    @Binding var path: String
    @State private var browsing = false

    var body: some View {
        HStack(spacing: 7) {
            TextField("Project folder on \(model.hostName)", text: $path)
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
                if model.remote != nil {
                    browsing = true
                } else {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let folder = panel.url { choose(folder.path) }
                }
            }
        }.sheet(isPresented: $browsing) {
            HostFilePicker(host: model.host, hostName: model.hostName, initialPath: path, mode: .directory, choose: choose)
        }
    }

    private func choose(_ folder: String) {
        path = folder
        model.save { $0.remember(folder) }
    }
}

struct HostFilePicker: View {
    enum Mode { case directory, markdown, application }

    let host: HostAccess
    let hostName: String
    let initialPath: String
    let mode: Mode
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folder: HostFolder?
    @State private var target = ""
    @State private var path = ""
    @State private var selected: String?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Browse \(hostName)", mode == .directory ? "Choose a workspace folder." : "Choose a file on the host.")
            HStack {
                Button("Parent", systemImage: "arrow.up") { if let parent = folder?.parent { target = parent } }
                    .disabled(folder?.parent == nil)
                TextField("Folder path", text: $path).textFieldStyle(.roundedBorder)
                    .onSubmit { target = path }
                Button("Go") { target = path }
            }
            if let problem { Text(problem).foregroundStyle(.orange).font(.caption) }
            List(selection: $selected) {
                ForEach(folder?.entries.filter { $0.directory || mode == .markdown && canChoose($0) } ?? []) { entry in
                    Label(entry.name, systemImage: entry.directory ? "folder" : "doc.text")
                        .tag(entry.path)
                        .onTapGesture(count: 2) {
                            if mode != .directory && canChoose(entry) { finish(entry.path) }
                            else if entry.directory { target = entry.path }
                        }
                }
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                if let selectedEntry, selectedEntry.directory && !(mode == .application && canChoose(selectedEntry)) {
                    Button("Open Folder") { target = selectedEntry.path }
                }
                Button(mode == .directory ? "Choose Folder" : "Choose") {
                    if let result { finish(result) }
                }.buttonStyle(DeckPrimaryButton()).disabled(result == nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 530)
        .background(rail)
        .onAppear { target = initialPath }
        .task(id: target) { await loadFolder() }
    }

    private var selectedEntry: HostFolder.Entry? { folder?.entries.first { $0.path == selected } }
    private var result: String? {
        if let selectedEntry, canChoose(selectedEntry) { return selectedEntry.path }
        return mode == .directory ? folder?.path : nil
    }

    private func canChoose(_ entry: HostFolder.Entry) -> Bool {
        switch mode {
        case .directory: entry.directory && !entry.path.hasSuffix(".app")
        case .markdown: !entry.directory && ["md", "markdown", "txt"].contains(URL(fileURLWithPath: entry.path).pathExtension.lowercased())
        case .application: entry.directory && entry.path.hasSuffix(".app")
        }
    }

    private func loadFolder() async {
        do {
            let next: HostFolder = try await host.call(.folder(target))
            guard !Task.isCancelled else { return }
            folder = next
            path = next.path
            selected = nil
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }

    private func finish(_ path: String) {
        choose(path)
        dismiss()
    }
}
