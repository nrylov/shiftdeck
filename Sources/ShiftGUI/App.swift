import AppKit
import ShiftCore
import SwiftUI
import UniformTypeIdentifiers

let ink = Color(red: 0.057, green: 0.071, blue: 0.093)
let rail = Color(red: 0.079, green: 0.094, blue: 0.122)
let panel = Color(red: 0.097, green: 0.114, blue: 0.145)
let rule = Color.white.opacity(0.10)
let muted = Color(red: 0.62, green: 0.67, blue: 0.74)
let mint = Color(red: 0.51, green: 0.92, blue: 0.75)

extension Provider {
    var tint: Color {
        switch self {
        case .codex: Color(red: 0.62, green: 0.65, blue: 1)
        case .claude: Color(red: 1, green: 0.66, blue: 0.50)
        case .antigravity: Color(red: 0.45, green: 0.72, blue: 1)
        case .muse: Color(red: 0.96, green: 0.54, blue: 0.75)
        case .grok: Color(red: 0.78, green: 0.81, blue: 0.86)
        }
    }

    var icon: String {
        switch self {
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .claude: "sun.max"
        case .antigravity: "triangle"
        case .muse: "infinity"
        case .grok: "bolt"
        }
    }
}

@MainActor
enum SessionPage {
    case muse(MuseConversation)
    case provider(SessionControls)

    var id: String {
        switch self {
        case .muse(let conversation): "muse:" + conversation.session.sessionID
        case .provider(let controls): controls.session.account.id + ":" + controls.session.sessionID
        }
    }
}

@MainActor
final class Dashboard: ObservableObject {
    let store = Store()
    let host: HostAccess
    let hostName: String
    var remote: SSHHost? { host.remote }
    @Published var demo = CommandLine.arguments.contains("--demo")
    @Published var scanning = false
    @Published var deck = Deck()
    @Published var refreshing = false
    @Published var problem: String?
    @Published var notice: String?
    @Published var connectionIssue: String?
    @Published var sessionPage: SessionPage?
    private var museConversations: [String: MuseConversation] = [:]
    private var providerSessions: [String: SessionControls] = [:]
    private var pendingSession: SessionPage?
    private var dispatching = false

    init(host: HostAccess = HostAccess(), snapshot: HostSnapshot? = nil) {
        self.host = host
        hostName = snapshot?.name ?? Host.current().localizedName ?? "This Mac"
        if let snapshot {
            demo = false
            deck = snapshot.deck
        } else {
            do { deck = demo ? .demo() : try store.read() }
            catch { problem = error.localizedDescription }
        }
    }

    func write(_ change: (inout Deck) throws -> Void) async throws {
        if demo {
            try change(&deck)
        } else if remote == nil {
            deck = try store.update(change)
        } else {
            var current: HostSnapshot = try await host.call(.snapshot)
            for _ in 0..<4 {
                var replacement = current.deck
                try change(&replacement)
                let commit: HostCommit = try await host.call(.commit(revision: current.revision, deck: replacement))
                current = commit.snapshot
                deck = current.deck
                if commit.applied { return }
            }
            throw DeckError("The remote Mac changed this data during your edit. Try saving again.")
        }
    }

    func save(_ change: @escaping (inout Deck) throws -> Void) {
        Task {
            do { try await write(change) }
            catch { problem = error.localizedDescription }
        }
    }

    func discoverAccounts() async {
        guard !demo else { return }
        do {
            deck = try await host.call(.discoverAccounts)
            await scan()
        } catch { problem = error.localizedDescription }
    }

    func storeAccount(_ account: Account) async throws {
        guard !demo else { throw DeckError("Use live data to configure accounts.") }
        deck = try await host.call(.saveAccount(account))
    }

    func refresh(force: Bool = true) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            if demo { deck = .demo() }
            else if remote == nil { deck = try await store.refresh(force: force) }
            else {
                let snapshot: HostSnapshot = try await host.call(.refresh(force: force))
                deck = snapshot.deck
                connectionIssue = nil
            }
        } catch {
            if remote != nil { connectionIssue = error.localizedDescription }
            else if force { problem = error.localizedDescription }
        }
    }

    func useLiveData() async {
        demo = false
        do { deck = try store.read() }
        catch { problem = error.localizedDescription }
        await refresh()
    }

    func scan() async {
        guard !demo, !scanning, !refreshing else { return }
        scanning = true
        defer { scanning = false }
        do {
            if remote == nil { deck = try await store.refreshSessions() }
            else {
                let snapshot: HostSnapshot = try await host.call(.scan)
                deck = snapshot.deck
            }
        } catch { problem = error.localizedDescription }
    }

    @discardableResult
    func newMuse(_ session: Handoff, draft: String, present: Bool = true) async throws -> MuseConversation {
        let conversation = MuseConversation(session: session, draft: draft, host: host)
        try await conversation.connect(isNew: true)
        museConversations[session.sessionID.lowercased()] = conversation
        if present { pendingSession = .muse(conversation) }
        return conversation
    }

    func newProvider(_ session: Handoff, draft: String, present: Bool = true) async throws -> Handoff {
        let controls = SessionControls(session: session, draft: draft, host: host)
        try await controls.connect(new: true)
        providerSessions[sessionKey(controls.session)] = controls
        if present { pendingSession = .provider(controls) }
        return controls.session
    }

    func sendInitialPrompt(_ session: Handoff) {
        if let conversation = museConversations[session.sessionID.lowercased()], session.account.provider == .muse {
            Task { await conversation.send() }
        } else if let controls = providerSessions[sessionKey(session)] {
            Task { await controls.send() }
        }
    }

    func dispatchApprovedWork() async {
        guard !demo, !dispatching, connectionIssue == nil else { return }
        dispatching = true
        defer { dispatching = false }
        let candidates = deck.dispatchCandidates(automaticOnly: true)
        for task in candidates {
            guard !Task.isCancelled else { return }
            do {
                try await dispatch(task, automatic: true)
            } catch {
                problem = "\(task.title) · \(error.localizedDescription)"
            }
        }
    }

    func dispatch(_ task: DevelopmentTask, automatic: Bool = false, expectedAccount: String? = nil) async throws {
        // Recompute on the host snapshot used to claim the task so two clients cannot launch it.
        var selected: Account?
        try await write { deck in
            guard deck.dispatchCandidates(project: task.project.path, automaticOnly: automatic).contains(where: { $0.id == task.id }),
                  let account = deck.taskAssignments()[task.id]?.account,
                  expectedAccount == nil || expectedAccount == account.id else {
                throw DeckError("Readiness or assignment changed. Review the current queue.")
            }
            try deck.claim(task.id, accountID: account.id)
            selected = account
        }
        guard let account = selected else { throw DeckError("The task has no available account.") }

        let session: Handoff
        let inApp = [Provider.codex, .muse, .antigravity].contains(account.provider)
        do {
            if inApp {
                let draft = "Role: \(task.role.rawValue)\n\n" + task.prompt
                var record = Handoff(account: account, role: task.role, title: task.title,
                                     directory: task.project.path, desktop: false)
                if account.provider == .muse {
                    record.sessionID = MuseClient.newID()
                    record.attachInTerminal = true
                    try await newMuse(record, draft: draft, present: false)
                    session = record
                } else {
                    session = try await newProvider(record, draft: draft, present: false)
                }
            } else {
                session = try await host.call(.launch(account, task.role, title: task.title, prompt: task.prompt,
                    directory: task.project.path, desktop: false, pasteManually: false, options: .init()))
            }
        } catch {
            // Leave the claim visible so an ambiguous launch cannot be repeated automatically.
            throw DeckError("Couldn’t confirm the launch. Review the task before returning it to the queue. \(error.localizedDescription)")
        }
        do {
            try await write { deck in
                deck.handoffs.append(session)
                deck.updateTask(task.id) { $0.phase = .opened; $0.launchedSession = session.id }
            }
        } catch {
            throw DeckError("The session opened, but Turnspan couldn’t save its record. \(error.localizedDescription)")
        }
        if inApp { sendInitialPrompt(session) }
    }

    func presentPendingSession() {
        if let pendingSession {
            sessionPage = pendingSession
            self.pendingSession = nil
        }
    }

    private func sessionKey(_ session: Handoff) -> String {
        let reference = URL(string: session.sessionID)?.lastPathComponent ?? session.sessionID
        return session.account.id + ":" + reference.lowercased()
    }

    func openSession(_ original: Handoff) {
        let session = configuredSession(original)
        let key = sessionKey(session)
        if session.account.provider == .muse {
            let museKey = session.sessionID.lowercased()
            let conversation = museConversations[museKey] ?? MuseConversation(session: session, host: host)
            museConversations[museKey] = conversation
            sessionPage = .muse(conversation)
        } else {
            let controls = providerSessions[key] ?? SessionControls(session: session, host: host)
            providerSessions[key] = controls
            sessionPage = .provider(controls)
        }
    }

    private func configuredSession(_ session: Handoff) -> Handoff {
        var configured = session
        if let account = deck.accounts.first(where: { $0.id == session.account.id }) { configured.account = account }
        return configured
    }

    func reopen(_ session: Handoff) {
        Task {
            do { try await host.perform(.reopen(configuredSession(session))) }
            catch { problem = error.localizedDescription }
        }
    }
}

enum Page: String, CaseIterable {
    case sessions = "Workspace", coordinator = "Coordinator", overview = "Subscriptions", analytics = "Analytics", accounts = "Accounts", routing = "Routing"
    var icon: String {
        switch self {
        case .overview: "rectangle.grid.2x2"
        case .analytics: "chart.xyaxis.line"
        case .sessions: "rectangle.stack"
        case .coordinator: "point.3.connected.trianglepath.dotted"
        case .accounts: "person.crop.circle"
        case .routing: "arrow.triangle.branch"
        }
    }
}

private struct ActiveDashboardKey: FocusedValueKey {
    typealias Value = Dashboard
}

extension FocusedValues {
    var activeDashboard: Dashboard? {
        get { self[ActiveDashboardKey.self] }
        set { self[ActiveDashboardKey.self] = newValue }
    }
}

@main
struct TurnspanApp: App {
    @StateObject private var model = Dashboard()
    @FocusedValue(\.activeDashboard) private var activeDashboard

    var body: some Scene {
        WindowGroup("Turnspan") {
            HostWorkspace(local: model)
                .frame(minWidth: 850, minHeight: 620)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1210, height: 810)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Refresh Usage") { Task { await (activeDashboard ?? model).refresh() } }.keyboardShortcut("r")
            }
        }
    }
}

struct DashboardView: View {
    private static let brandIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
    @ObservedObject var model: Dashboard
    let switchHost: () -> Void
    @State private var page: Page = .sessions
    @State private var compose = false
    @State private var prior: Handoff?
    @State private var queuedTask: DevelopmentTask?
    @State private var bookmark = false
    @State private var editing: Account?
    @State private var manual: Account?
    @State private var reference: Handoff?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sessionSearch = ""
    @State private var sessionAccount = ""
    @State private var project = ""
    @State private var rotation = false
    @State private var leadGoal: String?

    var body: some View {
        HStack(spacing: 0) {
            sidebar.disabled(compose)
            Rectangle().fill(rule).frame(width: 1)
            VStack(spacing: 0) {
                toolbar
                if model.demo {
                    HStack {
                        Label("Demo mode · sample quota readings", systemImage: "eye")
                        Spacer()
                        Button("Use live data") { Task { await model.useLiveData() } }
                    }.font(.caption.weight(.semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 28).padding(.vertical, 6).background(mint)
                }
                if let issue = model.connectionIssue {
                    HStack {
                        Label("Connection to \(model.hostName) interrupted", systemImage: "wifi.exclamationmark")
                            .font(.caption.weight(.semibold)).help(issue)
                        Spacer()
                        Button("Retry") { Task { await model.refresh() } }.disabled(model.refreshing)
                    }
                    .padding(.horizontal, 28).padding(.vertical, 6)
                    .foregroundStyle(.orange).background(Color.orange.opacity(0.09))
                }
                Divider().overlay(rule)
                ZStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 25) {
                            switch page {
                            case .overview: overview
                            case .analytics: AnalyticsView(model: model)
                            case .sessions: sessions
                            case .coordinator:
                                CoordinatorView(model: model, project: $project, open: { item in
                                    beginCompose(task: item)
                                }, rotate: { item, session in
                                    beginCompose(from: session, task: item, rotate: true)
                                }, lead: { goal, path in
                                    project = path
                                    beginCompose(goal: goal)
                                })
                            case .accounts: accounts
                            case .routing: routing
                            }
                        }
                        .frame(maxWidth: 1250, alignment: .leading)
                        .padding(28)
                        .frame(maxWidth: .infinity)
                    }
                    .allowsHitTesting(model.sessionPage == nil && !compose)
                    .accessibilityHidden(model.sessionPage != nil || compose)
                    .opacity(model.sessionPage == nil && !compose ? 1 : 0)

                    if compose {
                        Compose(model: model, prior: prior, queuedTask: queuedTask, initialProject: project,
                                rotating: rotation, leadGoal: leadGoal) {
                            compose = false
                            model.presentPendingSession()
                        }
                        .transition(.opacity)
                    } else if let session = model.sessionPage {
                        Group {
                            switch session {
                            case .muse(let conversation):
                                MuseSessionView(conversation: conversation, demo: model.demo, back: closeSession, renamed: { title in
                                    model.save { deck in
                                        for index in deck.handoffs.indices where deck.handoffs[index].account.id == conversation.session.account.id
                                            && deck.handoffs[index].sessionID.lowercased() == conversation.session.sessionID.lowercased() {
                                            deck.handoffs[index].title = title
                                        }
                                    }
                                    Task { await model.scan() }
                                }) {
                                    beginCompose(from: conversation.session)
                                }
                            case .provider(let controls):
                                SessionInspector(controls: controls, demo: model.demo, back: closeSession) {
                                    beginCompose(from: controls.session)
                                }
                            }
                        }
                        .id(session.id)
                        .transition(reduceMotion ? .opacity : .offset(x: 24).combined(with: .opacity))
                    }
                }
                .clipped()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.sessionPage?.id)
            }
        }
        .background(ink)
        .task {
            while !Task.isCancelled {
                await model.refresh(force: false)
                await model.dispatchApprovedWork()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task { await model.scan() }
        .onChange(of: page) { _, value in
            if value == .sessions { Task { await model.scan() } }
        }
        .sheet(isPresented: $bookmark) { BookmarkForm(model: model) }
        .sheet(item: $editing) { AccountForm(model: model, account: $0) }
        .sheet(item: $manual) { ReadingForm(model: model, account: $0) }
        .sheet(item: $reference) { SessionReferenceForm(model: model, session: $0) }
        .alert("Turnspan", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") { model.problem = nil }
        } message: { Text(model.problem ?? "") }
    }

    private func beginCompose(from session: Handoff? = nil, task: DevelopmentTask? = nil, rotate: Bool = false, goal: String? = nil) {
        guard !compose else { return }
        prior = session
        queuedTask = task
        rotation = rotate
        leadGoal = goal
        compose = true
    }

    private func closeSession() { model.sessionPage = nil }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Group {
                    if let icon = Self.brandIcon {
                        Image(nsImage: icon).resizable().scaledToFit()
                    } else {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(mint)
                    }
                }
                .frame(width: 39, height: 39)
                .accessibilityHidden(true)
                Text("Turnspan").font(.system(size: 20, weight: .bold, design: .rounded))
            }.padding(.bottom, 26)
            ForEach(Page.allCases, id: \.self) { item in
                Button { closeSession(); page = item } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(page == item ? mint : muted)
                        .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).frame(height: 37)
                        .background(page == item ? mint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if !model.deck.projects.isEmpty {
                Divider().overlay(rule).padding(.top, 4)
                Text("PROJECTS").font(.caption2.weight(.semibold)).foregroundStyle(muted).padding(.horizontal, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(model.deck.projects.prefix(20)) { item in
                            Button {
                                closeSession()
                                project = item.path
                                page = .sessions
                                sessionSearch = ""
                                sessionAccount = ""
                            } label: {
                                Label(item.name, systemImage: "folder")
                                    .font(.caption).lineLimit(1)
                                    .foregroundStyle(page == .sessions && project == item.path ? mint : muted)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(page == .sessions && project == item.path ? mint.opacity(0.10) : .clear,
                                                in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain).help(item.path)
                            if page == .sessions && item.path == project {
                                ForEach(projectThreads(item.path)) { recent in
                                    if let thread = recentHandoff(recent) {
                                        Button {
                                            model.openSession(thread)
                                        } label: {
                                            HStack(spacing: 6) {
                                                Circle().fill(thread.account.provider.tint).frame(width: 5, height: 5)
                                                Text(thread.title).font(.caption2).lineLimit(1)
                                            }
                                            .foregroundStyle(muted)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.leading, 25).padding(.vertical, 5)
                                            .contentShape(Rectangle())
                                        }.buttonStyle(.plain).help(thread.title)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Divider().overlay(rule)
            HStack(alignment: .center, spacing: 8) {
                Circle().fill(mint).frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.demo ? "Demo data" : model.hostName)
                        .font(.system(size: 11, weight: .semibold))
                    Text("Refresh every \(model.deck.interval)m").font(.system(size: 10)).foregroundStyle(muted)
                }
            }.padding(.vertical, 5)
        }
        .padding(.horizontal, 16).padding(.top, 48).padding(.bottom, 18)
        .frame(width: 180)
        .background(rail)
    }

    var toolbar: some View {
        HStack(spacing: 12) {
            Text(compose ? "Draft" : model.sessionPage == nil ? page.rawValue : "Session").font(.system(size: 13, weight: .semibold)).foregroundStyle(muted)
            Spacer()
            Button(action: switchHost) {
                Label(model.remote == nil ? "This Mac" : model.hostName,
                      systemImage: model.remote == nil ? "desktopcomputer" : "network")
            }.help("Choose the Mac that runs your sessions").disabled(compose)
            if let notice = model.notice {
                Text(notice).font(.caption).foregroundStyle(mint)
            } else if let last = model.deck.lastRefresh {
                Text("Checked \(last, style: .relative) ago").font(.caption).foregroundStyle(muted)
            }
            Button {
                Task { await model.refresh() }
            } label: {
                Label(model.refreshing ? "Checking…" : "Refresh", systemImage: "arrow.clockwise")
            }.disabled(model.refreshing).controlSize(.large)
            Button { beginCompose() } label: {
                Label("New session", systemImage: "plus")
            }.buttonStyle(DeckPrimaryButton()).disabled(compose)
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }.padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 12)
    }

    var overview: some View {
        VStack(alignment: .leading, spacing: 24) {
            heading("Subscription headroom", "Track reset windows and see where the next task should run.")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 155), spacing: 14), count: 3), spacing: 14) {
                ForEach(model.deck.accounts) { account in
                    AccountCard(account: account, deck: model.deck) { manual = account }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Next assignments").font(.system(size: 19, weight: .semibold))
                VStack(spacing: 0) {
                    ForEach(Role.allCases) { role in
                        let route = model.deck.assignment(role)
                        HStack(spacing: 12) {
                            Text(role.rawValue).fontWeight(.medium).frame(width: 165, alignment: .leading)
                            if let route {
                                ProviderGlyph(provider: route.account.provider, size: 25)
                                Text(route.account.name).frame(minWidth: 105, alignment: .leading)
                                Spacer()
                                Text(route.reason).foregroundStyle(muted)
                            } else {
                                Text("Waiting for a usable reading").foregroundStyle(muted)
                                Spacer()
                            }
                        }.font(.system(size: 12))
                        .padding(.horizontal, 15).frame(minHeight: 42)
                        if role != Role.allCases.last { Divider().overlay(rule) }
                    }
                }.background(panel, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rule))
            }
        }
    }

    var sessions: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                heading(project.isEmpty ? "Workspace" : URL(fileURLWithPath: project).lastPathComponent,
                        project.isEmpty ? "Start or resume a session across your agents." : project)
                Spacer()
                Button { page = .coordinator } label: { Label("Coordinate", systemImage: "point.3.connected.trianglepath.dotted") }
                Button { bookmark = true } label: { Label("Bookmark link", systemImage: "bookmark") }
            }
            HStack {
                TextField("Search sessions", text: $sessionSearch).textFieldStyle(.roundedBorder)
                Picker("Project", selection: $project) {
                    Text("All projects").tag("")
                    ForEach(model.deck.projects) { Text($0.name).tag($0.path) }
                }.fixedSize()
                Picker("Account", selection: $sessionAccount) {
                    Text("All accounts").tag("")
                    ForEach(model.deck.accounts.filter(\.enabled)) { Text($0.name).tag($0.id) }
                }.fixedSize()
                Button(model.scanning ? "Finding sessions…" : "Scan now") { Task { await model.scan() } }
                    .disabled(model.demo || model.scanning || model.refreshing)
            }
            let bookmarked = model.deck.handoffs.reversed().filter {
                matches($0.title, directory: $0.directory, accountID: $0.account.id)
            }
            if !bookmarked.isEmpty {
                Text("Bookmarks and handoffs").font(.headline)
                ForEach(bookmarked) { session in sessionRow(session, recent: false) }
            }
            let sessions = Sessions.sorted(model.deck.recentSessions?.values.flatMap { $0 } ?? []).filter {
                matches($0.title, directory: $0.directory, accountID: $0.accountID)
            }
            Text("Recent sessions").font(.headline)
            if sessions.isEmpty {
                Text(model.demo ? "Switch to live data to find your sessions." : "No matching provider sessions.")
                    .foregroundStyle(muted).padding(.vertical, 6)
            }
            LazyVStack(spacing: 7) {
                ForEach(sessions) { session in
                    if let record = recentHandoff(session) { sessionRow(record, recent: true) }
                }
            }
            ForEach(model.deck.accounts.filter { $0.enabled && (sessionAccount.isEmpty || sessionAccount == $0.id) }) { account in
                if let error = model.deck.sessionErrors?[account.id] {
                    Text("\(account.name) · \(error)").font(.caption).foregroundStyle(muted)
                }
            }
        }
    }

    private func recentHandoff(_ recent: RecentSession) -> Handoff? {
        guard let account = model.deck.accounts.first(where: { $0.id == recent.accountID && $0.enabled }) else { return nil }
        let bookmark = model.deck.handoffs.first { saved in
            guard saved.account.id == account.id, !saved.sessionID.isEmpty else { return false }
            if saved.sessionID == recent.reference { return true }
            guard account.provider == .codex, let id = Self.providerThreadID(recent.reference) else { return false }
            return Self.providerThreadID(saved.sessionID) == id
        }
        var record = recent.handoff(for: account, reference: bookmark?.sessionID)
        if let bookmark { record.id = bookmark.id }
        else if let id = Self.providerThreadID(recent.reference) { record.id = id }
        return record
    }

    private static func providerThreadID(_ reference: String) -> UUID? {
        UUID(uuidString: URL(string: reference)?.lastPathComponent ?? reference)
    }

    private func projectThreads(_ path: String) -> [RecentSession] {
        let accounts = Set(model.deck.accounts.filter(\.enabled).map(\.id))
        let recent = Sessions.sorted(model.deck.recentSessions?.values.flatMap { $0 } ?? [])
        return Array(recent.lazy.filter { $0.directory == path && accounts.contains($0.accountID) }.prefix(4))
    }

    private func matches(_ title: String, directory: String, accountID: String) -> Bool {
        (sessionAccount.isEmpty || accountID == sessionAccount) && (sessionSearch.isEmpty
            || title.localizedCaseInsensitiveContains(sessionSearch)
            || directory.localizedCaseInsensitiveContains(sessionSearch))
    }

    private func sessionRow(_ session: Handoff, recent: Bool) -> some View {
        HStack(spacing: 12) {
            ProviderGlyph(provider: session.account.provider)
            VStack(alignment: .leading, spacing: 4) {
                Text(session.title).fontWeight(.semibold).lineLimit(1).help(session.title)
                let modelSettings = [session.options?.model, session.options?.effort?.label].compactMap { $0 }.filter { !$0.isEmpty }
                Text(([session.account.name] + modelSettings + [session.directory,
                    session.date.formatted(date: .abbreviated, time: .shortened)]).filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if session.sessionID.isEmpty {
                Button("Add link or ID") { reference = session }
            } else {
                Button("Open in Turnspan") { model.openSession(session) }
            }
            Button("Handoff…") { beginCompose(from: session) }
            Menu {
                if !session.sessionID.isEmpty {
                    Button(model.remote != nil ? "Open on host" : session.account.provider == .muse ? "Open in Terminal" : "Open in provider") { model.reopen(session) }
                }
                if recent {
                    Button("Bookmark") {
                        model.save { deck in
                            guard !deck.handoffs.contains(where: { $0.sessionID == session.sessionID && $0.account.id == session.account.id }) else { return }
                            deck.handoffs.append(session)
                        }
                    }
                    Button("Copy title") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.title, forType: .string)
                    }
                } else {
                    Button("Edit link or ID") { reference = session }
                    Button("Remove from Turnspan", role: .destructive) {
                        model.save { $0.handoffs.removeAll { $0.id == session.id } }
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
        }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    var accounts: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                heading("Accounts", "Connect agent subscriptions and manage the profiles on \(model.hostName).")
                Spacer()
                Button("Discover installed") { Task { await model.discoverAccounts() } }
                    .disabled(model.demo)
                Menu {
                    ForEach(Provider.allCases, id: \.self) { provider in
                        let exists = model.deck.accounts.contains { $0.provider == provider }
                        Button(exists && provider.profileVariable != nil ? "Another \(provider.name) account" : provider.name) {
                            Task {
                                do { editing = try await model.host.call(.draftAccount(provider)) }
                                catch { model.problem = error.localizedDescription }
                            }
                        }.disabled(exists && provider.profileVariable == nil)
                    }
                } label: {
                    Label("Add account", systemImage: "plus")
                }.disabled(model.demo)
            }
            if model.deck.accounts.isEmpty {
                Label("Add an account or discover agents already installed on this Mac.", systemImage: "person.crop.circle.badge.plus")
                    .foregroundStyle(muted).padding(14)
            }
            ForEach(model.deck.accounts) { account in
                HStack(spacing: 12) {
                    ProviderGlyph(provider: account.provider)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.name).fontWeight(.semibold)
                        Text(model.deck.subscriptionLabel(for: account)).font(.caption).foregroundStyle(muted)
                        if model.deck.duplicateAccountIDs?.contains(account.id) == true {
                            Text("Uses an existing sign-in").font(.caption2).foregroundStyle(.orange)
                        } else if let plan = model.deck.detectedPlans?[account.id] {
                            Text("Detected from the signed-in CLI").font(.caption2).foregroundStyle(mint)
                                .help("Checked " + plan.checkedAt.formatted())
                        } else if !account.plan.isEmpty {
                            Text("Manual label").font(.caption2).foregroundStyle(muted)
                        }
                    }
                    Spacer()
                    Text("Stop at \(account.ceiling)%").monospacedDigit().foregroundStyle(muted)
                    Button("Enter usage") { manual = account }
                    Button("Edit") { editing = account }
                    Toggle("Enable \(account.name)", isOn: Binding(get: { account.enabled }, set: { enabled in
                        model.save { deck in
                            if let i = deck.accounts.firstIndex(where: { $0.id == account.id }) { deck.accounts[i].enabled = enabled }
                        }
                    })).labelsHidden().toggleStyle(.switch).tint(mint)
                }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 12))
            }
            Stepper("Refresh interval · \(model.deck.interval) minutes", value: Binding(get: { model.deck.interval }, set: { value in
                model.save { $0.interval = value }
            }), in: 15...720, step: 15).frame(maxWidth: 365)
        }
    }

    var routing: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Role preferences", "Adjust the order for each role. Headroom and burn rate can move a lower-ranked account up.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 265), spacing: 14)], spacing: 14) {
                ForEach(Role.allCases) { role in
                    VStack(alignment: .leading, spacing: 9) {
                        Text(role.rawValue).font(.headline).padding(.bottom, 5)
                        let order = model.deck.order(for: role)
                        ForEach(Array(order.enumerated()), id: \.element) { index, id in
                            if let account = model.deck.accounts.first(where: { $0.id == id }) {
                                HStack {
                                    ProviderGlyph(provider: account.provider, size: 23)
                                    Text(account.name).foregroundStyle(account.enabled ? Color.primary : muted)
                                    Spacer()
                                    Button { move(id, role: role, by: -1) } label: { Image(systemName: "chevron.up") }
                                        .disabled(index == 0).accessibilityLabel("Raise \(account.name)")
                                    Button { move(id, role: role, by: 1) } label: { Image(systemName: "chevron.down") }
                                        .disabled(index == order.count - 1).accessibilityLabel("Lower \(account.name)")
                                }.font(.system(size: 12))
                            }
                        }
                    }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    func move(_ id: String, role: Role, by delta: Int) {
        model.save { deck in
            var order = deck.order(for: role)
            guard let index = order.firstIndex(of: id), order.indices.contains(index + delta) else { return }
            order.swapAt(index, index + delta)
            deck.preferences[role.rawValue] = order
        }
    }
}

func heading(_ title: String, _ subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.system(size: 30, weight: .bold, design: .rounded)).tracking(-0.8)
        Text(subtitle).font(.system(size: 13)).foregroundStyle(muted)
    }.frame(maxWidth: .infinity, alignment: .leading)
}

struct ProviderGlyph: View {
    let provider: Provider
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: provider.icon)
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundStyle(provider.tint)
            .frame(width: size, height: size)
            .background(provider.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

struct AccountCard: View {
    let account: Account
    let deck: Deck
    let manual: () -> Void

    var body: some View {
        let reading = deck.latest(account.id)
        let issue = deck.errors[account.id]
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                ProviderGlyph(provider: account.provider)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(deck.subscriptionLabel(for: account))
                        .font(.system(size: 10)).foregroundStyle(muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if account.enabled {
                    Button(action: manual) { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.plain).foregroundStyle(muted).help("Enter usage")
                }
            }
            if !account.enabled {
                Text("Disabled").font(.system(size: 19, weight: .semibold)).foregroundStyle(muted).padding(.top, 6)
            } else if let reading, let quota = reading.quotas.max(by: { $0.used < $1.used }) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(Int(100 - quota.used))%").font(.system(size: 32, weight: .semibold, design: .monospaced))
                    Text("left").font(.system(size: 11)).foregroundStyle(muted)
                    Spacer()
                    Text(quota.label).font(.system(size: 10)).foregroundStyle(muted).lineLimit(1)
                }
                GeometryReader { proxy in
                    Capsule().fill(rule).overlay(alignment: .leading) {
                        Capsule().fill(quota.used >= Double(account.ceiling) ? Color.orange : account.provider.tint)
                            .frame(width: proxy.size.width * quota.used / 100)
                    }
                }.frame(height: 5).accessibilityLabel("\(Int(quota.used)) percent used")
                HStack {
                    Text(quota.resets == nil ? "Reset unavailable" : "Reset \(countdown(quota.resets))")
                    Spacer()
                    if let rate = deck.burn(account.id, quota: quota) {
                        Text("+\(rate, specifier: "%.1f") pp/h")
                    }
                }.font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                if reading.quotas.count > 1 {
                    DisclosureGroup("All quota windows") {
                        ForEach(reading.quotas) { quota in
                            HStack {
                                Text(quota.label)
                                Spacer()
                                Text("\(Int(quota.used))% · \(countdown(quota.resets))")
                            }.padding(.top, 4)
                        }
                    }.font(.caption2).foregroundStyle(muted)
                }
                Text(reading.source + " · " + reading.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(muted)
            } else {
                Text("Awaiting usage").font(.system(size: 19, weight: .semibold)).padding(.top, 6)
            }
            if let issue {
                Text(issue).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(15).frame(minHeight: 167)
            .background(panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rule))
    }
}

struct DeckPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isEnabled ? ink : muted)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(isEnabled ? mint.opacity(configuration.isPressed ? 0.75 : 1) : rule,
                        in: RoundedRectangle(cornerRadius: 8))
    }
}
