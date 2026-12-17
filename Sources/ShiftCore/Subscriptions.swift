import Foundation

public struct DetectedPlan: Codable, Sendable {
    public let name: String
    public let checkedAt: Date
}

enum Subscriptions {
    struct Identity: Sendable {
        var signedIn: Bool?
        var email: String?
        var plan: DetectedPlan?
    }

    static func inspect(_ account: Account) throws -> Identity {
        var identity = Identity()
        if let profile = Commands.profile(account), !FileManager.default.fileExists(atPath: profile) {
            identity.signedIn = false
            return identity
        }

        let name: String?
        switch account.provider {
        case .codex:
            let response = try Commands.rpc(account, arguments: ["app-server", "--listen", "stdio://"],
                                            method: "account/read", params: ["refreshToken": false], timeout: 8)
            let connected = response["account"] as? Usage.Object
            identity.signedIn = connected?["type"] as? String == "chatgpt"
            identity.email = connected?["email"] as? String
            name = codex(response)
        case .claude:
            let status = try ClaudeConnection.check(account)
            identity.signedIn = status.signedIn
            identity.email = status.signedIn ? status.accountEmail : nil
            name = status.signedIn ? claude(plan: status.plan, tier: status.planTier) : nil
        case .muse:
            let output = try Commands.run(try Commands.binary(account), ["usage", "--json"], account: account, timeout: 8)
            name = Usage.json(output).flatMap(muse)
            if name != nil { identity.signedIn = true }
        case .antigravity, .grok:
            name = nil
        }
        identity.plan = name.map { DetectedPlan(name: $0, checkedAt: .now) }
        return identity
    }

    static func codex(_ response: Usage.Object) -> String? {
        guard let account = response["account"] as? Usage.Object, account["type"] as? String == "chatgpt",
              let plan = readable(account["planType"]) else { return nil }
        return "ChatGPT " + plan.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func claude(plan: String?, tier: String?) -> String? {
        switch tier?.lowercased() {
        case "max_5x": return "Claude Max 5×"
        case "max_20x": return "Claude Max 20×"
        default:
            guard let plan = readable(plan), plan.lowercased() != "unknown" else { return nil }
            return "Claude " + plan.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func muse(_ response: Usage.Object) -> String? {
        readable((response["allowance"] as? Usage.Object)?["tier"])
    }

    private static func readable(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let label = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !label.isEmpty && label.count < 90 && !label.contains(where: \.isNewline) ? label : nil
    }
}

extension Deck {
    public func subscriptionLabel(for account: Account) -> String {
        if let detected = detectedPlans?[account.id] { return detected.name }
        let label = account.plan.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? "Plan unavailable" : label
    }
}

public struct AccountSetupStatus: Codable, Sendable {
    public let binary: String?
    public let signedIn: Bool?
    public let email: String?
    public let plan: String?
    public let duplicateOf: String?

    static func read(_ account: Account, peers: [Account]) -> Self {
        let binary = try? Commands.binary(account)
        guard binary != nil else { return Self(binary: nil, signedIn: nil, email: nil, plan: nil, duplicateOf: nil) }
        let identity = try? Subscriptions.inspect(account)
        var duplicate: String?
        if let email = identity?.email {
            duplicate = peers.first {
                guard $0.id != account.id && $0.provider == account.provider,
                      let other = try? Subscriptions.inspect($0).email else { return false }
                return email.caseInsensitiveCompare(other) == .orderedSame
            }?.name
        }
        return Self(binary: binary, signedIn: identity?.signedIn, email: identity?.email,
                    plan: identity?.plan?.name, duplicateOf: duplicate)
    }
}
