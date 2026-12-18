import AppKit
import CryptoKit
import Darwin
import Foundation

/// An SSH destination already authenticated and trusted by the user's OpenSSH configuration.
public struct SSHHost: Codable, Equatable, Hashable, Sendable {
    public let destination: String
    public let executable: String

    public init(destination: String, executable: String = "") throws {
        let name = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.:@-]{0,253}$"#, options: .regularExpression) != nil,
              name.filter({ $0 == "@" }).count <= 1 else {
            throw DeckError("Enter an SSH host alias or user@hostname.")
        }
        guard path.isEmpty || path.hasPrefix("/") && !path.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw DeckError("Use an absolute path to turnspan on the remote Mac.")
        }
        self.destination = name
        self.executable = path
    }

    /// Arguments are passed directly to OpenSSH. Only the executable path needs remote shell quoting.
    func arguments(for command: HostCommand) -> [String] {
        let launch: String
        if executable.isEmpty {
            let helper = "Turnspan.app/Contents/Helpers/turnspan"
            launch = """
            for turnspan in "$HOME/Applications/\(helper)" "/Applications/\(helper)" "$HOME/.local/bin/turnspan"; do
                if [ -x "$turnspan" ]; then exec "$turnspan" \(command.rawValue); fi
            done
            printf '%s\\n' 'Install Turnspan on the remote Mac or enter its CLI path in Advanced.' >&2
            exit 127
            """
        } else {
            let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
            launch = "exec \(quoted) \(command.rawValue)"
        }
        return ["-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "ClearAllForwardings=yes",
                "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                destination, launch]
    }

    fileprivate func run(_ request: Data) throws -> Data {
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let outputURL = temporary.appending(path: "reply")
        let errorURL = temporary.appending(path: "error")
        try Data().write(to: outputURL)
        try Data().write(to: errorURL)
        let output = try FileHandle(forWritingTo: outputURL)
        let errors = try FileHandle(forWritingTo: errorURL)
        defer { try? output.close(); try? errors.close() }
        let input = Pipe()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments(for: .request)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 115, execute: deadline)
        defer { deadline.cancel() }
        var writeFailure: Error?
        do { try input.fileHandleForWriting.write(contentsOf: request) }
        catch { writeFailure = error }
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let diagnostic = String(decoding: (try? Data(contentsOf: errorURL))?.prefix(800) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if diagnostic.hasPrefix("Usage") {
                throw DeckError("Update Turnspan on \(destination) before connecting.")
            }
            throw DeckError(diagnostic.isEmpty ? "The request to \(destination) did not complete." : diagnostic)
        }
        if let writeFailure { throw writeFailure }
        return try Data(contentsOf: outputURL)
    }
}

public enum HostCommand: String {
    case request = "host-request"
    case provider = "host-provider"
}

public struct HostSnapshot: Codable, Sendable {
    public let name: String
    public let deck: Deck
    public let revision: String

    init(_ deck: Deck) throws {
        name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        self.deck = deck
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        revision = SHA256.hash(data: try encoder.encode(deck)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct HostCommit: Codable, Sendable {
    public let applied: Bool
    public let snapshot: HostSnapshot
}

public struct HostActivity: Codable, Sendable {
    public let activity: SessionActivity
    public let canReply: Bool
}

public struct HostFolder: Codable, Sendable {
    public struct Entry: Codable, Identifiable, Sendable {
        public let path: String
        public let directory: Bool
        public var id: String { path }
        public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    }

    public let path: String
    public let parent: String?
    public let entries: [Entry]
}

public enum HostOperation: Codable, Sendable {
    case snapshot
    case refresh(force: Bool)
    case scan
    case analytics(days: Int)
    case commit(revision: String, deck: Deck)
    case models(Account)
    case activity(Handoff)
    case reply(Handoff, text: String)
    case museTerminalOnly(Account, id: String)
    case project(String)
    case folder(String)
    case handoff(String)
    case readNotes(String)
    case launch(Account, Role, title: String, prompt: String, directory: String, desktop: Bool,
                pasteManually: Bool, options: SessionOptions)
    case reopen(Handoff)
    case signIn(Account, email: String?)
    case claudeStatus(Account, primary: Account?)
    case accountSetupStatus(Account)
    case draftAccount(Provider)
    case saveAccount(Account)
    case discoverAccounts
    case desktopApp(Account)
    case validApp(String)
    case profile(Account)
    case plannerHasKey(PlannerProvider)
    case plannerSetKey(PlannerProvider, String)
    case plannerRemoveKey(PlannerProvider)
    case plan(goal: String, project: WorkspaceProject, configuration: PlannerConfiguration)
}

private struct HostRequest: Codable {
    let version: Int
    let operation: HostOperation
}

private struct RevisionConflict: Error {
    let snapshot: HostSnapshot
}

private struct HostReply: Codable {
    var value: Data?
    var error: String?
}

public struct HostAccess: Sendable {
    public let remote: SSHHost?
    private static let version = 1

    public init(remote: SSHHost? = nil) { self.remote = remote }

    public func call<Value: Decodable>(_ operation: HostOperation, as type: Value.Type = Value.self) async throws -> Value {
        let value: Data
        if let remote {
            let request = try JSONEncoder().encode(HostRequest(version: Self.version, operation: operation))
            let reply = try await Task.detached {
                try JSONDecoder().decode(HostReply.self, from: remote.run(request))
            }.value
            guard let result = reply.value else { throw DeckError(reply.error ?? "The host returned an empty reply.") }
            value = result
        } else {
            value = try await Self.perform(operation, store: Store())
        }
        return try JSONDecoder().decode(type, from: value)
    }

    public func perform(_ operation: HostOperation) async throws {
        let _: Bool = try await call(operation)
    }

    public static func serveRequest() async throws {
        let input = FileHandle.standardInput
        var request = Data()
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            request.append(chunk)
            guard request.count < 32 * 1024 * 1024 else { throw DeckError("The host request exceeded 32 MB.") }
        }
        let reply: HostReply
        do {
            struct Version: Decodable { let version: Int }
            guard try JSONDecoder().decode(Version.self, from: request).version == Self.version else {
                throw DeckError("Use matching versions of Turnspan on both Macs.")
            }
            let envelope = try JSONDecoder().decode(HostRequest.self, from: request)
            reply = HostReply(value: try await perform(envelope.operation, store: Store(), receivesRemoteLaunches: true))
        } catch {
            reply = HostReply(error: error.localizedDescription)
        }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(reply))
    }

    private static func perform(_ operation: HostOperation, store: Store, receivesRemoteLaunches: Bool = false) async throws -> Data {
        let encoder = JSONEncoder()
        switch operation {
        case .snapshot: return try encoder.encode(HostSnapshot(store.read()))
        case .refresh(let force): return try await encoder.encode(HostSnapshot(store.refresh(force: force)))
        case .scan: return try await encoder.encode(HostSnapshot(store.refreshSessions()))
        case .analytics(let days): return try encoder.encode(Analytics.report(store: store, days: days))
        case .commit(let revision, let replacement):
            do {
                let deck = try store.update { current in
                    let snapshot = try HostSnapshot(current)
                    guard snapshot.revision == revision else { throw RevisionConflict(snapshot: snapshot) }
                    current = replacement
                }
                return try encoder.encode(HostCommit(applied: true, snapshot: HostSnapshot(deck)))
            } catch let conflict as RevisionConflict {
                return try encoder.encode(HostCommit(applied: false, snapshot: conflict.snapshot))
            }
        case .models(let account): return try encoder.encode(AgentModel.available(for: account))
        case .activity(let session):
            let reader = try ActivityReader.connect(session)
            return try encoder.encode(HostActivity(activity: reader.read(), canReply: reader.reply != nil))
        case .reply(let session, let text): try ActivityReader.connect(session).send(text)
        case .museTerminalOnly(let account, let id):
            return try encoder.encode(MuseClient.isTerminalOnly(account, sessionID: id))
        case .project(let path):
            guard let project = WorkspaceProject(path: path), isDirectory(project.path) else {
                throw DeckError("Choose an existing project folder on the selected Mac.")
            }
            return try encoder.encode(project)
        case .folder(let path): return try encoder.encode(folder(path))
        case .handoff(let folder):
            let notes = try Continuation.workspaceHandoff(in: folder).map { try Continuation.readNotes(at: $0) }
            return try encoder.encode(notes)
        case .readNotes(let path):
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            return try encoder.encode(Continuation.readNotes(at: url))
        case let .launch(account, role, title, prompt, directory, desktop, pasteManually, options):
            let session = try await Launch.start(account: account, role: role, title: title, prompt: prompt,
                directory: directory, desktop: desktop, pasteManually: pasteManually, options: options)
            if receivesRemoteLaunches && pasteManually {
                await MainActor.run {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("Role: \(role.rawValue)\n\n\(prompt)", forType: .string)
                }
            }
            return try encoder.encode(session)
        case .reopen(let session): try await Launch.reopen(session)
        case .signIn(let account, let email):
            var deck = try store.read()
            try AccountProfiles.save(account, to: &deck)
            guard let profile = deck.accounts.first(where: { $0.id == account.id }) else { throw DeckError("Account unavailable.") }
            try await Launch.signIn(profile, email: email)
        case .draftAccount(let provider):
            return try encoder.encode(AccountProfiles.newAccount(provider, existing: store.read().accounts, store: store.directory))
        case .accountSetupStatus(let account):
            return try encoder.encode(AccountSetupStatus.read(account, peers: store.read().accounts))
        case .saveAccount(let account):
            return try encoder.encode(store.update { try AccountProfiles.save(account, to: &$0) })
        case .discoverAccounts:
            return try encoder.encode(store.discoverAccounts())
        case .claudeStatus(let account, let primary):
            return try encoder.encode(ClaudeConnection.check(account, primary: primary))
        case .desktopApp(let account): return try encoder.encode(Launch.desktopApplication(for: account)?.path)
        case .validApp(let path):
            let expanded = (path as NSString).expandingTildeInPath
            return try encoder.encode(expanded.hasPrefix("/") && expanded.hasSuffix(".app") && Bundle(path: expanded)?.executableURL != nil)
        case .profile(let account):
            return try encoder.encode(AccountProfiles.profileKey(account))
        case .plannerHasKey(let provider): return try encoder.encode(PlannerKeychain.read(provider) != nil)
        case .plannerSetKey(let provider, let key): try PlannerKeychain.write(key, provider: provider)
        case .plannerRemoveKey(let provider): try PlannerKeychain.remove(provider)
        case let .plan(goal, project, configuration):
            return try await encoder.encode(DevelopmentPlanner.propose(goal: goal, project: project, configuration: configuration))
        }
        return try encoder.encode(true)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    private static func folder(_ path: String) throws -> HostFolder {
        let url = path.isEmpty ? URL.homeDirectory
            : URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                               options: [.skipsHiddenFiles])
        let entries = files.compactMap { file -> HostFolder.Entry? in
            guard let values = try? file.resourceValues(forKeys: [.isDirectoryKey]), let directory = values.isDirectory else { return nil }
            return HostFolder.Entry(path: file.path, directory: directory)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return HostFolder(path: url.path, parent: url.path == "/" ? nil : url.deletingLastPathComponent().path, entries: entries)
    }
}

/// Only session transports are allowed through the bridge. Provider arguments stay separate from the SSH shell.
struct HostProviderStartup: Codable {
    let account: Account
    let arguments: [String]
    let directory: String?

    func validate() throws {
        let allowed: Bool
        switch account.provider {
        case .muse:
            allowed = arguments.count == 3 && arguments.prefix(2) == ["attach", "--stdio"]
                && UUID(uuidString: arguments[2]) != nil
        case .codex: allowed = arguments == ["app-server", "--stdio"] || arguments == ["app-server", "proxy"]
        case .antigravity: allowed = arguments == ["acp"]
        case .grok:
            allowed = Self.validGrokArguments(arguments)
        default: allowed = false
        }
        guard allowed else { throw DeckError("The host does not support this session transport.") }
    }

    private static func validGrokArguments(_ arguments: [String]) -> Bool {
        guard arguments.count >= 3, arguments.prefix(2) == ["--no-auto-update", "agent"],
              arguments.last == "stdio" else { return false }
        let flags = Array(arguments.dropFirst(2).dropLast())
        var options = SessionOptions()
        for index in stride(from: 0, to: flags.count, by: 2) {
            guard flags.indices.contains(index + 1) else { return false }
            switch flags[index] {
            case "--model": options.model = flags[index + 1]
            case "--reasoning-effort":
                guard let effort = Effort(rawValue: flags[index + 1]) else { return false }
                options.effort = effort
            default: return false
            }
        }
        return (try? options.grokACPArguments()) == arguments
    }

}

extension HostAccess {
    public static func serveProvider() throws {
        // Read the launch frame without buffering any of the provider's stdio protocol.
        var header = Data()
        let input = FileHandle.standardInput
        while let byte = try input.read(upToCount: 1)?.first, byte != 0x0a {
            header.append(byte)
            guard header.count < 64 * 1024 else { throw DeckError("Session launch metadata is too large.") }
        }
        let startup = try JSONDecoder().decode(HostProviderStartup.self, from: header)
        try startup.validate()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try Commands.binary(startup.account))
        process.arguments = startup.arguments
        process.environment = Commands.environment(startup.account)
        if let directory = startup.directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        process.standardInput = input
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DeckError("The provider session connection closed.") }
    }
}
