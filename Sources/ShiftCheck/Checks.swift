import Foundation
@testable import ShiftCore

@main
struct ShiftCoreTests {
    static func main() throws {
        let checks = Self()
        checks.testContinuationStaysOnCurrentAccountUntilItsCutoff()
        checks.testReviewCanExcludeTheWholeAuthorProvider()
        checks.testExpiredQuotaAndOldReadingsRequireFreshData()
        checks.testBurnDoesNotUseReadingsFromPreviousWindow()
        try checks.testClaudeUsageAndResetNearNewYear()
        try checks.testUsagePayloadsAndDeepLinkValidation()
        try checks.testStoreKeepsBookmarksAndManualUpdates()
        try checks.testSecondaryClaudeLauncher()
        try checks.testDesktopSessionMetadataAndWorkspaceHandoff()
        print("9 Shiftdeck checks passed.")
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

    func testSecondaryClaudeLauncher() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let discovered = home.appending(path: "Applications/Claude (Account 2).app", directoryHint: .isDirectory)
        var account = Deck().accounts[2]
        check(Launch.desktopApplication(for: account, home: home) == nil)
        try FileManager.default.createDirectory(at: discovered, withIntermediateDirectories: true)
        equal(Launch.desktopApplication(for: account, home: home)?.path, discovered.path)
        account.desktopAppPath = "/Applications/Claude (Research).app"
        equal(Launch.desktopApplication(for: account, home: home)?.path, "/Applications/Claude (Research).app")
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
        let rows = try Sessions.claude(Deck().accounts[2], home: home)
        equal(rows.count, 1)
        equal(rows.first?.reference, "claude://claude.ai/epitaxy/" + id)
        equal(rows.first?.updated, Date(timeIntervalSince1970: 1797896051))
        let notes = home.appending(path: "HANDOFF.md")
        try Data("Next step".utf8).write(to: notes)
        equal(Continuation.workspaceHandoff(in: home.path)?.path, notes.path)
        let agy = Sessions.antigravityRows("00000000-0000-4000-8000-000000000001   81.3 MB  2026-11-20 14:30  idle  Queue work",
                                           account: Deck().accounts[3])
        equal(agy.first?.title, "Queue work")
    }

    func testStoreKeepsBookmarksAndManualUpdates() throws {
        let location = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        let store = Store(directory: location)
        let link = "codex://threads/00000000-0000-4000-8000-000000000001?hostId=remote-control%3Astudio"
        try store.update { deck in
            var entry = Handoff(account: deck.accounts[0], role: .implementer, title: "Remote session", directory: "", desktop: true)
            entry.sessionID = link
            deck.handoffs.append(entry)
        }
        try store.update { $0.recordManual("codex", quota: Quota("Weekly", used: 88)) }
        let deck = try store.read()
        equal(deck.handoffs.first?.sessionID, link)
        equal(deck.latest("codex")?.quotas.first?.used, 88)
    }
}
