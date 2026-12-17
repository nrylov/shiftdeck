import AppKit
import Foundation

public enum Launch {
    @MainActor
    public static func start(account: Account, role: Role, title: String, prompt: String,
                             directory: String, desktop: Bool, pasteManually: Bool = false,
                             options: SessionOptions = .init()) async throws -> Handoff {
        let path = (directory as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw DeckError("Choose an existing workspace folder.") }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !prompt.contains("\u{0}") else { throw DeckError("Write a valid task prompt.") }

        let actualDesktop = desktop && account.provider.desktop
        if !actualDesktop && prompt.utf8.count > 95_000 { throw DeckError("Keep terminal prompts under 95 KB.") }
        var reference = ""
        let task = "Role: \(role.rawValue)\n\n\(prompt)"
        if actualDesktop, let app = desktopApplication(for: account) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        } else if actualDesktop {
            try open(draftURL(provider: account.provider, task: pasteManually ? " " : task, path: path))
        } else {
            var arguments = try options.arguments(for: account.provider, prompt: task)
            if account.provider == .claude || account.provider == .grok {
                reference = UUID().uuidString.lowercased()
                arguments.insert(contentsOf: ["--session-id", reference], at: 0)
            }
            try await terminal(account, arguments: arguments, path: path)
        }
        var session = Handoff(account: account, role: role, title: title, directory: path, desktop: actualDesktop)
        session.sessionID = reference
        if !actualDesktop && options.isConfigured { session.options = options }
        return session
    }

    public static func desktopApplication(for account: Account, home: URL = .homeDirectory) -> URL? {
        guard account.provider == .claude else { return nil }
        if let path = account.desktopAppPath, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        guard account.id == "claude-b" else { return nil }
        let existing = home.appending(path: "Applications/Claude (Account 2).app", directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: existing.path) ? existing : nil
    }

    static func draftURL(provider: Provider, task: String, path: String) -> URL? {
        var link = URLComponents()
        link.scheme = provider.rawValue
        if provider == .claude {
            link.host = "code"
            link.path = "/new"
            link.queryItems = [URLQueryItem(name: "q", value: task), URLQueryItem(name: "folder", value: path)]
        } else {
            link.host = provider == .codex ? "new" : "open"
            link.queryItems = [URLQueryItem(name: "prompt", value: task)]
            if provider == .codex { link.queryItems?.append(URLQueryItem(name: "path", value: path)) }
        }
        // Desktop handlers commonly decode queries as HTML form data.
        link.percentEncodedQuery = link.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return link.url
    }

    public static func bookmark(_ reference: String) throws -> Provider {
        guard let url = URLComponents(string: reference), url.user == nil, url.password == nil else {
            throw DeckError("Enter a provider session link.")
        }
        if url.scheme == "codex", url.host == "threads", UUID(uuidString: String(url.path.dropFirst())) != nil {
            return .codex
        }
        if url.scheme == "https", url.host == "antigravity.google.com", !url.path.isEmpty {
            return .antigravity
        }
        if url.scheme == "claude", url.host == "claude.ai", url.path.hasPrefix("/epitaxy/local_"),
           UUID(uuidString: String(url.path.dropFirst("/epitaxy/local_".count))) != nil {
            return .claude
        }
        if url.scheme == "https", url.host == "claude.ai", url.path.hasPrefix("/code/"), url.path.count > 6 {
            return .claude
        }
        throw DeckError("Use a Codex thread, Antigravity web session, or Claude Code web session link.")
    }

    @MainActor
    public static func reopen(_ handoff: Handoff) async throws {
        let reference = handoff.sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = handoff.account
        if reference.contains("://") {
            _ = try bookmark(reference)
            if reference.hasPrefix("claude://"), let app = desktopApplication(for: account) {
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
                return
            }
            try open(URL(string: reference))
            return
        }
        guard !reference.isEmpty, !reference.hasPrefix("-"), !reference.contains("\u{0}") else {
            throw DeckError("Add a saved provider session ID or link.")
        }
        switch (account.provider, handoff.desktop) {
        case (.codex, true):
            guard UUID(uuidString: reference) != nil else { throw DeckError("Enter a Codex thread UUID.") }
            try open(URL(string: "codex://threads/\(reference)"))
        case (.claude, true):
            if desktopApplication(for: account) != nil {
                throw DeckError("Open this Claude launcher and select the local session there, or save its web session link.")
            }
            let binary = try Commands.binary(account)
            let directory = URL(fileURLWithPath: handoff.directory)
            try await Task.detached {
                _ = try Commands.run(binary, ["--desktop", "--resume", reference], account: account, directory: directory)
            }.value
        case (.antigravity, true):
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") else {
                throw DeckError("Antigravity Desktop is unavailable.")
            }
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: .init())
        case (.antigravity, false):
            try await terminal(account, arguments: ["--conversation", reference], path: workspace(handoff))
        case (.claude, false), (.grok, _):
            try await terminal(account, arguments: ["--resume", reference], path: workspace(handoff))
        case (.muse, _):
            let attachable = try await Task.detached {
                try MuseClient.attachability(account, sessionID: reference)
            }.value
            if attachable == false {
                throw DeckError("This session is already running in Muse's terminal. Switch to that window, or exit the session there before resuming.")
            }
            try await terminal(account, arguments: [attachable == true ? "attach" : "resume", reference], path: workspace(handoff))
        case (.codex, false):
            try await terminal(account, arguments: ["resume", reference], path: workspace(handoff))
        }
    }

    @MainActor
    public static func signIn(_ account: Account, email: String? = nil) async throws {
        var arguments = ["login"]
        if account.provider == .claude {
            if account.id == "claude-b" {
                guard let profile = Commands.profile(account), profile.hasPrefix("/"),
                      URL(fileURLWithPath: profile).standardizedFileURL.resolvingSymlinksInPath()
                        != URL.homeDirectory.appending(path: ".claude").standardizedFileURL.resolvingSymlinksInPath() else {
                    throw DeckError("Set a separate absolute Claude Code directory before signing in.")
                }
            }
            arguments = ["auth", "login", "--claudeai"]
            if let email, !email.isEmpty { arguments += ["--email=\(email)"] }
        }
        try await terminal(account, arguments: arguments, path: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    private static func workspace(_ handoff: Handoff) -> String {
        handoff.directory.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : handoff.directory
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    @MainActor
    private static func terminal(_ account: Account, arguments: [String], path: String) async throws {
        let command = try ([Commands.binary(account)] + arguments).map(quote).joined(separator: " ")
        let dir = FileManager.default.temporaryDirectory.appending(path: "Turnspan-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let script = dir.appending(path: "Turnspan.command")
        let dropped = Set(ProcessInfo.processInfo.environment.keys).subtracting(Commands.environment(account).keys)
        var content = "#!/bin/sh\n/bin/rm -f -- \"$0\"\n/bin/rmdir -- \(quote(dir.path))\n"
        let unset = dropped.union(["CLAUDE_CONFIG_DIR", "OPENAI_API_KEY", "CODEX_API_KEY", "ANTHROPIC_API_KEY",
                                   "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "GOOGLE_API_KEY",
                                   "GEMINI_API_KEY", "META_API_KEY", "XAI_API_KEY", "GROK_API_KEY",
                                   "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY"])
        content += "unset \(unset.sorted().joined(separator: " "))\n"
        if let profile = Commands.profile(account) {
            content += "export CLAUDE_CONFIG_DIR=\(quote(profile))\n"
        }
        content += "cd -- \(quote(path)) || exit 1\nexec \(command)\n"
        do {
            try Data(content.utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                throw DeckError("Terminal is unavailable.")
            }
            _ = try await NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: .init())
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    @MainActor
    private static func open(_ url: URL?) throws {
        guard let url, NSWorkspace.shared.urlForApplication(toOpen: url) != nil,
              NSWorkspace.shared.open(url) else { throw DeckError("No application could open this provider link.") }
    }
}
