import Combine
import Foundation
import Network
import OSLog

struct CodexUsageService: UsageLoading {
    private let requestTimeout: DispatchTimeInterval = .seconds(12)
    private let logger = Logger(subsystem: "com.example.CodexMeter", category: "Usage")

    func loadUsage() async throws -> UsageSnapshot {
        guard let executable = Self.findCodex() else { throw UsageSourceError.setupRequired }
        let deadline = DispatchTime.now() + requestTimeout
        do {
            return try await readLimits(executable: executable, deadline: deadline)
        } catch UsageSourceError.setupRequired {
            throw UsageSourceError.setupRequired
        } catch is CancellationError {
            throw CancellationError()
        } catch RequestError.timedOut {
            try Task.checkCancellation()
            throw UsageSourceError.failed(.timedOut)
        } catch {
            logger.error("Codex usage request failed: \(String(describing: error), privacy: .private)")
            try Task.checkCancellation()
            let offline = await networkIsUnavailable()
            try Task.checkCancellation()
            if offline { throw UsageSourceError.failed(.noInternetConnection) }
            if let error = error as? RequestError, let reason = error.usageFailure {
                throw UsageSourceError.failed(reason)
            }
            throw error
        }
    }

    private func networkIsUnavailable() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: path.status == .unsatisfied)
            }
            monitor.start(queue: DispatchQueue(label: "CodexMeter.NetworkCheck"))
        }
    }

    static func findCodex() -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let directories = path.split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin"]
        return directories
            .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("codex") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func readLimits(executable: URL, deadline: DispatchTime) async throws -> UsageSnapshot {
        try Task.checkCancellation()
        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw RequestError.launchFailed
        }

        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        let (chunks, outputContinuation) = AsyncThrowingStream<Data, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(128)
        )
        let readSource = DispatchSource.makeReadSource(
            fileDescriptor: reader.fileDescriptor,
            queue: DispatchQueue(label: "CodexMeter.CLIOutput")
        )
        readSource.setEventHandler { [weak readSource] in
            guard let readSource else { return }
            let count = max(1, Int(min(readSource.data, 8_192)))
            do {
                guard let chunk = try reader.read(upToCount: count), !chunk.isEmpty else {
                    outputContinuation.finish()
                    readSource.cancel()
                    return
                }
                switch outputContinuation.yield(chunk) {
                case .dropped:
                    outputContinuation.finish(throwing: RequestError.outputLimitExceeded)
                    readSource.cancel()
                case .terminated:
                    readSource.cancel()
                default:
                    break
                }
            } catch {
                outputContinuation.finish(throwing: error)
                readSource.cancel()
            }
        }
        readSource.setCancelHandler { try? reader.close() }
        readSource.resume()

        let timeout = DispatchWorkItem {
            outputContinuation.finish(throwing: RequestError.timedOut)
        }
        DispatchQueue.global().asyncAfter(deadline: deadline, execute: timeout)
        defer {
            timeout.cancel()
            outputContinuation.finish()
            readSource.cancel()
            try? writer.close()
            if process.isRunning { process.terminate() }
        }

        var iterator = chunks.makeAsyncIterator()
        var pending = Data()

        func checkDeadline() throws {
            try Task.checkCancellation()
            if DispatchTime.now() >= deadline { throw RequestError.timedOut }
        }

        func send(_ message: [String: Any]) throws {
            try checkDeadline()
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(0x0A)
            try writer.write(contentsOf: data)
        }

        func receive<Result: Decodable>(_ type: Result.Type, id: Int) async throws -> Result {
            let decoder = JSONDecoder()
            while true {
                try checkDeadline()
                if let newline = pending.firstIndex(of: 0x0A) {
                    let line = pending.prefix(upTo: newline)
                    pending.removeSubrange(pending.startIndex...newline)
                    guard let header = try? decoder.decode(ResponseHeader.self, from: line),
                          header.id == id else { continue }
                    if let error = header.error { throw RequestError.rpc(error) }
                    return try decoder.decode(Response<Result>.self, from: line).result
                }

                guard let chunk = try await iterator.next() else {
                    try checkDeadline()
                    throw RequestError.connectionClosed
                }
                pending.append(chunk)
                guard pending.count <= 4 * 1_024 * 1_024 else {
                    throw RequestError.outputLimitExceeded
                }
            }
        }

        let clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        try send([
            "id": 1,
            "method": "initialize",
            "params": ["clientInfo": ["name": "codexmeter", "version": clientVersion]]
        ])
        _ = try await receive(Initialization.self, id: 1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/read", "params": ["refreshToken": false]])
        let account = try await receive(AccountResponse.self, id: 2)
        guard account.account?.type == "chatgpt" else { throw UsageSourceError.setupRequired }

        try send(["id": 3, "method": "account/rateLimits/read"])
        let limits = try await receive(LimitsResponse.self, id: 3)
        return try limits.snapshot()
    }
}

private enum RequestError: Error {
    case launchFailed
    case connectionClosed
    case timedOut
    case outputLimitExceeded
    case rpc(ResponseHeader.RPCError)
    case missingUsageWindows

    var usageFailure: UsageFailure? {
        guard case .rpc(let error) = self else { return nil }
        switch error.code {
        case 429: return .tooManyRequests
        case 502, 503, 504: return .serviceUnavailable
        default: break
        }

        let message = error.message?.lowercased() ?? ""
        if message.range(of: #"\b(?:http(?: status)?|status(?: code)?)[ :]+429\b"#, options: .regularExpression) != nil {
            return .tooManyRequests
        }
        if message.range(of: #"\b(?:http(?: status)?|status(?: code)?)[ :]+50[234]\b"#, options: .regularExpression) != nil {
            return .serviceUnavailable
        }
        if message.contains("error sending request") || message.contains("dns error") ||
            message.contains("connection refused") || message.contains("connection reset") {
            return .connectionFailed
        }
        return nil
    }
}

private struct ResponseHeader: Decodable {
    struct RPCError: Decodable {
        let code: Int
        let message: String?
    }
    let id: Int?
    let error: RPCError?
}

private struct Response<Result: Decodable>: Decodable {
    let result: Result
}

private struct Initialization: Decodable {}

private struct AccountResponse: Decodable {
    struct Account: Decodable { let type: String }
    let account: Account?
}

private struct LimitsResponse: Decodable {
    struct Bucket: Decodable {
        struct Window: Decodable {
            let usedPercent: Int
            let windowDurationMins: Int?
            let resetsAt: TimeInterval?

            var limit: UsageLimit {
                UsageLimit(
                    fractionUsed: Double(min(max(usedPercent, 0), 100)) / 100,
                    resetsAt: resetsAt.map { Date(timeIntervalSince1970: $0) }
                )
            }
        }

        let primary: Window?
        let secondary: Window?
    }

    let rateLimits: Bucket
    let rateLimitsByLimitId: [String: Bucket]?

    func snapshot() throws -> UsageSnapshot {
        let bucket = rateLimitsByLimitId?["codex"] ?? rateLimits
        let windows = [bucket.primary, bucket.secondary].compactMap { $0 }
        guard let fiveHour = windows.first(where: { $0.windowDurationMins == 300 }),
              let weekly = windows.first(where: { $0.windowDurationMins == 10_080 }) else {
            throw RequestError.missingUsageWindows
        }
        return UsageSnapshot(fiveHour: fiveHour.limit, weekly: weekly.limit)
    }
}

@MainActor
final class CodexSignIn: ObservableObject {
    enum State {
        case idle
        case waitingForBrowser
        case failed
    }

    @Published private(set) var state: State = .idle
    private var process: Process?
    private var pendingSignIn: (() -> Void)?

    func start(onSuccess: @escaping () -> Void) {
        if let process {
            let isRestarting = pendingSignIn != nil
            pendingSignIn = onSuccess
            if !isRestarting, process.isRunning { process.terminate() }
            return
        }
        guard let executable = CodexUsageService.findCodex() else {
            state = .failed
            return
        }

        let login = Process()
        login.executableURL = executable
        login.arguments = ["login"]
        login.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        login.standardInput = FileHandle.nullDevice
        login.standardOutput = FileHandle.nullDevice
        login.standardError = FileHandle.nullDevice
        login.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.process === finished else { return }
                self.process = nil
                if let pendingSignIn = self.pendingSignIn {
                    self.pendingSignIn = nil
                    self.start(onSuccess: pendingSignIn)
                    return
                }
                if finished.terminationStatus == 0 {
                    self.state = .idle
                    onSuccess()
                } else {
                    self.state = .failed
                }
            }
        }

        do {
            try login.run()
            process = login
            state = .waitingForBrowser
        } catch {
            login.terminationHandler = nil
            state = .failed
        }
    }

    func cancel() {
        pendingSignIn = nil
        let login = process
        process = nil
        state = .idle
        if let login, login.isRunning { login.terminate() }
    }
}
