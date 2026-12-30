import Foundation
import Network
import Combine

enum MeterProvider: String, CaseIterable {
    case codex
    case deepSeek

    static let preferenceKey = "meterProvider"

    var title: String { self == .codex ? "Codex" : "DeepSeek" }
    var loadingMessage: String { self == .codex ? "Loading Codex usage" : "Loading DeepSeek balance" }
}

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

    func message(for provider: MeterProvider) -> String {
        switch self {
        case .noInternetConnection: return "No internet connection."
        case .timedOut: return "Request timed out."
        case .connectionFailed: return "Couldn’t reach \(provider.title)."
        case .tooManyRequests: return "Too many requests. Try again later."
        case .serviceUnavailable: return "\(provider.title) is temporarily unavailable."
        case .unavailable:
            return provider == .codex ? "Codex usage is unavailable." : "DeepSeek balance is unavailable."
        }
    }
}

enum UsageState {
    case loading
    case value(UsageSnapshot)
    case balance([DeepSeekBalanceMeter], isAvailable: Bool, updatedAt: Date)
    case setupRequired
    case deepSeekSetup(DeepSeekConnectionError?)
    case failed(UsageFailure)

    var hasValue: Bool {
        switch self {
        case .value, .balance: return true
        default: return false
        }
    }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var state: UsageState = .loading
    private(set) var provider: MeterProvider
    private(set) var refreshSeconds: Int

    private let service: any UsageLoading
    private let deepSeekAccess: DeepSeekAccess
    private var deepSeekKey: String?
    private let defaults: UserDefaults
    private let watchesNetworkRecovery: Bool
    private let intervalKey = "usageRefreshSeconds"
    private let startingBalancesKey = "deepSeekStartingBalances"
    private var sampleStartingBalances: [String: String]?
    private var refreshTask: Task<Void, Never>?
    private var isRefreshing = false
    private var connectionMonitor: NWPathMonitor?

    init(
        service: any UsageLoading,
        defaults: UserDefaults = .standard,
        watchesNetworkRecovery: Bool = true,
        initialProvider: MeterProvider? = nil,
        deepSeekAccess: DeepSeekAccess = .live,
        sampleStartingBalances: [String: Decimal]? = nil
    ) {
        self.service = service
        self.deepSeekAccess = deepSeekAccess
        self.defaults = defaults
        self.watchesNetworkRecovery = watchesNetworkRecovery
        self.sampleStartingBalances = sampleStartingBalances?.mapValues {
            NSDecimalNumber(decimal: $0).stringValue
        }
        provider = initialProvider ?? defaults.string(forKey: MeterProvider.preferenceKey)
            .flatMap(MeterProvider.init(rawValue:)) ?? .codex
        let saved = defaults.integer(forKey: intervalKey)
        refreshSeconds = (1...86400).contains(saved) ? saved : 60
    }

    func setProvider(_ provider: MeterProvider) {
        guard self.provider != provider else { return }
        self.provider = provider
        stopWatchingConnection()
        state = .loading
        defaults.set(provider.rawValue, forKey: MeterProvider.preferenceKey)
        startRefreshing(showLoading: false)
    }

    func connectDeepSeek(apiKey: String) async throws {
        guard provider == .deepSeek else { throw CancellationError() }
        let snapshot = try await deepSeekAccess.loadBalance(apiKey)
        try Task.checkCancellation()
        guard provider == .deepSeek else { throw CancellationError() }

        let previousKey = deepSeekKey ?? (try? deepSeekAccess.readKey())
        if previousKey != apiKey {
            try deepSeekAccess.saveKey(apiKey)
            if sampleStartingBalances == nil {
                defaults.removeObject(forKey: startingBalancesKey)
            }
        }
        deepSeekKey = apiKey
        stopWatchingConnection()
        publishDeepSeekBalance(snapshot)
        startRefreshing(showLoading: false, refreshImmediately: false)
    }

    func setStartingBalance(_ amount: Decimal, currency: String) {
        guard amount > 0, !amount.isNaN,
              case .balance(let meters, let isAvailable, let updatedAt) = state,
              meters.contains(where: { $0.id == currency }) else { return }
        var saved = startingBalances
        saved[currency] = NSDecimalNumber(decimal: amount).stringValue
        startingBalances = saved
        let snapshot = DeepSeekBalanceSnapshot(balances: meters.map(\.balance), isAvailable: isAvailable)
        publishDeepSeekBalance(snapshot, updatedAt: updatedAt)
    }

    func setRefreshInterval(_ seconds: Int) {
        guard (1...86400).contains(seconds), seconds != refreshSeconds else { return }
        refreshSeconds = seconds
        defaults.set(seconds, forKey: intervalKey)
        startRefreshing()
    }

    func startRefreshing(showLoading: Bool = true, refreshImmediately: Bool = true) {
        guard connectionMonitor == nil else { return }
        if case .deepSeekSetup = state { return }
        let previousTask = refreshTask
        previousTask?.cancel()
        if showLoading, !state.hasValue {
            state = .loading
        }

        let clock = ContinuousClock()
        let interval = Duration.seconds(refreshSeconds)
        refreshTask = Task { [weak self] in
            await previousTask?.value
            if !refreshImmediately {
                do {
                    try await clock.sleep(for: interval)
                } catch {
                    return
                }
            }
            while !Task.isCancelled {
                let nextRefresh = clock.now.advanced(by: interval)
                await self?.refresh()
                guard self != nil, self?.connectionMonitor == nil else { return }
                if case .deepSeekSetup = self?.state { return }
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
            switch provider {
            case .codex:
                let usage = try await service.loadUsage()
                try Task.checkCancellation()
                stopWatchingConnection()
                state = .value(usage)
            case .deepSeek:
                guard let key = try deepSeekKey ?? deepSeekAccess.readKey() else {
                    state = .deepSeekSetup(nil)
                    return
                }
                deepSeekKey = key
                let snapshot = try await deepSeekAccess.loadBalance(key)
                try Task.checkCancellation()
                stopWatchingConnection()
                publishDeepSeekBalance(snapshot)
            }
        } catch let error as DeepSeekConnectionError {
            guard !Task.isCancelled else { return }
            stopWatchingConnection()
            state = .deepSeekSetup(error)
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

    private var startingBalances: [String: String] {
        get { sampleStartingBalances ?? (defaults.dictionary(forKey: startingBalancesKey) as? [String: String] ?? [:]) }
        set {
            if sampleStartingBalances != nil {
                sampleStartingBalances = newValue
            } else {
                defaults.set(newValue, forKey: startingBalancesKey)
            }
        }
    }

    private func publishDeepSeekBalance(_ snapshot: DeepSeekBalanceSnapshot, updatedAt: Date = .now) {
        let saved = startingBalances
        var updated = saved
        let meters = snapshot.balances.map { balance in
            let startingBalance = saved[balance.currency].flatMap {
                Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX"))
            }
            if let startingBalance, startingBalance > 0 {
                return DeepSeekBalanceMeter(balance: balance, startingBalance: startingBalance)
            }
            guard balance.amount > 0 else { return DeepSeekBalanceMeter(balance: balance, startingBalance: nil) }
            updated[balance.currency] = NSDecimalNumber(decimal: balance.amount).stringValue
            return DeepSeekBalanceMeter(balance: balance, startingBalance: balance.amount)
        }
        if updated != saved {
            startingBalances = updated
        }
        state = .balance(meters, isAvailable: snapshot.isAvailable, updatedAt: updatedAt)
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
