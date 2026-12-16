import AppKit
import ShiftCore
import SwiftUI
import UniformTypeIdentifiers

struct SheetFrame<Content: View>: View {
    let title: String
    let subtitle: String
    var width: CGFloat = 550
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heading(title, subtitle)
                content
            }.padding(24)
        }.frame(width: width)
            .frame(minHeight: 300, idealHeight: width > 600 ? 640 : 420, maxHeight: 730)
            .background(rail)
    }
}

struct Compose: View {
    @ObservedObject var model: Dashboard
    let prior: Handoff?
    var queuedTask: DevelopmentTask? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var role: Role = .implementer
    @State private var author: Provider?
    @State private var title = ""
    @State private var folder = ""
    @State private var task = ""
    @State private var notes = ""
    @State private var notesFile: URL?
    @State private var showHandoff = false
    @State private var choice = ""
    @State private var forceSwitch = false
    @State private var surface = "preferred"
    @State private var modelID = ""
    @State private var effort: Effort?
    @State private var working = false
    @State private var error: String?
    @State private var copied = false

    private var recommendation: Route? {
        if let queuedTask, role == queuedTask.role, author == nil {
            return model.deck.taskAssignments()[queuedTask.id]
        }
        return model.deck.route(role, avoiding: author, keeping: prior?.account.id, forceSwitch: forceSwitch)
    }

    private var excludedAuthor: Provider? {
        if role != .reviewer { return nil }
        return author ?? queuedTask.flatMap { model.deck.authorProvider(for: $0) }
    }

    private var account: Account? {
        choice.isEmpty ? recommendation?.account : model.deck.accounts.first {
            $0.id == choice && $0.enabled && $0.provider != excludedAuthor
        }
    }

    private var prompt: String {
        if prior != nil || !notes.isEmpty {
            return Continuation.prompt(task: task, handoff: notes, previousSession: prior?.sessionID ?? "")
        }
        return task
    }

    private var options: SessionOptions { SessionOptions(model: modelID, effort: effort) }

    private var supportsShiftdeck: Bool {
        account.map { [.muse, .codex, .antigravity].contains($0.provider) } ?? false
    }

    private var inShiftdeck: Bool { (supportsShiftdeck && surface == "in-app") || (account?.provider == .muse && surface == "preferred") }

    private var desktop: Bool {
        guard let account else { return false }
        return !inShiftdeck && account.provider.desktop && surface != "terminal"
            && (surface == "desktop" || (!options.isConfigured
                && (account.configDirectory.isEmpty || Launch.desktopApplication(for: account) != nil)))
    }

    var body: some View {
        SheetFrame(title: prior == nil ? "New session" : "Continue work",
                   subtitle: prior.map { "From \($0.title) · \($0.account.name)" }
                   ?? "Choose a project and start a coding session.", width: 700) {
            TextField("Task title", text: $title).textFieldStyle(.roundedBorder)
            ProjectInput(model: model, path: $folder)
            HStack {
                Picker("Role", selection: $role) {
                    ForEach(Role.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                if role == .reviewer {
                    Picker("Author", selection: $author) {
                        Text("Any provider").tag(nil as Provider?)
                        ForEach(Provider.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                }
                Spacer()
                if prior != nil { Toggle("Switch now", isOn: $forceSwitch).toggleStyle(.switch) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(prior == nil ? "Prompt" : "Next task").font(.subheadline.weight(.semibold))
                TextEditor(text: $task).font(.body).frame(height: 75).padding(3)
                    .background(ink, in: RoundedRectangle(cornerRadius: 7))
            }
            DisclosureGroup("Handoff notes", isExpanded: $showHandoff) {
                HStack {
                    Spacer()
                    Button("Copy wrap-up request") {
                        copy("Write a concise Markdown handoff covering these sections. Include exact file paths, decisions, verification results, and the first pending step.\n\n" + Continuation.template)
                    }
                    Button("Load Markdown…") {
                        let picker = NSOpenPanel()
                        picker.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
                        if picker.runModal() == .OK, let url = picker.url {
                            do { notes = try Continuation.readNotes(at: url); notesFile = url }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }
                TextEditor(text: $notes).font(.system(.body, design: .monospaced)).frame(height: 92).padding(3)
                    .background(ink, in: RoundedRectangle(cornerRadius: 7))
                if let notesFile {
                    Text("Loaded from \(notesFile.lastPathComponent)").font(.caption).foregroundStyle(muted)
                        .help(notesFile.path)
                }
            }
            HStack {
                Picker("Account", selection: $choice) {
                    Text(recommendation.map { "Auto · \($0.account.name)" } ?? "Auto · no eligible reading").tag("")
                    ForEach(model.deck.accounts.filter { $0.enabled && $0.provider != excludedAuthor }) {
                        Text($0.name).tag($0.id)
                    }
                }
                Picker("Open in", selection: $surface) {
                    Text("Preferred").tag("preferred")
                    if supportsShiftdeck { Text("Shiftdeck").tag("in-app") }
                    if account?.provider.desktop == true {
                        Text("Desktop").tag("desktop")
                    }
                    Text("Terminal").tag("terminal")
                }.fixedSize()
            }
            if let account {
                AgentModelPicker(account: account, demo: model.demo, modelID: $modelID, effort: $effort)
                    .id(account.id)
            }
            if let account {
                Text(detail(account)).font(.caption).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).foregroundStyle(.orange).font(.caption) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button(copied ? "Copied" : "Copy prompt") { copy(prompt); copied = true }
                    .disabled(task.isEmpty && notes.isEmpty)
                Button(working ? "Opening…" : inShiftdeck ? "Open in Shiftdeck" : desktop ? "Open desktop draft" : "Start in Terminal") { launch() }
                    .buttonStyle(DeckPrimaryButton())
                    .disabled(account == nil || working || folder.isEmpty || (!inShiftdeck && task.isEmpty && notes.isEmpty))
            }
        }.onAppear {
            if let prior {
                role = prior.role
                title = prior.title
                folder = prior.directory
                if account?.provider == prior.account.provider {
                    modelID = prior.options?.model ?? ""
                    effort = prior.options?.effort
                }
                showHandoff = true
            } else if let queuedTask {
                title = queuedTask.title
                task = queuedTask.prompt
                folder = queuedTask.project.path
                role = queuedTask.role
            }
            findNotes()
        }.onChange(of: folder) { _, _ in findNotes() }
            .onChange(of: role) { _, newRole in
            choice = ""
            if newRole == .reviewer && queuedTask == nil { author = prior?.account.provider ?? model.deck.route(.implementer)?.account.provider }
        }
            .onChange(of: author) { _, _ in choice = "" }
            .onChange(of: account?.provider) { previous, next in
                if (surface == "in-app" && !supportsShiftdeck) || (surface == "desktop" && next?.desktop != true) {
                    surface = "preferred"
                }
                if previous != nil && previous != next {
                    modelID = ""
                    effort = nil
                }
            }
            .onChange(of: forceSwitch) { _, _ in choice = "" }
    }

    private func findNotes() {
        guard prior != nil, notes.isEmpty, let source = Continuation.workspaceHandoff(in: folder),
              let content = try? Continuation.readNotes(at: source) else { return }
        notes = content
        notesFile = source
    }

    private func detail(_ account: Account) -> String {
        var notes = [choice.isEmpty ? recommendation?.reason ?? "" : "Manual account selection"]
        if inShiftdeck {
            notes.append("Review the draft and send it in Shiftdeck.")
        } else if desktop {
            notes.append("Confirm the signed-in account in the provider app.")
            if options.isConfigured { notes.append("Set the requested model and effort in the desktop composer before sending.") }
            if let app = Launch.desktopApplication(for: account) {
                notes.append("Opens \(app.deletingPathExtension().lastPathComponent). Select the workspace in its Code tab.")
            } else if account.provider == .antigravity {
                notes.append("Select the workspace in Antigravity.")
            }
            if usesClipboard(account) { notes.append("The prompt will be copied for you to paste.") }
        } else if options.isConfigured {
            notes.append("Terminal applies the selected model and effort.")
        } else if !account.provider.desktop && surface == "desktop" {
            notes.append("\(account.provider.name) opens in Terminal.")
        }
        return notes.filter { !$0.isEmpty }.joined(separator: "  ")
    }

    private func usesClipboard(_ account: Account) -> Bool {
        desktop && (Launch.desktopApplication(for: account) != nil || prompt.utf8.count > 7_000)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func launch() {
        guard let account, !working else { return }
        if model.demo { error = "Switch to live data to launch a real session."; return }
        working = true
        error = nil
        Task {
            defer { working = false }
            var claimed = false
            var opened = false
            do {
                if let queuedTask {
                    try model.write { try $0.claim(queuedTask.id, accountID: account.id, role: role) }
                    claimed = true
                }
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let clipboard = usesClipboard(account)
                let firstWords = String(task.split(whereSeparator: \.isWhitespace).prefix(9).joined(separator: " ").prefix(100))
                let sessionName = name.isEmpty ? (firstWords.isEmpty ? "Untitled session" : firstWords) : name
                let session: Handoff
                if inShiftdeck {
                    let path = (folder as NSString).expandingTildeInPath
                    var isDirectory: ObjCBool = false
                    guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                          isDirectory.boolValue else { throw DeckError("Choose an existing workspace folder.") }
                    _ = try options.arguments(for: account.provider, prompt: prompt)
                    var record = Handoff(account: account, role: role, title: sessionName, directory: path, desktop: false)
                    record.options = options
                    let draft = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "Role: \(role.rawValue)\n\n" + prompt
                    if account.provider == .muse {
                        record.sessionID = MuseClient.newID()
                        record.attachInTerminal = true
                        try await model.newMuse(record, draft: draft)
                        session = record
                    } else {
                        session = try await model.newProvider(record, draft: draft)
                    }
                } else {
                    session = try await Launch.start(account: account, role: role,
                        title: sessionName,
                        prompt: prompt, directory: folder, desktop: desktop, pasteManually: clipboard, options: options)
                }
                opened = true
                if clipboard { copy("Role: \(role.rawValue)\n\n" + prompt) }
                try model.write { deck in
                    deck.remember(folder)
                    deck.handoffs.append(session)
                    if let queuedTask {
                        deck.updateTask(queuedTask.id) {
                            $0.phase = .opened
                            $0.launchedSession = session.id
                            $0.title = session.title
                            $0.role = session.role
                            $0.prompt = task
                            if let project = WorkspaceProject(path: session.directory) { $0.project = project }
                        }
                    }
                }
                model.notice = clipboard ? "Prompt copied" : desktop || inShiftdeck ? "Session draft opened" : "Session opened"
                dismiss()
            } catch {
                if claimed && !opened, let queuedTask {
                    model.save { $0.updateTask(queuedTask.id) { $0.phase = .queued; $0.accountID = nil } }
                }
                self.error = opened ? "The provider opened the session, but Shiftdeck couldn’t save its record." : error.localizedDescription
                if opened && inShiftdeck { dismiss() }
            }
        }
    }

}

struct AccountForm: View {
    @ObservedObject var model: Dashboard
    @State var account: Account
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var signIn: ClaudeConnection?
    @State private var emailHint = ""
    @State private var checking = false

    var body: some View {
        SheetFrame(title: account.provider.name, subtitle: "Configure this subscription profile.") {
            TextField("Display name", text: $account.name).textFieldStyle(.roundedBorder)
            TextField("Plan label", text: $account.plan).textFieldStyle(.roundedBorder)
            TextField("CLI path (automatic if empty)", text: $account.binary).textFieldStyle(.roundedBorder)
            if account.provider == .claude {
                TextField("Claude config directory (default if empty)", text: $account.configDirectory)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    TextField(Launch.desktopApplication(for: account)?.path ?? "Desktop app path (optional)",
                              text: Binding(get: { account.desktopAppPath ?? "" }, set: { account.desktopAppPath = $0 }))
                        .textFieldStyle(.roundedBorder)
                    Button("Choose app…") {
                        let picker = NSOpenPanel()
                        picker.allowedContentTypes = [.applicationBundle]
                        if picker.runModal() == .OK { account.desktopAppPath = picker.url?.path }
                    }
                }
                TextField("Desktop data directory (optional)", text: Binding(get: { account.desktopDataDirectory ?? "" },
                          set: { account.desktopDataDirectory = $0 })).textFieldStyle(.roundedBorder)
                if let app = Launch.desktopApplication(for: account) {
                    Text("Desktop handoffs open \(app.deletingPathExtension().lastPathComponent). CLI usage uses the config directory above.")
                        .font(.caption).foregroundStyle(muted)
                }
            }
            if account.provider == .claude {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Claude Code sign-in").font(.headline)
                        Spacer()
                        Button(checking ? "Checking…" : "Check sign-in") { Task { await checkConnection() } }
                            .disabled(model.demo || checking)
                    }
                    if let signIn {
                        if signIn.signedIn {
                            let summary = [signIn.accountEmail, signIn.plan].compactMap { $0 }.joined(separator: " · ")
                            Text(summary.isEmpty ? "CLI connected" : summary).font(.caption).foregroundStyle(mint)
                        } else {
                            Text("CLI sign-in required for quota polling and sending Remote Control follow-ups.")
                                .font(.caption).foregroundStyle(muted)
                        }
                        if signIn.matchesPrimary {
                            Text("This CLI profile is signed in as the primary account. Use the second account in the browser.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    TextField("Email for browser sign-in (optional)", text: $emailHint).textFieldStyle(.roundedBorder)
                    if account.id == "claude-b" {
                        Text("If your browser opens the primary login, open the sign-in URL from Terminal in a private window and choose your second account.")
                            .font(.caption).foregroundStyle(muted)
                    }
                }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 8))
            }
            Stepper("Stop routing at \(account.ceiling)% used", value: Binding(get: { account.ceiling },
                set: { account.stopAt = $0 }), in: 1...100)
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button(account.provider == .claude ? "Connect Claude Code…" : "Sign in via CLI") {
                    Task {
                        do {
                            try await Launch.signIn(account, email: emailHint.trimmingCharacters(in: .whitespacesAndNewlines))
                            error = nil
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(model.demo)
                Button("Save") {
                    model.save { deck in
                        if account.provider == .claude {
                            if let appPath = account.desktopAppPath, !appPath.isEmpty {
                                let path = (appPath as NSString).expandingTildeInPath
                                guard path.hasPrefix("/"), path.hasSuffix(".app"),
                                      let bundle = Bundle(path: path), bundle.executableURL != nil else {
                                    throw DeckError("Choose an installed macOS application bundle.")
                                }
                            }
                            let path = normalizedProfile(account)
                            if deck.accounts.contains(where: { $0.id != account.id && $0.provider == .claude && normalizedProfile($0) == path }) {
                                throw DeckError("Give each Claude account a different configuration directory.")
                            }
                        }
                        if let index = deck.accounts.firstIndex(where: { $0.id == account.id }) {
                            let old = deck.accounts[index]
                            if old.binary != account.binary || old.configDirectory != account.configDirectory {
                                deck.history[account.id] = nil
                                deck.errors[account.id] = nil
                                deck.lastRefresh = nil
                            }
                            deck.accounts[index] = account
                        }
                    }
                    if model.problem == nil { dismiss() }
                }.buttonStyle(.borderedProminent).tint(mint)
                    .disabled(account.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task { await checkConnection() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkConnection() }
        }
    }

    private func checkConnection() async {
        guard account.provider == .claude, !model.demo, !checking else { return }
        checking = true
        defer { checking = false }
        let current = account
        let primary = current.id == "claude-b" ? model.deck.accounts.first(where: { $0.id == "claude-a" }) : nil
        do {
            let result = try await Task.detached { try ClaudeConnection.check(current, primary: primary) }.value
            if current.configDirectory == account.configDirectory { signIn = result }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func normalizedProfile(_ account: Account) -> String {
        let path = account.configDirectory.isEmpty ? "~/.claude" : account.configDirectory
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
    }
}

struct ReadingForm: View {
    @ObservedObject var model: Dashboard
    let account: Account
    @Environment(\.dismiss) private var dismiss
    @State private var label = "Weekly"
    @State private var used = 0
    @State private var hasReset = true
    @State private var reset = Date.now.addingTimeInterval(3600)

    var body: some View {
        SheetFrame(title: "Enter usage", subtitle: account.name) {
            TextField("Quota window", text: $label).textFieldStyle(.roundedBorder)
            Stepper("\(used)% used", value: $used, in: 0...100)
            Toggle("Reset time known", isOn: $hasReset)
            if hasReset { DatePicker("Resets", selection: $reset, in: Date.now...) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save reading") {
                    model.save { deck in
                        deck.recordManual(account.id, quota: Quota(label, used: Double(used), resets: hasReset ? reset : nil))
                    }
                    dismiss()
                }.buttonStyle(.borderedProminent).tint(mint)
                    .disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

struct BookmarkForm: View {
    @ObservedObject var model: Dashboard
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var link = ""
    @State private var error: String?

    var body: some View {
        SheetFrame(title: "Bookmark a session", subtitle: "Paste a provider link to reopen the same session later.") {
            TextField("Session title", text: $title).textFieldStyle(.roundedBorder)
            TextField("Session URL", text: $link).textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save bookmark") {
                    do {
                        let value = link.trimmingCharacters(in: .whitespacesAndNewlines)
                        let provider = try Launch.bookmark(value)
                        guard let account = model.deck.accounts.first(where: { $0.provider == provider }) else { return }
                        var session = Handoff(account: account, role: .implementer, title: title, directory: "", desktop: true)
                        session.sessionID = value
                        model.save { $0.handoffs.append(session) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).tint(mint).disabled(title.isEmpty || link.isEmpty)
            }
        }
    }
}

struct SessionReferenceForm: View {
    @ObservedObject var model: Dashboard
    @State var session: Handoff
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: "Session reference", subtitle: session.title) {
            TextField("Provider session link or ID", text: $session.sessionID).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save") {
                    model.save {
                        if let index = $0.handoffs.firstIndex(where: { $0.id == session.id }) { $0.handoffs[index] = session }
                    }
                    dismiss()
                }.buttonStyle(.borderedProminent).tint(mint)
            }
        }
    }
}
