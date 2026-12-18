import Foundation

@MainActor
public final class MuseClient {
    public typealias Object = ProviderRPC.Object
    private let rpc: ProviderRPC
    public var onEvent: ((String, Object) -> Void)?
    public var onDisconnect: (() -> Void)? {
        get { rpc.onDisconnect }
        set { rpc.onDisconnect = newValue }
    }

    public init(account: Account, sessionID: String, remote: SSHHost? = nil) throws {
        guard account.provider == .muse, UUID(uuidString: sessionID) != nil else {
            throw DeckError("Choose an existing Muse session ID.")
        }
        rpc = try ProviderRPC(account: account, arguments: ["attach", "--stdio", sessionID], remote: remote)
        rpc.onEvent = { [weak self] in self?.onEvent?($0, $1) }
        rpc.onRequest = { [weak self] method, params, id in
            guard let self else { return }
            if method == "approval/request" || method == "userInput/request" {
                // A receipt acknowledges delivery. Decisions are separate commands.
                try? self.rpc.reply(to: id, result: [:])
                self.onEvent?(method, params)
            } else {
                self.rpc.reject(id)
            }
        }
    }

    public func initialize() async throws {
        _ = try await rpc.request("initialize", [
            "clientInfo": ["name": "turnspan", "version": "0.13.0"],
            "capabilities": ["userInputDialogs": true]
        ])
        try rpc.notify("initialized")
    }

    public func request(_ method: String, _ params: Object, timeout: Double = 20) async throws -> Object {
        try await rpc.request(method, params, timeout: timeout)
    }

    public func close() { rpc.close() }

    nonisolated public static func newID() -> String {
        var bytes = UUID().uuid
        let ms = UInt64(Date.now.timeIntervalSince1970 * 1000)
        bytes.0 = UInt8(truncatingIfNeeded: ms >> 40)
        bytes.1 = UInt8(truncatingIfNeeded: ms >> 32)
        bytes.2 = UInt8(truncatingIfNeeded: ms >> 24)
        bytes.3 = UInt8(truncatingIfNeeded: ms >> 16)
        bytes.4 = UInt8(truncatingIfNeeded: ms >> 8)
        bytes.5 = UInt8(truncatingIfNeeded: ms)
        bytes.6 = (bytes.6 & 0x0f) | 0x70
        return UUID(uuid: bytes).uuidString.lowercased()
    }

    nonisolated public static func isTerminalOnly(_ account: Account, sessionID: String) throws -> Bool {
        try attachability(account, sessionID: sessionID) == false
    }

    nonisolated public static func attachability(_ account: Account, sessionID: String) throws -> Bool? {
        let output = try Commands.run(try Commands.binary(account), ["sessions", "--json"], account: account, timeout: 6)
        let rows = Usage.json(output)?["sessions"] as? [Object] ?? []
        let row = rows.first { ($0["sessionId"] as? String)?.lowercased() == sessionID.lowercased() }
        return row?["attachable"] as? Bool
    }
}
