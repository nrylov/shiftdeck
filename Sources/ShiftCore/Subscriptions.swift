import Foundation

public struct DetectedPlan: Codable, Sendable {
    public let name: String
    public let checkedAt: Date
}

enum Subscriptions {
    static func detect(_ account: Account, primary: Account?) throws -> DetectedPlan? {
        let name: String?
        switch account.provider {
        case .codex:
            let response = try Commands.rpc(account, arguments: ["app-server", "--listen", "stdio://"],
                                            method: "account/read", params: ["refreshToken": false], timeout: 8)
            name = codex(response)
        case .claude:
            let status = try ClaudeConnection.check(account, primary: primary)
            name = status.signedIn && !status.matchesPrimary
                ? claude(plan: status.plan, tier: status.planTier) : nil
        case .muse:
            let output = try Commands.run(try Commands.binary(account), ["usage", "--json"], account: account, timeout: 8)
            name = Usage.json(output).flatMap(muse)
        case .antigravity, .grok:
            name = nil
        }
        return name.map { DetectedPlan(name: $0, checkedAt: .now) }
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
