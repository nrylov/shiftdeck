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
    let queuedTask: DevelopmentTask?
    let initialProject: String
    let rotating: Bool
    let leadGoal: String?
    let dismiss: () -> Void
    @State private var role: Role = .implementer
    @State private var author: Provider?
    @State private var title = ""
    @State private var folder = ""
    @State private var task = ""
    @State private var notes = ""
    @State private var notesFile: URL?
    @State private var browsingNotes = false
    @State private var desktopApp: String?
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
        if !rotating, let queuedTask, role == queuedTask.role, author == nil {
            return model.deck.taskAssignments()[queuedTask.id]
        }
        return model.deck.route(role, avoiding: excludedAuthor, keeping: prior?.account.id, forceSwitch: rotating || forceSwitch)
    }

    private var excludedAuthor: Provider? {
        if role != .reviewer { return nil }
        return author ?? queuedTask.flatMap { model.deck.authorProvider(for: $0) }
    }

    private var account: Account? {
        choice.isEmpty ? recommendation?.account : model.deck.accounts.first {
            $0.id == choice && $0.enabled && $0.provider != excludedAuthor && (!rotating || $0.id != prior?.account.id)
        }
    }

    private var prompt: String {
        if prior != nil || !notes.isEmpty {
            return Continuation.prompt(task: task, handoff: notes, previousSession: prior?.sessionID ?? "")
        }
        return task
    }

    private var options: SessionOptions { SessionOptions(model: modelID, effort: effort) }

    private var supportsTurnspan: Bool {
        account.map { [.muse, .codex, .antigravity, .grok].contains($0.provider) } ?? false
    }

    private var inTurnspan: Bool { supportsTurnspan && (surface == "in-app" || surface == "preferred") }

    private var desktop: Bool {
        guard let account else { return false }
        return !inTurnspan && account.supportsDesktop && surface != "terminal"
            && (surface == "desktop" || (!options.isConfigured
                && (account.configDirectory.isEmpty || desktopApp != nil)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button(action: dismiss) { Label("Back", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction)
                heading(rotating ? "Rotate task" : prior == nil ? (leadGoal == nil ? "New session" : "Start a lead session") : "Hand off work",
                        prior.map { "From \($0.title) · \($0.account.name)" }
                        ?? "Choose an agent and workspace, then describe what you want done.")
                TextField("Task title", text: $title).textFieldStyle(.roundedBorder)
                ProjectInput(model: model, path: $folder).disabled(rotating)
                HStack {
                    Picker("Role", selection: $role) {
                        ForEach(Role.allCases) { Text($0.rawValue).tag($0) }
                    }.fixedSize().disabled(rotating)
                    if role == .reviewer && !rotating {
                        Picker("Author", selection: $author) {
                            Text("Any provider").tag(nil as Provider?)
                            ForEach(Provider.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                        }
                    }
                    Spacer()
                    if prior != nil && !rotating { Toggle("Switch now", isOn: $forceSwitch).toggleStyle(.switch) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(prior == nil ? "Prompt" : "Next task").font(.subheadline.weight(.semibold))
                    TextEditor(text: $task).font(.body).frame(minHeight: 112, idealHeight: 146, maxHeight: 210).padding(6)
                        .background(panel, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(prior == nil ? "Prompt" : "Next task")
                }
                DisclosureGroup("Handoff notes", isExpanded: $showHandoff) {
                    HStack {
                        Spacer()
                        Button("Copy wrap-up request") {
                            copy("Write a concise Markdown handoff covering these sections. Include exact file paths, decisions, verification results, and the first pending step.\n\n" + Continuation.template)
                        }
                        Button("Load Markdown…") {
                            if model.remote != nil { browsingNotes = true; return }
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
                        ForEach(model.deck.accounts.filter { $0.enabled && $0.provider != excludedAuthor && (!rotating || $0.id != prior?.account.id) }) {
                            Text($0.name).tag($0.id)
                        }
                    }
                    Picker("Open in", selection: $surface) {
                        Text("Preferred").tag("preferred")
                        if supportsTurnspan { Text("Turnspan").tag("in-app") }
                        if account?.supportsDesktop == true {
                            Text("Desktop").tag("desktop")
                        }
                        Text("Terminal").tag("terminal")
                    }.fixedSize()
                }
                if let account {
                    AgentModelPicker(account: account, demo: model.demo, host: model.host, modelID: $modelID, effort: $effort)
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
                    Button(working ? "Opening…" : inTurnspan ? (leadGoal == nil ? "Open in Turnspan" : "Start lead session") : desktop ? "Open desktop draft" : "Start in Terminal") { launch() }
                        .buttonStyle(DeckPrimaryButton())
                        .disabled(account == nil || working || folder.isEmpty || (!inTurnspan && task.isEmpty && notes.isEmpty))
                }
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
            .disabled(working)
        }
        .background(ink)
        .onAppear {
            if let prior {
                role = prior.role
                title = prior.title
                folder = prior.directory
                if rotating, let queuedTask { task = queuedTask.prompt }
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
            } else {
                folder = initialProject
                if let leadGoal {
                    role = .coordinator
                    title = String(leadGoal.split(whereSeparator: \.isNewline).first?.prefix(100) ?? "")
                    task = """
                    Own this goal in a long-running development session:

                    \(leadGoal)

                    Inspect the workspace, break the goal into concrete subtasks, and order them by dependencies. Keep a running checklist and work through it, delegating independent parts to the agent’s available subagents when useful. Verify each milestone and update the checklist as work completes. Continue through the agreed scope. Pause for decisions that need the user. Keep a checkpoint with completed work, validation results, blockers, and the next action so the work can be handed off and resumed.
                    """
                }
            }
        }
        .task(id: folder) { await findNotes() }
        .task(id: account?.id) {
            desktopApp = nil
            if let account {
                desktopApp = try? await model.host.call(.desktopApp(account), as: String?.self)
            }
        }
        .sheet(isPresented: $browsingNotes) {
            HostFilePicker(host: model.host, hostName: model.hostName, initialPath: folder, mode: .markdown) { path in
                Task {
                    do {
                        notes = try await model.host.call(.readNotes(path))
                        notesFile = URL(fileURLWithPath: path)
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
            .onChange(of: role) { _, newRole in
            choice = ""
            if newRole == .reviewer && queuedTask == nil { author = prior?.account.provider ?? model.deck.route(.implementer)?.account.provider }
        }
            .onChange(of: author) { _, _ in choice = "" }
            .onChange(of: account?.provider) { previous, next in
                if (surface == "in-app" && !supportsTurnspan) || (surface == "desktop" && next?.desktop != true) {
                    surface = "preferred"
                }
                if previous != nil && previous != next {
                    modelID = ""
                    effort = nil
                }
            }
            .onChange(of: forceSwitch) { _, _ in choice = "" }
    }

    private func findNotes() async {
        guard prior != nil, notes.isEmpty else { return }
        if let content = try? await model.host.call(.handoff(folder), as: String?.self), !Task.isCancelled && notes.isEmpty {
            notes = content
        }
    }

    private func detail(_ account: Account) -> String {
        var notes = [choice.isEmpty ? recommendation?.reason ?? "" : "Manual account selection"]
        if inTurnspan {
            notes.append("Review the draft and send it in Turnspan.")
        } else if desktop {
            notes.append("Confirm the signed-in account in the provider app.")
            if options.isConfigured { notes.append("Set the requested model and effort in the desktop composer before sending.") }
            if let desktopApp {
                notes.append("Opens \(URL(fileURLWithPath: desktopApp).deletingPathExtension().lastPathComponent). Select the workspace in its Code tab.")
            } else if account.provider == .antigravity {
                notes.append("Select the workspace in Antigravity.")
            }
            if usesClipboard(account) {
                notes.append(model.remote == nil ? "The prompt will be copied for you to paste."
                    : "The prompt will be copied to the host’s clipboard.")
            }
        } else if options.isConfigured {
            notes.append("Terminal applies the selected model and effort.")
        } else if !account.supportsDesktop && surface == "desktop" {
            notes.append("\(account.provider.name) opens in Terminal.")
        }
        return notes.filter { !$0.isEmpty }.joined(separator: "  ")
    }

    private func usesClipboard(_ account: Account) -> Bool {
        desktop && (desktopApp != nil || prompt.utf8.count > 7_000)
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
            let rotationToken = UUID()
            var claimed = false
            var opened = false
            do {
                if let queuedTask {
                    try await model.write {
                        if rotating, let prior {
                            try $0.claimRotation(queuedTask.id, from: prior.id, to: account.id, token: rotationToken)
                        } else {
                            try $0.claim(queuedTask.id, accountID: account.id, role: role)
                        }
                    }
                    claimed = true
                }
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let clipboard = usesClipboard(account)
                let firstWords = String(task.split(whereSeparator: \.isWhitespace).prefix(9).joined(separator: " ").prefix(100))
                let sessionName = name.isEmpty ? (firstWords.isEmpty ? "Untitled session" : firstWords) : name
                let session: Handoff
                if inTurnspan {
                    let project: WorkspaceProject = try await model.host.call(.project(folder))
                    let path = project.path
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
                    session = try await model.host.call(.launch(account, role, title: sessionName, prompt: prompt,
                        directory: folder, desktop: desktop, pasteManually: clipboard, options: options))
                }
                opened = true
                if clipboard && model.remote == nil { copy("Role: \(role.rawValue)\n\n" + prompt) }
                try await model.write { deck in
                    deck.remember(session.directory)
                    deck.handoffs.append(session)
                    if let queuedTask, rotating {
                        try deck.finishRotation(queuedTask.id, token: rotationToken, session: session)
                    } else if let queuedTask {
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
                if inTurnspan && leadGoal != nil { model.sendInitialPrompt(session) }
                model.notice = clipboard ? "Prompt copied" : desktop || (inTurnspan && leadGoal == nil) ? "Session draft opened" : "Session opened"
                dismiss()
            } catch {
                if claimed && !opened, let queuedTask {
                    model.save {
                        if rotating { $0.cancelRotation(queuedTask.id, token: rotationToken) }
                        else { $0.updateTask(queuedTask.id) { $0.phase = .queued; $0.accountID = nil } }
                    }
                }
                self.error = opened ? "The provider opened the session, but Turnspan couldn’t save its record." : error.localizedDescription
                if opened && inTurnspan {
                    model.problem = self.error
                    dismiss()
                }
            }
        }
    }

}

struct AccountForm: View {
    @ObservedObject var model: Dashboard
    @State var account: Account
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var status: AccountSetupStatus?
    @State private var emailHint = ""
    @State private var openedSignIn = false
    @State private var checking = false
    @State private var saving = false
    @State private var details = false
    @State private var browsingApp = false
    @State private var browsingProfile = false
    @State private var desktopApp: String?

    private var isNew: Bool { !model.deck.accounts.contains { $0.id == account.id } }

    var body: some View {
        SheetFrame(title: isNew ? "Add \(account.provider.name)" : account.name,
                   subtitle: "The client and sign-in are on \(model.hostName).") {
            TextField("Display name", text: $account.name).textFieldStyle(.roundedBorder)
            setup
            if account.provider.profileVariable != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CLI profile").font(.subheadline.weight(.semibold))
                    HStack {
                        TextField("Default profile", text: $account.configDirectory).textFieldStyle(.roundedBorder)
                        Button("Choose…") { browseProfile() }
                    }
                    if !account.configDirectory.isEmpty {
                        Text("This directory keeps this account’s CLI sign-in and sessions separate.")
                            .font(.caption).foregroundStyle(muted)
                    }
                }
            }
            DisclosureGroup("Provider settings", isExpanded: $details) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("CLI path (automatic if empty)", text: $account.binary).textFieldStyle(.roundedBorder)
                    TextField("Fallback plan label", text: $account.plan).textFieldStyle(.roundedBorder)
                    if account.provider == .claude { claudeDesktop }
                    Stepper("Stop routing at \(account.ceiling)% used", value: Binding(get: { account.ceiling },
                        set: { account.stopAt = $0 }), in: 1...100)
                }.padding(.top, 8)
            }
            if let error { Text(error).foregroundStyle(.orange).font(.caption).textSelection(.enabled) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button(isNew ? "Add account" : "Save") { Task { await saveAndClose() } }
                    .buttonStyle(DeckPrimaryButton()).disabled(saving || invalidName || model.demo)
            }
        }
        .interactiveDismissDisabled(saving)
        .task(id: account.desktopAppPath) {
            desktopApp = try? await model.host.call(.desktopApp(account), as: String?.self)
        }
        .task { await checkConnection() }
        .onChange(of: account.configDirectory) { _, _ in status = nil }
        .onChange(of: account.binary) { _, _ in status = nil }
        .sheet(isPresented: $browsingApp) {
            HostFilePicker(host: model.host, hostName: model.hostName, initialPath: "/Applications", mode: .application) {
                account.desktopAppPath = $0
            }
        }
        .sheet(isPresented: $browsingProfile) {
            HostFilePicker(host: model.host, hostName: model.hostName, initialPath: account.configDirectory, mode: .directory) {
                account.configDirectory = $0
            }
        }
    }

    private var invalidName: Bool { account.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Provider sign-in").font(.headline)
                Spacer()
                Button(checking ? "Checking…" : "Check setup") { Task { await checkConnection() } }
                    .disabled(checking || saving || model.demo)
            }
            if let status {
                if let binary = status.binary {
                    let summary = [status.email, status.plan].compactMap { $0 }.joined(separator: " · ")
                    Label(status.signedIn == false ? "Sign-in needed" : status.signedIn == true
                          ? (summary.isEmpty ? "Signed in" : summary) : "CLI found", systemImage: "terminal")
                        .font(.caption).foregroundStyle(status.signedIn == true ? mint : muted).help(binary)
                } else {
                    Label("Install the \(account.provider.name) CLI on \(model.hostName) or choose its path below.",
                          systemImage: "arrow.down.circle").font(.caption).foregroundStyle(muted)
                }
                if let duplicate = status.duplicateOf {
                    Text("This profile is signed in to the same account as \(duplicate).")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if openedSignIn {
                Text("Finish signing in through the provider, then return here and choose Check setup.")
                    .font(.caption).foregroundStyle(muted)
            }
            if account.provider == .claude {
                TextField("Email for browser sign-in (optional)", text: $emailHint).textFieldStyle(.roundedBorder)
            }
            HStack {
                Link("Setup guide", destination: setupURL)
                Spacer()
                Button(account.provider == .claude ? "Open Claude Code sign-in…" : "Open provider sign-in…") {
                    Task { await signIn() }
                }.disabled(model.demo || saving || invalidName || status?.binary == nil)
            }
        }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private var setupURL: URL {
        let link: String
        switch account.provider {
        case .codex: link = "https://learn.chatgpt.com/docs/cli"
        case .claude: link = "https://code.claude.com/docs/en/quickstart"
        case .antigravity: link = "https://antigravity.google/docs/install/?tab=cli"
        case .muse: link = "https://dev.meta.ai/docs/muse-code"
        case .grok: link = "https://grok.com/build"
        }
        return URL(string: link)!
    }

    private var claudeDesktop: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(desktopApp ?? "Desktop app path (optional)",
                          text: Binding(get: { account.desktopAppPath ?? "" }, set: { account.desktopAppPath = $0 }))
                    .textFieldStyle(.roundedBorder)
                Button("Choose app…") {
                    if model.remote != nil { browsingApp = true; return }
                    let picker = NSOpenPanel()
                    picker.allowedContentTypes = [.applicationBundle]
                    if picker.runModal() == .OK { account.desktopAppPath = picker.url?.path }
                }
            }
            TextField("Desktop data directory (optional)", text: Binding(get: { account.desktopDataDirectory ?? "" },
                      set: { account.desktopDataDirectory = $0 })).textFieldStyle(.roundedBorder)
            Text("Link a Claude launcher and its Application Support folder to see that profile’s desktop sessions.")
                .font(.caption).foregroundStyle(muted)
        }
    }

    private func browseProfile() {
        if model.remote != nil { browsingProfile = true; return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        if picker.runModal() == .OK { account.configDirectory = picker.url?.path ?? account.configDirectory }
    }

    private func checkConnection() async {
        guard !model.demo, !checking else { return }
        let current = account
        checking = true
        defer { checking = false }
        do {
            let checked: AccountSetupStatus = try await model.host.call(.accountSetupStatus(current))
            if current.configDirectory == account.configDirectory && current.binary == account.binary { status = checked }
        } catch { self.error = error.localizedDescription }
    }

    private func saveAndClose() async {
        saving = true
        defer { saving = false }
        do {
            try await model.storeAccount(account)
            dismiss()
            Task { await model.refresh() }
        } catch { self.error = error.localizedDescription }
    }

    private func signIn() async {
        saving = true
        defer { saving = false }
        do {
            try await model.storeAccount(account)
            try await model.host.perform(.signIn(account, email: emailHint.trimmingCharacters(in: .whitespacesAndNewlines)))
            openedSignIn = true
            error = nil
        } catch { self.error = error.localizedDescription }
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
    @State private var accountID = ""

    private var candidates: [Account] {
        guard let provider = try? Launch.bookmark(link.trimmingCharacters(in: .whitespacesAndNewlines)) else { return [] }
        return model.deck.accounts.filter { $0.provider == provider }
    }

    var body: some View {
        SheetFrame(title: "Bookmark a session", subtitle: "Paste a provider link to reopen the same session later.") {
            TextField("Session title", text: $title).textFieldStyle(.roundedBorder)
            TextField("Session URL", text: $link).textFieldStyle(.roundedBorder)
            if candidates.count > 1 {
                Picker("Account", selection: $accountID) {
                    Text("Choose an account").tag("")
                    ForEach(candidates) { Text($0.name).tag($0.id) }
                }
            }
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save bookmark") {
                    do {
                        let value = link.trimmingCharacters(in: .whitespacesAndNewlines)
                        let provider = try Launch.bookmark(value)
                        let matching = candidates
                        guard let account = matching.count == 1 ? matching.first : matching.first(where: { $0.id == accountID }) else {
                            throw DeckError(matching.isEmpty ? "Add a \(provider.name) account first." : "Choose the account that owns this session.")
                        }
                        var session = Handoff(account: account, role: .implementer, title: title, directory: "", desktop: true)
                        session.sessionID = value
                        model.save { $0.handoffs.append(session) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).tint(mint).disabled(title.isEmpty || link.isEmpty)
            }
        }
        .onChange(of: candidates.map(\.id)) { _, _ in accountID = "" }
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
