import Foundation
@testable import ShiftCore

@main
struct ShiftCoreTests {
    static func main() async throws {
        let checks = Self()
        checks.testContinuationStaysOnCurrentAccountUntilItsCutoff()
        checks.testReviewCanExcludeTheWholeAuthorProvider()
        checks.testExpiredQuotaAndOldReadingsRequireFreshData()
        checks.testBurnDoesNotUseReadingsFromPreviousWindow()
        try checks.testClaudeUsageAndResetNearNewYear()
        try checks.testUsagePayloadsAndDeepLinkValidation()
        try checks.testStoreKeepsBookmarksAndManualUpdates()
        try checks.testFlexibleAccountProfiles()
        try checks.testDesktopSessionMetadataAndWorkspaceHandoff()
        try checks.testSessionActivityAndReplyTargets()
        try checks.testAntigravityDesktopDatabase()
        try checks.testManualSessionOptions()
        try checks.testCoordinatorAssignmentsAndBatches()
        try checks.testPlannerClientsAndDependencies()
        checks.testPlannerModelPresets()
        checks.testAgentModelMenus()
        checks.testMuseCommandIDs()
        try checks.testMuseTimelineAndTitles()
        try checks.testLiveProviderProgress()
        try checks.testStoreDirectoryAcrossRename()
        try checks.testSSHHostArguments()
        try checks.testAnalyticsMeasurements()
        try checks.testGitClaudeAttribution()
        try checks.testTaskRotationPreservesDependencies()
        checks.testSubscriptionLabels()
        print("25 Turnspan checks passed.")
        let environment = ProcessInfo.processInfo.environment
        if let echo = environment["TURNSPAN_MUSE_ECHO_WRAPPER"] ?? environment["SHIFTDECK_MUSE_ECHO_WRAPPER"] {
            try await checks.testLiveMuseEcho(binary: echo)
            print("Muse streaming and same-session reattach passed.")
        }
    }

    func check(_ condition: @autoclosure () -> Bool, line: UInt = #line) {
        precondition(condition(), "Check failed at line \(line)")
    }

    func equal<T: Equatable>(_ lhs: T, _ rhs: T, line: UInt = #line) {
        precondition(lhs == rhs, "Check failed at line \(line): \(String(describing: lhs)) != \(String(describing: rhs))")
    }

    func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw DeckError("Unexpected nil in check.") }
        return value
    }

    func testContinuationStaysOnCurrentAccountUntilItsCutoff() {
        let now = Date.now
        var deck = Deck.demo(now: now)
        equal(deck.route(.implementer, keeping: "claude-a", now: now)?.account.id, "claude-a")
        check(deck.route(.implementer, keeping: "claude-a", forceSwitch: true, now: now)?.account.id != "claude-a")
        deck.accounts[1].stopAt = 62
        equal(deck.route(.implementer, keeping: "claude-a", now: now)?.account.id, "codex")
    }

    func testReviewCanExcludeTheWholeAuthorProvider() {
        let now = Date.now
        var deck = Deck.demo(now: now)
        for index in deck.accounts.indices { deck.accounts[index].enabled = deck.accounts[index].provider == .claude }
        check(deck.route(.reviewer, avoiding: .claude, now: now) == nil)
        check(deck.route(.reviewer, now: now) != nil)
    }

    func testExpiredQuotaAndOldReadingsRequireFreshData() {
        let now = Date.now
        var deck = Deck.demo(now: now)
        for index in 1..<deck.accounts.count { deck.accounts[index].enabled = false }
        check(deck.route(.planner, now: now.addingTimeInterval(5 * 3600)) == nil)
        deck.record(Reading(date: now, source: "Test", quotas: [
            Quota("Weekly", used: 18, resets: now.addingTimeInterval(-1))
        ]), for: "codex")
        check(deck.route(.planner, now: now) == nil)
    }

    func testBurnDoesNotUseReadingsFromPreviousWindow() {
        let now = Date.now
        var deck = Deck()
        let reset = now.addingTimeInterval(3600)
        deck.record(Reading(date: now.addingTimeInterval(-7200), source: "Test", quotas: [
            Quota("Weekly", used: 98, resets: now.addingTimeInterval(-3600))
        ]), for: "codex")
        deck.record(Reading(date: now, source: "Test", quotas: [Quota("Weekly", used: 5, resets: reset)]), for: "codex")
        check(deck.burn("codex", quota: deck.latest("codex")!.quotas[0], now: now) == nil)
    }

    func testClaudeUsageAndResetNearNewYear() throws {
        let anchor = try unwrap(ISO8601DateFormatter().date(from: "2026-12-31T22:00:00Z"))
        let quotas = Usage.claude("""
            Current week (all models): 8% used · resets Jan 2 at 5pm (America/Los_Angeles)
            Current session: 25% used · resets 8:30pm (America/Los_Angeles)
            """, now: anchor)
        equal(quotas.map(\.used), [8, 25])
        equal(quotas[0].resets, ISO8601DateFormatter().date(from: "2027-01-03T01:00:00Z"))
        equal(quotas[1].resets, ISO8601DateFormatter().date(from: "2027-01-01T04:30:00Z"))
    }

    func testUsagePayloadsAndDeepLinkValidation() throws {
        let response = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":44,"windowDurationMins":10080,"resetsAt":1797896051}}}}"#
        equal(Usage.codex(response).first?.used, 44)
        equal(Usage.quota(["usedPercent": 9, "resetsAtMs": 1793961242000], label: "Muse")?.resets,
                       Date(timeIntervalSince1970: 1793961242))
        let agy = try unwrap(Usage.json(#"{"quotas":[{"modelGroup":"Gemini","limit":"Weekly","remaining":"70%","resetsAt":"2026-12-15T23:00:00Z"}]}"#))
        equal(Usage.antigravity(agy).first?.used, 30)
        let link = "codex://threads/00000000-0000-4000-8000-000000000001?hostId=remote-control%3Astudio"
        equal(try Launch.bookmark(link), .codex)
        let draft = try unwrap(Launch.draftURL(provider: .codex, task: "Update C++ & Swift", path: "/tmp/a+b"))
        check(draft.absoluteString.contains("C%2B%2B"))
        check(draft.absoluteString.contains("a%2Bb"))
        let claude = try unwrap(Launch.draftURL(provider: .claude, task: "Continue work", path: "/tmp/repo"))
        equal(claude.host, "code")
        equal(claude.path, "/new")
        check(claude.absoluteString.contains("folder="))
        check((try? Launch.bookmark("file:///tmp/test.command")) == nil)
    }

    func testGitClaudeAttribution() throws {
        let now = try unwrap(Sessions.isoDate("2026-12-16T19:00:00Z"))
        let start = now.addingTimeInterval(-86_400)
        let claude = "Claude Opus <noreply@anthropic.com>"
        let marked = ["2026-12-16T18:30:00Z", "local@example.com", "Fix an edge case", claude].joined(separator: "\u{1f}")
        let second = ["2026-12-16T16:30:00Z", "local@example.com", "Fix another case",
                      "Developer <local@example.com>\u{1e}" + claude].joined(separator: "\u{1f}")
        let spoofed = ["2026-12-16T18:10:00Z", "local@example.com", "Other provider",
                       "Claude with a different domain <noreply@example.com>"].joined(separator: "\u{1f}")
        let older = ["2026-12-15T18:30:00Z", "local@example.com", "Older work", claude].joined(separator: "\u{1f}")
        let dates = GitAnalytics.authoredDates([marked, marked, second, spoofed, older].joined(separator: "\n"), start: start, now: now)
        equal(dates.count, 2)
        equal(dates.filter { now.timeIntervalSince($0) <= 3_600 }.count, 1)
    }

    func testAnalyticsMeasurements() throws {
        let time = "2026-12-15T20:00:00Z"
        let day = try unwrap(ISO8601DateFormatter().date(from: time))
        func measure(_ provider: Provider, rows: [[String: Any]]) throws -> WorkVolume {
            let parser = AnalyticsLogParser(provider: provider, calendar: .current, tailOnly: false)
            for row in rows {
                var stamped = row
                if stamped["recorded_at"] == nil { stamped["timestamp"] = time }
                parser.accept(try JSONSerialization.data(withJSONObject: stamped))
            }
            return try unwrap(parser.finish().values.first)
        }
        let usage: [String: Any] = ["input_tokens": 800, "cached_input_tokens": 500, "output_tokens": 15]
        let token: [String: Any] = ["type": "token_usage_record", "payload": ["response_id": "response", "usage": usage]]
        let codex = try measure(.codex, rows: [token, token,
            ["payload": ["type": "token_count", "info": ["total_token_usage": usage]]],
            ["payload": ["type": "task_complete", "turn_id": "turn"]],
            ["payload": ["type": "item_completed", "item": ["type": "CommandExecution", "status": "completed",
                "id": "check", "exit_code": 0, "command": ["/bin/zsh", "-lc", "cd /tmp && swift test"]]]],
            ["payload": ["type": "item_completed", "item": ["type": "CommandExecution", "status": "completed",
                "id": "commit", "exit_code": 0, "command": ["/bin/zsh", "-lc", "git commit -m Test"],
                "aggregated_output": "[main 1234abc] Test"]]],
            ["payload": ["type": "item_completed", "item": ["type": "FileChange", "status": "completed", "id": "patch",
                "changes": ["file.swift": ["type": "update", "unified_diff": "--- a/file.swift\n+++ b/file.swift\n@@ -1 +1,2 @@\n-old\n+first\n+second"]]]]]
        ])
        equal(codex.tokens, TokenVolume(input: 800, cachedInput: 500, output: 15))
        equal(codex.lines, LineVolume(added: 2, removed: 1))
        equal(codex.completedTurns, 1)
        equal(codex.checksPassed, 1)
        equal(codex.commits, 1)

        let claudeRow: [String: Any] = ["type": "assistant", "requestId": "request", "message": [
            "id": "message", "stop_reason": "end_turn", "usage": ["input_tokens": 8, "cache_read_input_tokens": 90,
                "cache_creation_input_tokens": 20, "output_tokens": 40]]]
        let resultWithCommit: [String: Any] = [
            "type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "structured", "content": "Committed"]]],
            "toolUseResult": ["gitOperation": ["commit": ["sha": "abcdef0123456789abcdef0123456789abcdef01"]]]
        ]
        let resultFailed: [String: Any] = [
            "type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "failed", "is_error": true]]],
            "toolUseResult": ["gitOperation": ["commit": ["sha": "112233445566"]]]
        ]
        let claude = try measure(.claude, rows: [claudeRow, claudeRow,
            resultWithCommit, resultWithCommit, resultFailed,
            ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "bash", "name": "Bash",
                "input": ["command": "git -C \"/tmp/a project\" commit -m changes"]]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "bash",
                "content": [["type": "text", "text": "  [main 123abce] changes"]]]]]]
        ])
        equal(claude.commits, 2)
        equal(claude.tokens, TokenVolume(input: 118, cachedInput: 90, output: 40))
        equal(claude.completedTurns, 1)

        let google = try measure(.antigravity, rows: [
            ["type": "USER_INPUT"],
            ["type": "PLANNER_RESPONSE", "status": "DONE", "input_tokens": 22, "cache_read_tokens": 50,
             "output_tokens": 8, "content": "Complete"]
        ])
        equal(google.tokens, TokenVolume(input: 72, cachedInput: 50, output: 8))
        equal(google.completedTurns, 1)
        equal(google.lines, nil)

        let muse = try measure(.muse, rows: [
            ["recorded_at": day.timeIntervalSince1970 * 1_000_000, "payload": ["kind": "run", "event": [
                "kind": "model_completed", "usage": ["input_tokens": 200, "cached_tokens": 100, "output_tokens": 10]]]],
            ["payload": ["kind": "run", "run_id": "run", "event": ["kind": "terminal", "terminal": "completed"]]]
        ])
        equal(muse.tokens?.total, 210)
        equal(muse.completedTurns, 1)
        equal(Deck().monthlyPrice(for: "codex"), nil)
    }

    func testSSHHostArguments() throws {
        check((try? SSHHost(destination: "-oProxyCommand=id")) == nil)
        check((try? SSHHost(destination: "bad host")) == nil)
        check((try? SSHHost(destination: "studio", executable: "~/bin/turnspan")) == nil)
        let host = try SSHHost(destination: "user@studio.local", executable: "/Users/user's Mac/turnspan")
        let arguments = host.arguments(for: .request)
        check(arguments.contains("BatchMode=yes"))
        check(arguments.contains("StrictHostKeyChecking=yes"))
        check(arguments.contains("ForwardAgent=no"))
        equal(arguments.suffix(2).first, "user@studio.local")
        equal(arguments.last, #"exec '/Users/user'"'"'s Mac/turnspan' host-request"#)
    }

    func testStoreDirectoryAcrossRename() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let current = support.appending(path: "Turnspan", directoryHint: .isDirectory)
        let legacy = support.appending(path: "Shiftdeck", directoryHint: .isDirectory)
        equal(Store.defaultDirectory(in: support), current)

        try Store(directory: legacy).update { $0.interval = 75 }
        equal(Store.defaultDirectory(in: support), legacy)
        equal(try Store(directory: Store.defaultDirectory(in: support)).read().interval, 75)
    }

    func testFlexibleAccountProfiles() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = home.appending(path: "Store")
        var deck = Deck()
        deck.accounts = []
        AccountProfiles.discover(in: &deck, store: store, home: home, installed: { $0 == .codex })
        equal(deck.accounts.map(\.provider), [.codex])

        let first = try AccountProfiles.newAccount(.claude, existing: deck.accounts, store: store)
        check(first.configDirectory.isEmpty)
        try AccountProfiles.save(first, to: &deck)
        let second = try AccountProfiles.newAccount(.codex, existing: deck.accounts, store: store)
        let third = try AccountProfiles.newAccount(.claude, existing: deck.accounts, store: store)
        try AccountProfiles.save(second, to: &deck)
        try AccountProfiles.save(third, to: &deck)
        check(second.id != third.id && second.configDirectory != third.configDirectory)
        equal(Commands.environment(second)["CODEX_HOME"], AccountProfiles.canonical(second.configDirectory))
        equal(Commands.environment(third)["CLAUDE_CONFIG_DIR"], AccountProfiles.canonical(third.configDirectory))
        check(!second.supportsDesktop)
        check(!third.supportsDesktop)

        var configured = second
        let prototype = home.appending(path: "codex-fixture")
        let expectedHome = AccountProfiles.canonical(second.configDirectory)
        let script = """
        #!/bin/sh
        test "$CODEX_HOME" = '\(expectedHome)' || exit 3
        read -r first
        read -r second
        read -r third
        /usr/bin/printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt","planType":"pro","email":"fixture@example.com"}}}'
        """
        try FileManager.default.createDirectory(atPath: expectedHome, withIntermediateDirectories: true)
        try Data(script.utf8).write(to: prototype)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: prototype.path)
        configured.binary = prototype.path
        let status = AccountSetupStatus.read(configured, peers: [])
        equal(status.signedIn, true)
        equal(status.plan, "ChatGPT Pro")

        var duplicate = second
        duplicate.configDirectory = ""
        check((try? AccountProfiles.save(duplicate, to: &deck)) == nil)
        check(Launch.desktopApplication(for: third, home: home) == nil)

        let fakeLauncher = "/Applications/Claude (Research).app"
        var custom = third
        custom.desktopAppPath = fakeLauncher
        equal(Launch.desktopApplication(for: custom, home: home)?.path, fakeLauncher)
        check(custom.supportsDesktop)

        let desktop = home.appending(path: "Library/Application Support/Research Workspace/claude-code-sessions")
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        AccountProfiles.discover(in: &deck, store: store, home: home, installed: { _ in false })
        AccountProfiles.discover(in: &deck, store: store, home: home, installed: { _ in false })
        equal(deck.accounts.count, 5)
        equal(deck.accounts.last?.desktopDataDirectory.map { AccountProfiles.canonical($0) }, AccountProfiles.canonical(desktop.deletingLastPathComponent().path))

        let legacy = Account(id: "claude-b", provider: .claude, name: "Claude · Secondary", plan: "",
                             configDirectory: "~/.config/shiftdeck/claude-secondary")
        var unconfigured = Deck()
        unconfigured.accounts.append(legacy)
        AccountProfiles.migrate(&unconfigured, home: home.appending(path: "empty"))
        equal(unconfigured.accounts.filter { $0.provider == .claude }.count, 1)
        var established = Deck()
        established.accounts.append(legacy)
        AccountProfiles.migrate(&established, home: home)
        equal(established.accounts.last?.id, legacy.id)
        equal(established.accounts.last?.desktopDataDirectory.map { AccountProfiles.canonical($0) }, AccountProfiles.canonical(desktop.deletingLastPathComponent().path))
        equal(established.accounts.last?.configDirectory, legacy.configDirectory)
        established.duplicateAccountIDs = [legacy.id]
        established.record(Reading(source: "Fixture", quotas: [Quota("Weekly", used: 5)]), for: legacy.id)
        check(established.route(.implementer, keeping: legacy.id) == nil)
    }

    func testDesktopSessionMetadataAndWorkspaceHandoff() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let index = home.appending(path: "Library/Application Support/Claude-Account2/claude-code-sessions/account/org")
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        let id = "local_00000000-0000-4000-8000-000000000001"
        let record = ["sessionId": id, "title": "Recent project", "cwd": "/tmp/work", "lastActivityAt": 1797896051000] as [String: Any]
        try JSONSerialization.data(withJSONObject: record).write(to: index.appending(path: id + ".json"))
        var archived = record
        archived["isArchived"] = true
        try JSONSerialization.data(withJSONObject: archived).write(to: index.appending(path: "local_archived.json"))
        var account = Account.standard(.claude)
        account.desktopDataDirectory = home.appending(path: "Library/Application Support/Claude-Account2").path
        let rows = try Sessions.claude(account, home: home)
        equal(rows.count, 1)
        equal(rows.first?.reference, "claude://claude.ai/epitaxy/" + id)
        equal(rows.first?.updated, Date(timeIntervalSince1970: 1797896051))
        let notes = home.appending(path: "HANDOFF.md")
        try Data("Next step".utf8).write(to: notes)
        equal(Continuation.workspaceHandoff(in: home.path)?.path, notes.path)
        for name in [".shiftdeck", ".turnspan"] {
            let folder = home.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let handoff = folder.appending(path: "handoff.md")
            try Data("Next step".utf8).write(to: handoff)
            equal(Continuation.workspaceHandoff(in: home.path)?.path, handoff.path)
        }
        let agy = Sessions.antigravityRows("00000000-0000-4000-8000-000000000001   81.3 MB  2026-11-20 14:30  idle  Queue work",
                                           account: Account.standard(.antigravity))
        equal(agy.first?.title, "Queue work")
    }

    func testSessionActivityAndReplyTargets() throws {
        let claudeRow = try unwrap(Usage.json(#"{"type":"assistant","uuid":"sample","message":{"content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"Visible answer"}]}}"#))
        let activity = ActivityReader.parseClaude([claudeRow])
        equal(activity.messages.first?.text, "Visible answer")
        equal(ActivityReader.claudeRemoteID("https://claude.ai/code/cse_000000000000000000000000"), "cse_000000000000000000000000")
        check(ActivityReader.claudeRemoteID("https://example.com/code/cse_000000000000000000000000") == nil)
        check(ActivityReader.claudeRemoteID("local_00000000-0000-4000-8000-000000000001") == nil)

        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        let binary = scratch.appending(path: "claude-fixture")
        let log = scratch.appending(path: "received")
        let remote = "cse_000000000000000000000000"
        let script = """
        #!/bin/sh
        [ "$1" = '-p' ] && [ "$2" = '--cloud' ] && [ "$3" = '\(remote)' ] || exit 4
        /bin/cat > '\(log.path)'
        /usr/bin/printf '%s\n' '{"ok":true,"session_id":"\(remote)"}'
        """
        try Data(script.utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        var account = Deck().accounts[1]
        account.binary = binary.path
        var session = Handoff(account: account, role: .implementer, title: "Fixture", directory: "", desktop: true)
        session.sessionID = "https://claude.ai/code/\(remote)"
        let reader = try ActivityReader.connect(session)
        try reader.send("Continue the test.")
        equal(try String(contentsOf: log, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "Continue the test.")
    }

    func testAntigravityDesktopDatabase() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appending(path: ".gemini/antigravity")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "conversation_summaries.db")
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE conversation_summaries(conversation_id,title,preview,workspace_uris,last_modified_time,parent_conversation_id,step_count,source);
        INSERT INTO conversation_summaries VALUES('00000000-0000-4000-8000-000000000001','Desktop chat','','["file:///tmp/project"]','2026-12-16T03:10:18Z','',4,'');
        """
        _ = try Commands.run("/usr/bin/sqlite3", [file.path, sql], account: Account.standard(.antigravity), timeout: 5)
        let sessions = try Sessions.antigravity(Account.standard(.antigravity), home: home)
        equal(sessions.first?.title, "Desktop chat")
        equal(sessions.first?.directory, "/tmp/project")
        check(sessions.first?.desktop == true)
    }

    func testManualSessionOptions() throws {
        let options = SessionOptions(model: "model-name", effort: .high)
        equal(try options.arguments(for: .codex, prompt: "--literal"), [
            "--model", "model-name", "-c", "model_reasoning_effort=\"high\"", "--", "--literal"
        ])
        equal(try options.arguments(for: .claude, prompt: "task"), ["--model", "model-name", "--effort", "high", "--", "task"])
        equal(try options.arguments(for: .muse, prompt: "task"), ["--model", "model-name", "--reasoning-effort", "high", "--", "task"])
        let agy = SessionOptions(model: "gemini-4-neon-low", effort: .high)
        equal(try agy.arguments(for: .antigravity, prompt: "task"), [
            "--model", "gemini-4-neon", "--effort", "high", "--prompt-interactive=task"
        ])
        check((try? SessionOptions(model: "--unsafe").arguments(for: .grok, prompt: "task")) == nil)
        let grok = Account.standard(.grok)
        let transport = try options.grokACPArguments()
        equal(transport, ["--no-auto-update", "agent", "--model", "model-name", "--reasoning-effort", "high", "stdio"])
        try HostProviderStartup(account: grok, arguments: transport, directory: "/tmp").validate()
        check((try? HostProviderStartup(account: grok, arguments: ["--no-auto-update", "agent", "--always-approve", "stdio"], directory: nil).validate()) == nil)
    }

    func testSubscriptionLabels() {
        equal(Subscriptions.codex(["account": ["type": "chatgpt", "planType": "pro"]]), "ChatGPT Pro")
        equal(Subscriptions.codex(["account": ["type": "apiKey"]]), nil)
        equal(Subscriptions.claude(plan: "max", tier: "max_20x"), "Claude Max 20×")
        equal(Subscriptions.muse(["allowance": ["tier": "Muse Code Power Usage"]]), "Muse Code Power Usage")
        equal(Subscriptions.muse(["allowance": ["window": ["used": 0]]]), nil)
        var deck = Deck()
        let account = deck.accounts[0]
        equal(deck.subscriptionLabel(for: account), "Plan unavailable")
        deck.detectedPlans = [account.id: DetectedPlan(name: "ChatGPT Pro", checkedAt: .now)]
        equal(deck.subscriptionLabel(for: account), "ChatGPT Pro")
    }

    func testTaskRotationPreservesDependencies() throws {
        var deck = Deck.demo()
        let project = try unwrap(WorkspaceProject(path: "/tmp/rotation"))
        let original = Handoff(account: deck.accounts[0], role: .implementer, title: "Implement",
                               directory: project.path, desktop: false)
        let next = Handoff(account: deck.accounts[1], role: .implementer, title: "Implement",
                           directory: project.path, desktop: false)
        var work = DevelopmentTask(title: "Implement", prompt: "Finish the work", project: project, role: .implementer)
        work.phase = .opened
        work.accountID = original.account.id
        work.launchedSession = original.id
        let review = DevelopmentTask(title: "Review", prompt: "Review the change", project: project, role: .reviewer,
                                     prerequisites: [work.id])
        deck.developmentTasks = [work, review]
        let token = UUID()
        try deck.claimRotation(work.id, from: original.id, to: next.account.id, token: token)
        check(!deck.isReady(review))
        check((try? deck.claimRotation(work.id, from: original.id, to: next.account.id, token: UUID())) == nil)
        deck.cancelRotation(work.id, token: token)
        equal(deck.developmentTasks?.first?.launchedSession, original.id)
        try deck.claimRotation(work.id, from: original.id, to: next.account.id, token: token)
        try deck.finishRotation(work.id, token: token, session: next)
        equal(deck.developmentTasks?.first?.launchedSession, next.id)
        equal(deck.developmentTasks?.first?.accountID, next.account.id)
        equal(deck.authorProvider(for: review), .claude)
        check(!deck.isReady(review))
        deck.updateTask(work.id) { $0.phase = .completed }
        check(deck.isReady(review))
    }

    func testCoordinatorAssignmentsAndBatches() throws {
        let project = try unwrap(WorkspaceProject(path: "/tmp/project-a"))
        let other = try unwrap(WorkspaceProject(path: "/tmp/project-b"))
        let a = DevelopmentTask(title: "Implement", prompt: "Build feature", project: project, role: .implementer)
        let b = DevelopmentTask(title: "Additional work", prompt: "Build helper", project: project, role: .implementer)
        let c = DevelopmentTask(title: "Other project", prompt: "Fix bug", project: other, role: .implementer)
        var review = DevelopmentTask(title: "Review", prompt: "Review feature", project: project,
                                      role: .reviewer, prerequisites: [a.id])
        review.automaticDispatch = true
        var deck = Deck()
        for account in deck.accounts where account.enabled {
            deck.record(Reading(source: "Fixture", quotas: [Quota("Weekly", used: 25)]), for: account.id)
        }
        deck.developmentTasks = [a, b, c, review]
        let assignments = deck.taskAssignments()
        check(assignments[a.id]?.account.id != assignments[b.id]?.account.id)
        check(assignments[review.id] == nil)
        equal(deck.dispatchCandidates().map(\.id), [a.id, c.id])
        check(deck.dispatchCandidates(automaticOnly: true).isEmpty)
        let account = try unwrap(assignments[a.id]?.account)
        try deck.claim(a.id, accountID: account.id)
        equal(deck.dispatchCandidates().map(\.id), [c.id])
        check(deck.dispatchCandidates(automaticOnly: true).isEmpty)
        deck.updateTask(a.id) { $0.phase = .completed }
        check(deck.isReady(review))
        check(deck.taskAssignments()[review.id]?.account.provider != account.provider)
        equal(deck.dispatchCandidates(automaticOnly: true).map(\.id), [review.id])
    }

    func testAgentModelMenus() {
        for provider in Provider.allCases {
            let choices = AgentModel.presets(for: provider)
            check(!choices.isEmpty)
            equal(Set(choices.map(\.id)).count, choices.count)
        }
        equal(AgentModel.cliModels("Fetching available models...\ngemini-4-neon-low\tGemini 4 Neon (Low)\ngemini-4-neon-low\tDuplicate",
                                   provider: .antigravity), [AgentModel("gemini-4-neon-low", "Gemini 4 Neon (Low)")])
        equal(AgentModel.cliModels("muse-spark-1.3\nmuse-ember-1.1\nError: request failed", provider: .muse).map(\.id),
              ["muse-spark-1.3", "muse-ember-1.1"])
        equal(AgentModel.cliModels("Default model: grok-4.6\nAvailable models:\n  * grok-4.6 (default)\n  - grok-4.5",
                                   provider: .grok), [AgentModel("grok-4.6", "Grok 4.6"), AgentModel("grok-4.5", "Grok 4.5")])
        equal(AgentModel.codexModels(["data": [["model": "gpt-6-luna", "displayName": "GPT-6 Luna"],
                                              ["model": "hidden-model", "hidden": true],
                                              ["model": "gpt-6-luna"]]]), [AgentModel("gpt-6-luna", "GPT-6 Luna")])
    }

    func testMuseCommandIDs() {
        let first = MuseClient.newID()
        let second = MuseClient.newID()
        check(UUID(uuidString: first) != nil)
        check(first.split(separator: "-")[2].first == "7")
        check(first != second)
    }

    func testMuseTimelineAndTitles() throws {
        let fixture = #"""
        {"recorded_at":1800000000000000,"id":"p","payload_type":"runtime.session","payload":{"kind":"run","event":{"kind":"started","prompt":{"text":"Fix the migration"}}}}
        {"recorded_at":1800000000500000,"payload_type":"runtime.session","payload":{"kind":"run","event":{"kind":"assistant_tool_calls_committed","tool_calls":[{"call_id":"c","name":"edit_file","args":"{\"file_path\":\"src/migrate.swift\"}"}]}}}
        {"recorded_at":1800000001000000,"payload_type":"tool_batch.effect.started","payload":{"kind":"tool_batch_effect","event":{"kind":"started","task_id":"t","call_id":"c","tool_name":"edit_file"}}}
        {"recorded_at":1800000001500000,"payload_type":"runtime.session","payload":{"kind":"task","event":{"kind":"tool_output_ref","task_id":"t","output_ref":{"patch_summary":{"added":3,"removed":1}}}}}
        {"recorded_at":1800000002000000,"payload_type":"tool_batch.effect.terminal","payload":{"kind":"tool_batch_effect","event":{"kind":"terminal","task_id":"t","outcome":{"kind":"completed","task_completion":{"kind":"terminal","terminal":{"kind":"completed"}}}}}}
        {"recorded_at":1800000002100000,"payload_type":"runtime.session","payload":{"kind":"run","event":{"kind":"tool_result_batch_committed","results":[{"tool_call_id":"c","text":"Patched"}]}}}
        {"recorded_at":1800000002200000,"payload_type":"runtime.session","payload":{"kind":"run","event":{"kind":"todo_snapshot_updated","items":[{"text":"Run migration tests","status":"in_progress"}]}}}
        {"recorded_at":1800000002300000,"payload_type":"runtime.session","payload":{"kind":"run","event":{"kind":"assistant_message_committed","message_id":"r","text":"Tests pass."}}}
        """#
        let rows = fixture.split(whereSeparator: \.isNewline).compactMap { Usage.json(String($0)) }
        equal(rows.count, 8)
        let activity = ActivityReader.parseMuse(rows)
        let work = try unwrap(activity.work.first)
        equal(activity.messages.map(\.author), ["You", "Muse"])
        equal(work.kind, "Edit")
        equal(work.title, "src/migrate.swift")
        equal(work.state, "Completed")
        equal(work.started?.timeIntervalSince1970, 1_800_000_001)
        equal(work.durationMs, 1_000)
        equal(work.added, 3)
        equal(work.removed, 1)
        equal(work.output, "Patched")
        check(activity.checklist?.first?.isActive == true)
        equal(Sessions.museTitle(["title": "Fix database migration", "name": "crystal-gibbous"], folder: nil), "Fix database migration")
        let handoff = Continuation.prompt(task: "Finish the database migration", handoff: "Notes")
        equal(Sessions.museTitle(["name": "crystal-gibbous", "firstUserPrompt": handoff], folder: nil), "Finish the database migration")
        equal(Sessions.museTitle(["name": "crystal-gibbous"], folder: "/tmp/workspace"), "workspace · Muse")
        equal(museVisibleOutput(#"{"chunk_id":"fixture","output":"1 test passed"}"#), "1 test passed")
        let archive = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: archive) }
        let olderPlan = #"{"payload":{"kind":"run","event":{"kind":"todo_snapshot_updated","items":[{"text":"Check archive","status":"completed"}]}}}"#
        try (olderPlan + "\n" + String(repeating: "x", count: 2_140_000)).write(to: archive, atomically: true, encoding: .utf8)
        let session = Handoff(account: Account.standard(.muse), role: .implementer, title: "Archive test", directory: "", desktop: false)
        let reader = ActivityReader(session: session, reply: nil, file: archive, workerDirectory: nil, initialStatus: nil, antigravityDB: nil)
        equal(try reader.read().checklist?.first?.text, "Check archive")
    }

    func testLiveProviderProgress() throws {
        func rows(_ json: String) -> [Usage.Object] {
            json.split(whereSeparator: \.isNewline).compactMap { Usage.json(String($0)) }
        }
        let claude = ActivityReader.parseClaude(rows(#"""
        {"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskCreate","id":"a","input":{"subject":"Run unit tests"}},{"type":"tool_use","name":"Bash","id":"b","input":{"description":"Verify output","command":"swift test"}}]}}
        {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a","content":"Task #1 created successfully."}]},"toolUseResult":{"task":{"id":"1"}}}
        {"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskUpdate","id":"c","input":{"taskId":"1","status":"in_progress","activeForm":"Running unit tests"}}]}}
        {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"c","content":"Task updated."}]}}
        """#))
        equal(claude.checklist?.first?.text, "Run unit tests")
        equal(claude.checklist?.first?.activeText, "Running unit tests")
        check(claude.checklist?.first?.isActive == true)
        check(claude.work.first(where: { $0.id == "b" })?.isActive == true)
        let codex = ActivityReader.parseCodex(rows(#"""
        {"type":"response_item","payload":{"type":"function_call","name":"update_plan","arguments":"{\"plan\":[{\"step\":\"Apply fixes\",\"status\":\"completed\"}],\"explanation\":\"Plan revised\"}"}}
        {"type":"event_msg","payload":{"type":"exec_command_begin","call_id":"cmd","command":["swift","test"]}}
        {"type":"event_msg","payload":{"type":"exec_command_end","call_id":"cmd","exit_code":1,"aggregated_output":"test failure"}}
        """#))
        equal(codex.planNote, "Plan revised")
        check(codex.checklist?.first?.isComplete == true)
        equal(codex.work.first?.state, "Failed")
        equal(codex.work.first?.output, "test failure")
        let antigravity = ActivityReader.parseAntigravity(rows(#"""
        {"status":"DONE","tool_calls":[{"name":"update_steps","args":{"steps":[{"title":"Run tests","status":"in_progress"}]}}]}
        """#))
        check(antigravity.checklist?.first?.isActive == true)
        let reset = try unwrap(SessionChecklistItem.decode([], textKey: "content"))
        check(reset.isEmpty)
        let grok = ActivityReader.parseGrok(rows(#"""
        {"method":"session/update","timestamp":1800000000100,"params":{"sessionId":"g","update":{"sessionUpdate":"plan","entries":[{"content":"Run tests","status":"completed"}]}}}
        {"method":"session/update","timestamp":1800000000200,"params":{"sessionId":"g","update":{"sessionUpdate":"tool_call","toolCallId":"a","title":"Run checks","rawInput":{"command":"swift test"},"_meta":{"x.ai/tool":{"name":"bash"}}}}}
        {"method":"session/update","timestamp":1800000000300,"params":{"sessionId":"g","update":{"sessionUpdate":"tool_call_update","toolCallId":"a","status":"completed","content":[{"content":{"type":"text","text":"Passed"}}]}}}
        {"method":"session/update","timestamp":1800000000400,"params":{"sessionId":"wrong","update":{"sessionUpdate":"plan","entries":[]}}}
        {"method":"session/update","timestamp":1800000000500,"params":{"sessionId":"g","update":{"sessionUpdate":"subagent_spawned","subagent_id":"sub","description":"Review test coverage"}}}
        """#), sessionID: "g")
        check(grok.checklist?.first?.isComplete == true)
        check(grok.work.contains { $0.kind == "Subagent" && $0.isActive })
        equal(grok.work.first { $0.id == "a" }?.output, "Passed")
        equal(grok.work.first { $0.id == "a" }?.detail, "swift test")
        check(grok.work.first { $0.id == "a" }?.isActive == false)
    }

    @MainActor
    func testLiveMuseEcho(binary: String) async throws {
        var account = Account(id: "muse-test", provider: .muse, name: "Muse echo", plan: "")
        account.binary = binary
        let id = MuseClient.newID()
        let owner = try MuseClient(account: account, sessionID: id)
        defer { owner.close() }
        try await owner.initialize()
        let start = try await owner.request("session/start", [
            "sessionId": id, "commandId": MuseClient.newID(), "approvalMode": "onRequest",
            "workspaceRoot": FileManager.default.temporaryDirectory.path
        ])
        let session = try unwrap(start["session"] as? MuseClient.Object)
        equal(session["sessionId"] as? String, id)
        let cursor = try unwrap(start["viewCursor"] as? String)
        var finalAnswer: String?
        var completed = false
        owner.onEvent = { method, event in
            if method == "turn/completed" { completed = event["terminal"] as? String == "completed" }
            if method == "item/completed", let item = event["item"] as? MuseClient.Object,
               item["kind"] as? String == "agentMessage" { finalAnswer = item["text"] as? String }
        }
        _ = try await owner.request("view/subscribe", ["sessionId": id, "after": cursor])
        let named = try await owner.request("session/rename", [
            "sessionId": id, "commandId": MuseClient.newID(), "name": "Turnspan echo check"
        ])
        let canonicalName = try unwrap(named["name"] as? String)
        equal(canonicalName.lowercased(), "turnspan echo check")
        let sent = try await owner.request("turn/start", [
            "sessionId": id, "commandId": MuseClient.newID(), "ifBusy": "queue",
            "input": [
                ["type": "text", "text": "Echo this **formatted** test message."],
                ["type": "image", "mediaType": "image/png", "base64Data":
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0ioAAAAASUVORK5CYII="]
            ]
        ])
        equal(sent["status"] as? String, "accepted")
        let deadline = Date.now.addingTimeInterval(10)
        while !completed, Date.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        check(completed)
        check(finalAnswer?.contains("formatted") == true)

        let peer = try MuseClient(account: account, sessionID: id)
        defer { peer.close() }
        try await peer.initialize()
        let reopened = try await peer.request("session/resume", [
            "sessionId": id, "commandId": MuseClient.newID(), "history": "snapshot"
        ])
        equal((reopened["session"] as? MuseClient.Object)?["sessionId"] as? String, id)
        equal((reopened["session"] as? MuseClient.Object)?["name"] as? String, canonicalName)
        let history = try unwrap(reopened["history"] as? MuseClient.Object)
        equal(history["mode"] as? String, "snapshot")
        let snapshot = try unwrap((history["snapshot"] as? MuseClient.Object)?["state"] as? MuseClient.Object)
        let items = try unwrap(snapshot["items"] as? [MuseClient.Object])
        check(items.contains { $0["kind"] as? String == "agentMessage" })
    }

    func testPlannerModelPresets() {
        for provider in PlannerProvider.allCases {
            let ids = provider.modelPresets.map(\.id)
            equal(Set(ids).count, ids.count)
            equal(PlannerConfiguration(provider: provider).model, provider.recommendedModel.id)
            equal(PlannerConfiguration(provider: provider, model: "fixed-custom-model").model, "fixed-custom-model")
        }
        equal(PlannerConfiguration().model, "gpt-6-luna")
        equal(PlannerProvider.anthropic.recommendedModel.id, "claude-sonnet-5-5")
        equal(PlannerProvider.openRouter.recommendedModel.id, "openai/gpt-6-luna")
    }

    func testPlannerClientsAndDependencies() throws {
        let project = try unwrap(WorkspaceProject(path: "/tmp/example"))
        let fixture = #"{"tasks":[{"title":"Build","prompt":"Implement it","role":"Implementer","dependsOn":[]},{"title":"Check","prompt":"Review it","role":"Independent reviewer","dependsOn":[0]}]}"#
        let plan = try DevelopmentPlanner.decode(text: fixture, project: project)
        equal(plan.count, 2)
        equal(plan[1].prerequisites, [plan[0].id])
        check((try? DevelopmentPlanner.decode(text: fixture.replacingOccurrences(of: "[0]", with: "[1]"), project: project)) == nil)

        let replies: [(PlannerProvider, [String: Any])] = [
            (.openAI, ["output": [["type": "message", "content": [["type": "output_text", "text": fixture]]]]]),
            (.anthropic, ["content": [["type": "text", "text": fixture]]]),
            (.openRouter, ["choices": [["message": ["content": fixture]]]])
        ]
        for (provider, reply) in replies {
            let request = try DevelopmentPlanner.request(goal: "Do work", configuration: PlannerConfiguration(provider: provider, model: "example-model"), key: "fixture-key")
            equal(request.url, provider.endpoint)
            equal(request.httpMethod, "POST")
            equal(request.value(forHTTPHeaderField: provider == .anthropic ? "x-api-key" : "Authorization"),
                  provider == .anthropic ? "fixture-key" : "Bearer fixture-key")
            let body = try unwrap(Usage.json(String(decoding: request.httpBody ?? Data(), as: UTF8.self)))
            equal(body["model"] as? String, "example-model")
            let text = try DevelopmentPlanner.responseText(JSONSerialization.data(withJSONObject: reply), provider: provider)
            equal(text, fixture)
        }
    }

    func testStoreKeepsBookmarksAndManualUpdates() throws {
        let location = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        let store = Store(directory: location)
        let link = "codex://threads/00000000-0000-4000-8000-000000000001?hostId=remote-control%3Astudio"
        try store.update { deck in
            var entry = Handoff(account: Account.standard(.codex), role: .implementer, title: "Remote session", directory: "", desktop: true)
            entry.sessionID = link
            deck.handoffs.append(entry)
        }
        try store.update { $0.recordManual("codex", quota: Quota("Weekly", used: 88)) }
        let deck = try store.read()
        equal(deck.handoffs.first?.sessionID, link)
        equal(deck.latest("codex")?.quotas.first?.used, 88)
    }
}
