import AppKit
import ShiftCore
import SwiftUI

struct CoordinatorView: View {
    @ObservedObject var model: Dashboard
    @Binding var project: String
    let open: (DevelopmentTask) -> Void
    let rotate: (DevelopmentTask, Handoff) -> Void
    @State private var add = false
    @State private var plan = false
    @State private var settings = false
    @State private var batch = false

    var body: some View {
        let tasks = (model.deck.developmentTasks ?? []).filter { project.isEmpty || $0.project.path == project }
        let suggestions = model.deck.taskAssignments()
        let ready = tasks.filter { model.deck.isReady($0) }
        VStack(alignment: .leading, spacing: 15) {
            heading("Coordinator", "Plan work across projects and route each ready task to a subscription.")
            HStack(spacing: 10) {
                Picker("Project", selection: $project) {
                    Text("All projects").tag("")
                    ForEach(model.deck.projects) { item in Text(item.name).tag(item.path) }
                }.fixedSize()
                Spacer()
                Button { settings = true } label: { Label("Planner settings", systemImage: "gearshape") }
                Button { add = true } label: { Label("Add task", systemImage: "plus") }
                Button { plan = true } label: { Label("Draft plan", systemImage: "list.bullet.rectangle") }
                    .buttonStyle(DeckPrimaryButton())
            }

            if tasks.isEmpty {
                HStack {
                    Label("No queued work for this view.", systemImage: "tray")
                    Spacer()
                }.foregroundStyle(muted).padding(18).background(panel, in: RoundedRectangle(cornerRadius: 11))
            } else {
                HStack {
                    Text("\(ready.count) ready").font(.headline).foregroundStyle(mint)
                    Text("· \(tasks.filter { $0.phase == .opened }.count) opened").foregroundStyle(muted)
                    Spacer()
                    if !model.deck.dispatchCandidates(project: project).isEmpty {
                        Button("Dispatch ready…") { batch = true }.disabled(model.demo)
                    }
                    if let next = ready.first(where: { suggestions[$0.id] != nil }) {
                        Button("Review next session") { open(next) }
                    }
                }
                LazyVStack(spacing: 8) {
                    ForEach(tasks) { task in
                        taskRow(task, suggestion: suggestions[task.id])
                    }
                }
            }
        }
        .sheet(isPresented: $add) { TaskDraftForm(model: model, path: project, mode: .single) }
        .sheet(isPresented: $plan) { TaskDraftForm(model: model, path: project, mode: .plan) }
        .sheet(isPresented: $settings) { PlannerSettingsForm(model: model) }
        .sheet(isPresented: $batch) { DispatchForm(model: model, project: project) }
    }

    private func taskRow(_ task: DevelopmentTask, suggestion: Route?) -> some View {
        let ready = model.deck.isReady(task)
        let assigned = model.deck.accounts.first { $0.id == task.accountID }
        return HStack(spacing: 12) {
            if let provider = suggestion?.account.provider ?? assigned?.provider {
                ProviderGlyph(provider: provider)
            } else {
                Image(systemName: task.phase == .completed ? "checkmark.circle" : "list.bullet")
                    .foregroundStyle(muted).frame(width: 34, height: 34)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(task.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text([task.project.name, task.role.rawValue, phaseLabel(task, ready: ready)].joined(separator: " · "))
                    .font(.caption).foregroundStyle(muted)
                if ready, let suggestion {
                    Text("\(suggestion.account.name) · \(suggestion.reason)")
                        .font(.caption).foregroundStyle(mint).lineLimit(1)
                } else if let assigned {
                    Text(assigned.name).font(.caption).foregroundStyle(muted)
                }
            }
            Spacer()
            if ready {
                Button("Review & open") { open(task) }
            } else if task.phase == .opened {
                if let session = model.deck.handoffs.first(where: { $0.id == task.launchedSession }) {
                    if !session.sessionID.isEmpty {
                        Button("Open session") { model.openSession(session) }
                    }
                    Button("Rotate…") { rotate(task, session) }
                }
                Button("Mark complete") {
                    model.save { $0.updateTask(task.id) { $0.phase = .completed; $0.completedAt = Date.now } }
                }
            }
            Menu {
                if let token = task.pendingRotation {
                    Button("Restore previous assignment") {
                        model.save { $0.cancelRotation(task.id, token: token) }
                    }
                } else if task.phase == .opening {
                    Button("Return interrupted launch to queue") {
                        model.save { $0.updateTask(task.id) { $0.phase = .queued; $0.accountID = nil } }
                    }
                }
                if task.phase == .queued,
                   !(model.deck.developmentTasks ?? []).contains(where: { $0.prerequisites.contains(task.id) }) {
                    Button("Remove queued task", role: .destructive) {
                        model.save { $0.developmentTasks?.removeAll { $0.id == task.id } }
                    }
                }
                Button("Copy prompt") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(task.prompt, forType: .string)
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Task actions")
        }
        .padding(12).background(panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(rule))
    }

    private func phaseLabel(_ task: DevelopmentTask, ready: Bool) -> String {
        switch task.phase {
        case .queued: ready ? "Ready" : "Waiting for dependencies"
        case .opening: "Opening"
        case .opened: "Session opened"
        case .completed: "Complete"
        }
    }
}

struct DispatchForm: View {
    @ObservedObject var model: Dashboard
    let project: String
    @Environment(\.dismiss) private var dismiss
    @State private var running = false
    @State private var errors: [String] = []
    @State private var completed = 0

    var body: some View {
        let assignments = model.deck.taskAssignments()
        let ready = model.deck.dispatchCandidates(project: project).compactMap { task in
            assignments[task.id].map { (task: task, account: $0.account) }
        }
        SheetFrame(title: "Dispatch ready tasks",
                   subtitle: "Review the prompts and subscriptions that will open in Terminal. This batch starts one task per available project.",
                   width: 670) {
            ForEach(ready, id: \.task.id) { entry in
                DisclosureGroup {
                    Text(entry.task.prompt).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.task.title).fontWeight(.semibold)
                        Text("\(entry.task.project.name) · \(entry.account.name)").font(.caption).foregroundStyle(muted)
                    }
                }.padding(10).background(panel, in: RoundedRectangle(cornerRadius: 8))
            }
            if completed > 0 { Text("Opened \(completed) sessions.").foregroundStyle(mint) }
            ForEach(Array(errors.enumerated()), id: \.offset) { Text($0.element).font(.caption).foregroundStyle(.orange) }
            HStack {
                Button(completed > 0 ? "Done" : "Cancel", role: .cancel) { dismiss() }.disabled(running)
                Spacer()
                Button(running ? "Opening…" : "Start \(ready.count) sessions") { start(ready) }
                    .buttonStyle(DeckPrimaryButton()).disabled(running || ready.isEmpty)
            }
        }.interactiveDismissDisabled(running)
    }

    private func start(_ jobs: [(task: DevelopmentTask, account: Account)]) {
        running = true
        errors = []
        Task {
            defer { running = false }
            for job in jobs {
                let task = job.task
                var claimed = false
                var opened = false
                do {
                    try await model.write { deck in
                        guard deck.dispatchCandidates(project: project).contains(where: { $0.id == task.id }),
                              deck.taskAssignments()[task.id]?.account.id == job.account.id else {
                            throw DeckError("Readiness or assignment changed. Review the current queue.")
                        }
                        try deck.claim(task.id, accountID: job.account.id)
                    }
                    claimed = true
                    let session: Handoff = try await model.host.call(.launch(job.account, task.role, title: task.title,
                        prompt: task.prompt, directory: task.project.path, desktop: false, pasteManually: false, options: .init()))
                    opened = true
                    completed += 1
                    try await model.write { deck in
                        deck.handoffs.append(session)
                        deck.updateTask(task.id) { $0.phase = .opened; $0.launchedSession = session.id }
                    }
                } catch {
                    if claimed && !opened {
                        model.save { $0.updateTask(task.id) { $0.phase = .queued; $0.accountID = nil } }
                    }
                    let reason = opened ? "The provider opened the session, but Turnspan couldn’t save it." : error.localizedDescription
                    errors.append(task.title + " · " + reason)
                }
            }
        }
    }
}

struct TaskDraftForm: View {
    enum Mode { case single, plan }
    @ObservedObject var model: Dashboard
    @State var path: String
    let mode: Mode
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var goal = ""
    @State private var role: Role = .implementer
    @State private var dependencies: Set<UUID> = []
    @State private var resolvedProject: WorkspaceProject?
    @State private var proposal: [DevelopmentTask] = []
    @State private var generating = false
    @State private var problem: String?

    var body: some View {
        SheetFrame(title: mode == .single ? "Add task" : "Draft a project plan",
            subtitle: mode == .single ? "Queue work for a subscription." : "Review proposed tasks and dependencies before adding them to the queue.", width: 670) {
            ProjectInput(model: model, path: $path)
                .disabled(generating || !proposal.isEmpty)
            if mode == .single {
                TextField("Task title", text: $title).textFieldStyle(.roundedBorder)
                Picker("Role", selection: $role) {
                    ForEach(Role.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                let candidates = (model.deck.developmentTasks ?? []).filter { $0.project.path == resolvedProject?.path }
                if !candidates.isEmpty {
                    Menu(dependencies.isEmpty ? "Dependencies" : "\(dependencies.count) dependencies") {
                        ForEach(candidates) { task in
                            Toggle(task.title, isOn: Binding(get: { dependencies.contains(task.id) }, set: { selected in
                                if selected { dependencies.insert(task.id) } else { dependencies.remove(task.id) }
                            }))
                        }
                    }.fixedSize()
                }
            }

            if proposal.isEmpty {
                Text(mode == .plan ? "Project goal" : "Task prompt").font(.headline)
                TextEditor(text: $goal).font(.body).frame(minHeight: 150, idealHeight: 190)
                    .padding(4).background(ink, in: RoundedRectangle(cornerRadius: 8))
                    .disabled(generating)
                if mode == .plan {
                    if let configuration = model.deck.plannerConfiguration, !configuration.model.isEmpty {
                        Text("Send this goal to \(configuration.provider.name) using \(configuration.model). API usage is billed to the configured key.")
                            .font(.caption).foregroundStyle(muted)
                    } else {
                        Text("Set a provider, model and key in Planner settings first.").font(.caption).foregroundStyle(muted)
                    }
                }
            } else {
                ForEach($proposal) { $task in
                    VStack(alignment: .leading, spacing: 9) {
                        TextField("Task title", text: $task.title).textFieldStyle(.roundedBorder)
                        Picker("Role", selection: $task.role) {
                            ForEach(Role.allCases) { Text($0.rawValue).tag($0) }
                        }.fixedSize()
                        TextEditor(text: $task.prompt).font(.body).frame(minHeight: 70)
                        if !task.prerequisites.isEmpty {
                            Text("After " + proposal.filter { task.prerequisites.contains($0.id) }.map(\.title).joined(separator: ", "))
                                .font(.caption).foregroundStyle(muted)
                        }
                    }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                if mode == .single {
                    Button("Add to queue") { saveSingle() }
                        .buttonStyle(DeckPrimaryButton()).disabled(title.isEmpty || goal.isEmpty || path.isEmpty)
                } else if proposal.isEmpty {
                    Button(generating ? "Drafting…" : "Generate plan") { generate() }
                        .buttonStyle(DeckPrimaryButton())
                        .disabled(generating || model.demo || goal.isEmpty || path.isEmpty || model.deck.plannerConfiguration?.model.isEmpty != false)
                } else {
                    Button("Revise goal") { proposal = [] }
                    Button("Add \(proposal.count) tasks") { save(proposal) }
                        .buttonStyle(DeckPrimaryButton())
                        .disabled(proposal.contains { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                }
            }
        }
        .onChange(of: path) { _, _ in dependencies = []; resolvedProject = nil }
        .task(id: path) {
            guard !path.isEmpty else { return }
            let folder = try? await project()
            if !Task.isCancelled { resolvedProject = folder }
        }
    }

    private func project() async throws -> WorkspaceProject {
        try await model.host.call(.project(path))
    }

    private func generate() {
        guard let configuration = model.deck.plannerConfiguration else { return }
        generating = true
        problem = nil
        Task {
            defer { generating = false }
            do {
                let folder = try await project()
                proposal = try await model.host.call(.plan(goal: goal, project: folder, configuration: configuration))
            }
            catch { problem = error.localizedDescription }
        }
    }

    private func saveSingle() {
        Task {
            do {
                let project = try await project()
                await saveTasks([DevelopmentTask(title: title, prompt: goal, project: project, role: role, prerequisites: Array(dependencies))])
            } catch { problem = error.localizedDescription }
        }
    }

    private func save(_ tasks: [DevelopmentTask]) {
        Task { await saveTasks(tasks) }
    }

    private func saveTasks(_ tasks: [DevelopmentTask]) async {
        do {
            try await model.write { deck in
                for item in tasks { deck.remember(item.project.path) }
                deck.developmentTasks = (deck.developmentTasks ?? []) + tasks
            }
            dismiss()
        } catch { problem = error.localizedDescription }
    }

}

struct PlannerSettingsForm: View {
    @ObservedObject var model: Dashboard
    @Environment(\.dismiss) private var dismiss
    private enum ModelSelection: Hashable {
        case preset(String)
        case custom
    }

    @State private var configuration: PlannerConfiguration
    @State private var modelSelection: ModelSelection
    @State private var draftModels: [PlannerProvider: String] = [:]
    @State private var customModels: [PlannerProvider: String] = [:]

    init(model: Dashboard) {
        self.model = model
        let saved = model.deck.plannerConfiguration
        let provider = saved?.provider ?? .openAI
        let id = saved?.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuration = PlannerConfiguration(provider: provider, model: id?.isEmpty == false ? id : nil)
        _configuration = State(initialValue: configuration)
        _modelSelection = State(initialValue: Self.selection(for: configuration))
    }
    @State private var key = ""
    @State private var hasKey = false
    @State private var checking = false
    @State private var problem: String?

    var body: some View {
        SheetFrame(title: "Planner settings", subtitle: "Choose the API that drafts task plans for Turnspan.") {
            Picker("API provider", selection: Binding(get: { configuration.provider }, set: chooseProvider)) {
                ForEach(PlannerProvider.allCases) { Text($0.name).tag($0) }
            }
            VStack(alignment: .leading, spacing: 7) {
                Picker("Model", selection: Binding(get: { modelSelection }, set: chooseModel)) {
                    ForEach(configuration.provider.modelPresets) { preset in
                        Text(preset.name + (preset == configuration.provider.recommendedModel ? " (recommended)" : ""))
                            .tag(ModelSelection.preset(preset.id))
                    }
                    Text("Custom model…").tag(ModelSelection.custom)
                }
                if modelSelection == .custom {
                    TextField("API model ID", text: $configuration.model).textFieldStyle(.roundedBorder)
                } else if let preset = configuration.provider.modelPresets.first(where: { $0.id == configuration.model }) {
                    Text(preset.description + " · " + preset.id).font(.caption).foregroundStyle(muted)
                        .textSelection(.enabled)
                }
            }
            SecureField(hasKey ? "Replace saved API key" : "API key", text: $key).textFieldStyle(.roundedBorder)
            Text(hasKey ? "Key saved in macOS Keychain." : "Keys are saved to macOS Keychain.")
                .font(.caption).foregroundStyle(muted)
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            HStack {
                if hasKey {
                    Button("Remove saved key") { Task { await remove() } }.disabled(model.demo || checking)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { Task { await save() } }
                    .buttonStyle(DeckPrimaryButton()).disabled(model.demo || checking || configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task(id: configuration.provider) {
            guard !model.demo else { return }
            let selected = configuration.provider
            checking = true
            defer { if configuration.provider == selected && !Task.isCancelled { checking = false } }
            do {
                let found = try await model.host.call(.plannerHasKey(selected), as: Bool.self)
                if configuration.provider == selected && !Task.isCancelled { hasKey = found }
            } catch {
                if configuration.provider == selected && !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private static func selection(for config: PlannerConfiguration) -> ModelSelection {
        config.provider.modelPresets.contains { $0.id == config.model } ? .preset(config.model) : .custom
    }

    private func chooseProvider(_ provider: PlannerProvider) {
        guard configuration.provider != provider else { return }
        draftModels[configuration.provider] = configuration.model
        let saved = model.deck.plannerConfiguration
        let previous = draftModels[provider] ?? (saved?.provider == provider ? saved?.model : nil)
        configuration = PlannerConfiguration(provider: provider, model: previous?.isEmpty == false ? previous : nil)
        modelSelection = Self.selection(for: configuration)
        key = ""
        hasKey = false
        problem = nil
    }

    private func chooseModel(_ newValue: ModelSelection) {
        guard modelSelection != newValue else { return }
        if modelSelection == .custom { customModels[configuration.provider] = configuration.model }
        modelSelection = newValue
        switch newValue {
        case .preset(let id): configuration.model = id
        case .custom: configuration.model = customModels[configuration.provider] ?? ""
        }
    }

    private func save() async {
        do {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { try await model.host.perform(.plannerSetKey(configuration.provider, trimmed)) }
            configuration.model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
            try await model.write { $0.plannerConfiguration = configuration }
            dismiss()
        } catch { problem = error.localizedDescription }
    }

    private func remove() async {
        do {
            try await model.host.perform(.plannerRemoveKey(configuration.provider))
            hasKey = false
        } catch { problem = error.localizedDescription }
    }
}
