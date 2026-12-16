import Darwin
import Foundation

/// A single Muse session protocol connection. It owns the stdio bridge, not the terminal or session host.
@MainActor
public final class MuseClient {
    public typealias Object = [String: Any]

    public var onEvent: ((String, Object) -> Void)?
    public var onDisconnect: (() -> Void)?

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "io.github.nrylov.shiftdeck.muse-stdin")
    private var pending: [Int: CheckedContinuation<Object, Error>] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]
    private var nextRequest = 0
    private var receiver: Task<Void, Never>?
    private var closed = false

    public init(account: Account, sessionID: String) throws {
        guard account.provider == .muse, UUID(uuidString: sessionID) != nil else {
            throw DeckError("Choose an existing Muse session ID.")
        }
        let (chunks, continuation) = AsyncStream.makeStream(of: Data.self)
        process.executableURL = URL(fileURLWithPath: try Commands.binary(account))
        process.arguments = ["attach", "--stdio", sessionID]
        process.environment = Commands.environment(account)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        do { try process.run() }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw error
        }
        receiver = Task { [weak self] in
            var buffer = Data()
            for await data in chunks {
                guard let self, !self.closed else { return }
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    if let frame = (try? JSONSerialization.jsonObject(with: buffer.prefix(upTo: newline))) as? Object {
                        self.receive(frame)
                    }
                    buffer.removeSubrange(...newline)
                }
                if buffer.count > 64 * 1024 * 1024 {
                    self.close()
                    return
                }
            }
            self?.close()
        }
    }

    public func initialize() async throws {
        _ = try await request("initialize", [
            "clientInfo": ["name": "shiftdeck", "version": "0.5.0"],
            "capabilities": ["userInputDialogs": true]
        ])
        try write(["jsonrpc": "2.0", "method": "initialized"])
    }

    public func request(_ method: String, _ params: Object, timeout: Double = 20) async throws -> Object {
        guard !closed else { throw DeckError("The Muse connection is closed.") }
        nextRequest += 1
        let id = nextRequest
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            timeouts[id] = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(timeout)) }
                catch { return }
                self?.finish(id, with: .failure(DeckError("Muse did not confirm \(method). Check the session before retrying.")))
            }
            do { try write(["jsonrpc": "2.0", "id": id, "method": method, "params": params], requestID: id) }
            catch { finish(id, with: .failure(error)) }
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        receiver?.cancel()
        receiver = nil
        let ids = Array(pending.keys)
        for id in ids { finish(id, with: .failure(DeckError("The Muse connection closed before responding."))) }
        onDisconnect?()
    }

    private func receive(_ frame: Object) {
        if let method = frame["method"] as? String {
            if let id = frame["id"] {
                if method == "approval/request" || method == "userInput/request" {
                    // The receipt only acknowledges delivery. Decisions are separate commands.
                    try? write(["jsonrpc": "2.0", "id": id, "result": Object()])
                } else {
                    try? write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unsupported client request"]])
                    return
                }
            }
            onEvent?(method, frame["params"] as? Object ?? [:])
        } else if let id = frame["id"] as? Int {
            if let error = frame["error"] as? Object {
                finish(id, with: .failure(DeckError(error["message"] as? String ?? "Muse rejected the command.")))
            } else {
                finish(id, with: .success(frame["result"] as? Object ?? [:]))
            }
        }
    }

    private func write(_ frame: Object, requestID: Int? = nil) throws {
        var data = try JSONSerialization.data(withJSONObject: frame)
        data.append(0x0A)
        let bytes = data
        let handle = input.fileHandleForWriting
        writer.async { [weak self] in
            do { try handle.write(contentsOf: bytes) }
            catch {
                Task { @MainActor [weak self] in
                    if let requestID { self?.finish(requestID, with: .failure(error)) }
                    self?.close()
                }
            }
        }
    }

    private func finish(_ id: Int, with result: Result<Object, Error>) {
        timeouts.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(with: result)
    }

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
