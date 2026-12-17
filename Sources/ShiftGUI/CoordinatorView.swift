import AppKit
import ShiftCore
import SwiftUI

struct CoordinatorView: View {
    @ObservedObject var model: Dashboard
    @Binding var project: String
    let open: (DevelopmentTask) -> Void
    let rotate: (DevelopmentTask, Handoff) -> Void
    let lead: (String, String) -> Void

    private enum RunMode: String, CaseIterable {
        case lead = "Lead agent"
        case automatic = "Turnspan"
    }

    @State private var runMode: RunMode = .lead
    @State private var workspace = ""
    @State private var goal = ""
    @State private var add = false
    @State private var plan = false
    @State private var settings = false
    @State private var batch = false

    var body: some View {
        let tasks = (model.deck.developmentTasks ?? []).filter { project.isEmpty || $0.project.path == project }
        let suggestions = model.deck.taskAssignments()
        let ready = tasks.filter { model.deck.isReady($0) }
        VStack(alignment: .leading, spacing: 20) {
            heading("Coordinator", "Start a long-running session or delegate a project across your agents.")
            goalForm
            HStack(spacing: 10) {
                Text("Task queue").font(.title3.weight(.semibold))
                Spacer()
                Picker("Filter tasks", selection: $project) {
                    Text("All projects").tag("")
                    ForEach(model.deck.projects) { item in Text(item.name).tag(item.path) }
                }.labelsHidden().fixedSize()
                Button { add = true } label: { Label("Add task", systemImage: "plus") }
            }

            if tasks.isEmpty {
                HStack {
                    Label("Delegated tasks and their progress will appear here.", systemImage: "tray")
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
                }
                LazyVStack(spacing: 8) {
                    ForEach(tasks) { task in
                        taskRow(task, suggestion: suggestions[task.id])
                    }
                }
            }
        }
        .sheet(isPresented: $add) { TaskDraftForm(model: model, path: project, mode: .single) }
        .sheet(isPresented: $plan) {
            TaskDraftForm(model: model, path: workspace, mode: .plan, goal: trimmedGoal, seedPlan: true) { path in
                project = path
                goal = ""
            }
        }
        .sheet(isPresented: $settings) { PlannerSettingsForm(model: model) }
        .sheet(isPresented: $batch) { DispatchForm(model: model, project: project) }
    }

    private var trimmedGoal: String { goal.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var goalForm: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("New goal").font(.headline)
                Spacer()
                Button { settings = true } label: { Label("Planner settings", systemImage: "gearshape") }
            }
            ProjectInput(model: model, path: $workspace)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $goal)
                    .font(.body).scrollContentBackground(.hidden)
                    .accessibilityLabel("Goal")
                if goal.isEmpty {
                    Text("What do you want to accomplish?")
                        .foregroundStyle(muted).padding(.leading, 5).allowsHitTesting(false)
                }
            }
            .frame(height: 90)
            .padding(9)
            .background(ink, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(rule))

            Picker("Who coordinates?", selection: $runMode) {
                ForEach(RunMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }.pickerStyle(.segmented).fixedSize()

            HStack(alignment: .center, spacing: 16) {
                Text(runMode == .lead
                     ? "Choose an account and model. The lead plans and works through subtasks in one session."
                     : "Review a proposed plan. Turnspan assigns ready tasks using your routing preferences and subscription headroom.")
                    .font(.callout).foregroundStyle(muted)
                Spacer()
                if runMode == .automatic && model.deck.plannerConfiguration?.model.isEmpty != false {
                    Button("Set up planner…") { settings = true }.buttonStyle(DeckPrimaryButton())
                } else {
                    Button(runMode == .lead ? "Choose lead…" : "Draft plan…") {
                        if runMode == .lead { lead(trimmedGoal, workspace) }
                        else { plan = true }
                    }
                    .buttonStyle(DeckPrimaryButton())
                    .disabled(workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || trimmedGoal.isEmpty || model.demo)
                }
            }
        }
        .padding(17)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rule))
        .onAppear { if workspace.isEmpty { workspace = project } }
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
                Button(task.automaticDispatch == true ? "Review assignment" : "Choose agent…") { open(task) }
            } else if task.phase == .opened {
                if let session = model.deck.handoffs.first(where: { $0.id == task.launchedSession }) {
                    if !session.sessionID.isEmpty {
                        Button("Open session") { model.openSession(session) }
                    }
                    Button("Rotate…") { rotate(task, session) }
                }
                Button("Mark complete") {
                    Task {
                        do {
                            try await model.write { $0.updateTask(task.id) { $0.phase = .completed; $0.completedAt = .now } }
                            await model.dispatchApprovedWork()
                        } catch { model.problem = error.localizedDescription }
                    }
                }
            }
            Menu {
                if let token = task.pendingRotation {
                    Button("Restore previous assignment") {
                        model.save { $0.cancelRotation(task.id, token: token) }
                    }
                } else if task.phase == .opening {
                    Button("Return interrupted launch to queue") {
                        model.save { $0.updateTask(task.id) { $0.phase = .queued; $0.accountID = nil; $0.automaticDispatch = nil } }
                    }
                }
                if task.phase == .queued,
                   !(model.deck.developmentTasks ?? []).contains(where: { $0.prerequisites.contains(task.id) }) {
                    Button("Remove queued task", role: .destructive) {
                        model.save { $0.developmentTasks?.removeAll { $0.id == task.id } }
                    }
                }
                if task.phase == .queued, task.automaticDispatch == true {
                    Button("Pause auto dispatch") { model.save { $0.updateTask(task.id) { $0.automaticDispatch = nil } } }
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
        case .queued: ready ? (task.automaticDispatch == true ? "Ready · Auto dispatch" : "Ready") : "Waiting for dependencies"
        case .opening: "Launch pending"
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
                   subtitle: "Review the prompts and subscriptions. Turnspan starts one task per available project.",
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
                do {
                    try await model.dispatch(job.task, expectedAccount: job.account.id)
                    completed += 1
                } catch {
                    errors.append(job.task.title + " · " + error.localizedDescription)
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
    @State var goal = ""
    var seedPlan = false
    var onSaved: (String) -> Void = { _ in }
    @State private var role: Role = .implementer
    @State private var dependencies: Set<UUID> = []
    @State private var resolvedProject: WorkspaceProject?
    @State private var proposal: [DevelopmentTask] = []
    @State private var generating = false
    @State private var saving = false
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
                        Text("Planner: \(configuration.provider.name) · \(configuration.model). API usage is billed to the configured key.")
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

            if !proposal.isEmpty {
                Text("Use Approve & delegate to start the first ready task. Mark it complete when verified to release the next task. Turnspan dispatches one task per project while the app is running.")
                    .font(.caption).foregroundStyle(muted)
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
                    Button("Queue only") { save(proposal) }.disabled(invalidProposal)
                    Button("Approve & delegate") { save(proposal, automatic: true) }
                        .buttonStyle(DeckPrimaryButton()).disabled(invalidProposal || model.demo)
                }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving || generating)
        .task { if seedPlan { generate() } }
        .onChange(of: path) { _, _ in dependencies = []; resolvedProject = nil }
        .task(id: path) {
            guard !path.isEmpty else { return }
            let folder = try? await project()
            if !Task.isCancelled { resolvedProject = folder }
        }
    }

    private var invalidProposal: Bool {
        proposal.contains { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func project() async throws -> WorkspaceProject {
        try await model.host.call(.project(path))
    }

    private func generate() {
        guard !generating, !model.demo, let configuration = model.deck.plannerConfiguration else { return }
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

    private func save(_ tasks: [DevelopmentTask], automatic: Bool = false) {
        let approved = tasks.map { task in
            var result = task
            if automatic { result.automaticDispatch = true }
            return result
        }
        Task { await saveTasks(approved, automatic: automatic) }
    }

    private func saveTasks(_ tasks: [DevelopmentTask], automatic: Bool = false) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await model.write { deck in
                for item in tasks { deck.remember(item.project.path) }
                deck.developmentTasks = (deck.developmentTasks ?? []) + tasks
            }
            if mode == .plan, let path = tasks.first?.project.path { onSaved(path) }
            dismiss()
            if automatic { await model.dispatchApprovedWork() }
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
