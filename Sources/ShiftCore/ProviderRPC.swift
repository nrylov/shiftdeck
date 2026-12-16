import Darwin
import Foundation

/// A persistent line-delimited JSON-RPC connection to a local provider process.
@MainActor
public final class ProviderRPC {
    public typealias Object = [String: Any]

    public var onEvent: ((String, Object) -> Void)?
    public var onRequest: ((String, Object, Any) -> Void)?
    public var onDisconnect: (() -> Void)?

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "io.github.nrylov.turnspan.provider-stdin")
    private var pending: [Int: CheckedContinuation<Object, Error>] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]
    private var nextRequest = 0
    private var receiver: Task<Void, Never>?
    private var closed = false

    private let provider: Provider

    public init(account: Account, arguments: [String], directory: String? = nil, remote: SSHHost? = nil) throws {
        provider = account.provider
        let (chunks, continuation) = AsyncStream.makeStream(of: Data.self)
        let startup: Data?
        if let remote {
            let request = HostProviderStartup(account: account, arguments: arguments, directory: directory)
            try request.validate()
            startup = try JSONEncoder().encode(request) + Data([0x0a])
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = remote.arguments(for: .provider)
        } else {
            startup = nil
            process.executableURL = URL(fileURLWithPath: try Commands.binary(account))
            process.arguments = arguments
            if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true) }
            process.environment = Commands.environment(account)
        }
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
        if let startup {
            let handle = input.fileHandleForWriting
            writer.async { try? handle.write(contentsOf: startup) }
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

    public func notify(_ method: String, _ params: Object? = nil) throws {
        var frame: Object = ["jsonrpc": "2.0", "method": method]
        frame["params"] = params
        try write(frame)
    }

    public func reply(to id: Any, result: Object) throws {
        try write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    public func request(_ method: String, _ params: Object, timeout: Double = 20) async throws -> Object {
        guard !closed else { throw DeckError("The \(provider.name) connection is closed.") }
        nextRequest += 1
        let id = nextRequest
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            timeouts[id] = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(timeout)) }
                catch { return }
                self?.finish(id, with: .failure(DeckError("\(self?.provider.name ?? "The provider") did not confirm \(method). Check the session before retrying.")))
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
        for id in ids { finish(id, with: .failure(DeckError("The \(provider.name) connection closed before responding."))) }
        onDisconnect?()
    }

    private func receive(_ frame: Object) {
        if let method = frame["method"] as? String {
            if let id = frame["id"] {
                if let onRequest { onRequest(method, frame["params"] as? Object ?? [:], id) }
                else { reject(id) }
                return
            }
            onEvent?(method, frame["params"] as? Object ?? [:])
        } else if let id = frame["id"] as? Int {
            if let error = frame["error"] as? Object {
                finish(id, with: .failure(DeckError(error["message"] as? String ?? "\(provider.name) rejected the command.")))
            } else {
                finish(id, with: .success(frame["result"] as? Object ?? [:]))
            }
        }
    }

    public func reject(_ id: Any) {
        try? write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unsupported client request"]])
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
}
