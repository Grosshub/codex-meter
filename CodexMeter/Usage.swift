import Foundation
import Network
import Combine

struct UsageLimit {
    let fractionUsed: Double
    let resetsAt: Date?

    var percentUsed: Int { Int((fractionUsed * 100).rounded()) }
}

enum UsageDisplayMode: String, CaseIterable {
    case remaining
    case used

    static let preferenceKey = "usageDisplayMode"

    var title: String {
        switch self {
        case .remaining: return "Remaining"
        case .used: return "Used"
        }
    }

    var suffix: String {
        switch self {
        case .remaining: return "left"
        case .used: return "used"
        }
    }

    func percent(for limit: UsageLimit) -> Int {
        self == .remaining ? 100 - limit.percentUsed : limit.percentUsed
    }

    func fraction(for limit: UsageLimit) -> Double {
        self == .remaining ? 1 - limit.fractionUsed : limit.fractionUsed
    }
}

struct UsageSnapshot {
    let fiveHour: UsageLimit
    let weekly: UsageLimit
}

protocol UsageLoading {
    func loadUsage() async throws -> UsageSnapshot
}

enum UsageSource: UsageLoading {
    case mock(data: UsageSnapshot, delay: TimeInterval)
    case mockError(UsageSourceError, delay: TimeInterval)
    case real

    func loadUsage() async throws -> UsageSnapshot {
        switch self {
        case .mock(let data, let delay):
            if delay > 0 {
                try await Task.sleep(for: .seconds(delay))
            }
            return data
        case .mockError(let error, let delay):
            if delay > 0 {
                try await Task.sleep(for: .seconds(delay))
            }
            throw error
        case .real:
            return try await CodexUsageService().loadUsage()
        }
    }
}

enum UsageSourceError: Error {
    case setupRequired
    case failed(UsageFailure)
}

extension UsageSnapshot {
    static func sample(now: Date = .now) -> UsageSnapshot {
        UsageSnapshot(
            fiveHour: UsageLimit(fractionUsed: 0.20, resetsAt: now.addingTimeInterval(4 * 3600 + 54 * 60)),
            weekly: UsageLimit(fractionUsed: 0.51, resetsAt: now.addingTimeInterval(3 * 24 * 3600))
        )
    }
}

enum UsageFailure: CaseIterable, Error {
    case noInternetConnection
    case timedOut
    case connectionFailed
    case tooManyRequests
    case serviceUnavailable
    case unavailable

    var message: String {
        switch self {
        case .noInternetConnection: return "No internet connection."
        case .timedOut: return "Request timed out."
        case .connectionFailed: return "Couldn’t reach Codex."
        case .tooManyRequests: return "Too many requests. Try again later."
        case .serviceUnavailable: return "Codex is temporarily unavailable."
        case .unavailable: return "Codex usage is unavailable."
        }
    }
}

enum UsageState {
    case loading
    case value(UsageSnapshot)
    case setupRequired
    case failed(UsageFailure)

    var snapshot: UsageSnapshot? {
        guard case .value(let snapshot) = self else { return nil }
        return snapshot
    }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var state: UsageState = .loading
    private(set) var refreshSeconds: Int

    private let service: any UsageLoading
    private let defaults: UserDefaults
    private let watchesNetworkRecovery: Bool
    private let intervalKey = "usageRefreshSeconds"
    private var refreshTask: Task<Void, Never>?
    private var isRefreshing = false
    private var connectionMonitor: NWPathMonitor?

    init(service: any UsageLoading, defaults: UserDefaults = .standard, watchesNetworkRecovery: Bool = true) {
        self.service = service
        self.defaults = defaults
        self.watchesNetworkRecovery = watchesNetworkRecovery
        let saved = defaults.integer(forKey: intervalKey)
        refreshSeconds = (1...86400).contains(saved) ? saved : 60
    }

    func setRefreshInterval(_ seconds: Int) {
        guard (1...86400).contains(seconds), seconds != refreshSeconds else { return }
        refreshSeconds = seconds
        defaults.set(seconds, forKey: intervalKey)
        startRefreshing()
    }

    func startRefreshing(showLoading: Bool = true) {
        guard connectionMonitor == nil else { return }
        let previousTask = refreshTask
        previousTask?.cancel()
        if showLoading, state.snapshot == nil { state = .loading }

        let clock = ContinuousClock()
        let interval = Duration.seconds(refreshSeconds)
        refreshTask = Task { [weak self] in
            await previousTask?.value
            while !Task.isCancelled {
                let nextRefresh = clock.now.advanced(by: interval)
                await self?.refresh()
                guard self != nil, self?.connectionMonitor == nil else { return }
                do {
                    try await clock.sleep(until: nextRefresh)
                } catch {
                    return
                }
            }
        }
    }

    func refreshIfIdle() {
        guard !isRefreshing else { return }
        startRefreshing(showLoading: false)
    }

    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let usage = try await service.loadUsage()
            guard !Task.isCancelled else { return }
            stopWatchingConnection()
            state = .value(usage)
        } catch UsageSourceError.setupRequired {
            guard !Task.isCancelled else { return }
            stopWatchingConnection()
            state = .setupRequired
        } catch UsageSourceError.failed(let reason) {
            guard !Task.isCancelled else { return }
            state = .failed(reason)
            if reason == .noInternetConnection, watchesNetworkRecovery {
                watchForConnection()
            } else {
                stopWatchingConnection()
            }
        } catch {
            guard !Task.isCancelled else { return }
            stopWatchingConnection()
            state = .failed(.unavailable)
        }
    }

    private func watchForConnection() {
        guard connectionMonitor == nil else { return }
        let monitor = NWPathMonitor()
        connectionMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, let monitor, self.connectionMonitor === monitor else { return }
                self.stopWatchingConnection()
                self.startRefreshing()
            }
        }
        monitor.start(queue: DispatchQueue(label: "CodexMeter.ConnectionRecovery"))
    }

    private func stopWatchingConnection() {
        connectionMonitor?.cancel()
        connectionMonitor = nil
    }
}
