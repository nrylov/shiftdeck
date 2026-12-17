import Foundation

public struct ClaudeConnection: Codable, Sendable {
    public let signedIn: Bool
    public let accountEmail: String?
    public let plan: String?
    public let planTier: String?
    public let matchesPrimary: Bool

    public static func check(_ account: Account, primary: Account? = nil) throws -> Self {
        let state = try status(account)
        let email = state["email"] as? String
        let primaryState = primary.flatMap { try? status($0) }
        return Self(signedIn: state["loggedIn"] as? Bool == true,
                    accountEmail: email, plan: state["subscriptionType"] as? String, planTier: state["planTier"] as? String,
                    matchesPrimary: email.map { $0.caseInsensitiveCompare(primaryState?["email"] as? String ?? "") == .orderedSame } ?? false)
    }

    private static func status(_ account: Account) throws -> Usage.Object {
        let binary = try Commands.binary(account)
        let output = try Commands.run(binary, ["auth", "status", "--json"], account: account,
                                      timeout: 8, acceptOutputOnError: true)
        guard let result = Usage.json(output) else {
            throw DeckError("Claude Code did not report its sign-in status.")
        }
        return result
    }
}
