import Foundation
import Security

struct DeepSeekBalance: Decodable, Identifiable {
    let currency: String
    let amount: Decimal

    var id: String { currency }
    var isUSD: Bool { currency == "USD" }

    private enum CodingKeys: String, CodingKey {
        case currency
        case amount = "total_balance"
    }

    init(currency: String, amount: Decimal) {
        self.currency = currency
        self.amount = amount
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        currency = try values.decode(String.self, forKey: .currency)
        let rawAmount = try values.decode(String.self, forKey: .amount)
        guard currency.utf8.count == 3,
              currency.utf8.allSatisfy({ (65...90).contains($0) }),
              let amount = Self.parseAmount(rawAmount, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DecodingError.dataCorruptedError(
                forKey: .amount, in: values, debugDescription: "Invalid balance or currency"
            )
        }
        self.amount = amount
    }

    static func parseAmount(_ text: String, locale: Locale = .current) -> Decimal? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = input.hasPrefix("-") ? String(input.dropFirst()) : input
        let parts = digits.components(separatedBy: locale.decimalSeparator ?? ".")
        guard parts.count <= 2, !digits.isEmpty,
              parts.allSatisfy({ part in
                  !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) }
              }),
              let amount = Decimal(string: input, locale: locale), !amount.isNaN else { return nil }
        return amount
    }

    func formatted(_ amount: Decimal) -> String {
        let style = Decimal.FormatStyle.Currency(code: currency).precision(.fractionLength(2...38))
        return amount.formatted(isUSD ? style.presentation(.narrow) : style)
    }
}

struct DeepSeekBalanceMeter: Identifiable {
    let balance: DeepSeekBalance
    let startingBalance: Decimal?

    var id: String { balance.id }

    var fraction: Double {
        guard let startingBalance, startingBalance > 0, balance.amount > 0 else { return 0 }
        if balance.amount >= startingBalance { return 1 }
        return NSDecimalNumber(decimal: balance.amount / startingBalance).doubleValue
    }
}

struct DeepSeekBalanceSnapshot {
    let balances: [DeepSeekBalance]
    let isAvailable: Bool
}

struct DeepSeekAccess {
    let readKey: () throws -> String?
    let saveKey: (String) throws -> Void
    let loadBalance: (String) async throws -> DeepSeekBalanceSnapshot

    static var live: Self {
        let service = DeepSeekBalanceService()
        return Self(
            readKey: DeepSeekKeychain.read,
            saveKey: DeepSeekKeychain.save,
            loadBalance: service.loadBalance
        )
    }
}

enum DeepSeekConnectionError: LocalizedError {
    case invalidKey
    case keychainUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidKey: return "DeepSeek rejected this API key. Check it or create a new key."
        case .keychainUnavailable: return "Couldn’t access your DeepSeek API key in macOS Keychain."
        }
    }
}

struct DeepSeekBalanceService {
    let session: URLSession

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private struct Response: Decodable {
        let isAvailable: Bool
        let balanceInfos: [DeepSeekBalance]

        enum CodingKeys: String, CodingKey {
            case isAvailable = "is_available"
            case balanceInfos = "balance_infos"
        }
    }

    func loadBalance(apiKey: String) async throws -> DeepSeekBalanceSnapshot {
        var request = URLRequest(url: URL(string: "https://api.deepseek.com/user/balance")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirects())
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet: throw UsageSourceError.failed(.noInternetConnection)
            case .timedOut: throw UsageSourceError.failed(.timedOut)
            default: throw UsageSourceError.failed(.connectionFailed)
            }
        }

        guard let http = response as? HTTPURLResponse else { throw UsageSourceError.failed(.unavailable) }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw DeepSeekConnectionError.invalidKey
        case 429: throw UsageSourceError.failed(.tooManyRequests)
        case 500...599: throw UsageSourceError.failed(.serviceUnavailable)
        default: throw UsageSourceError.failed(.unavailable)
        }

        let result = try JSONDecoder().decode(Response.self, from: data)
        guard Set(result.balanceInfos.map(\.currency)).count == result.balanceInfos.count else {
            throw UsageSourceError.failed(.unavailable)
        }
        return DeepSeekBalanceSnapshot(
            balances: result.balanceInfos.sorted { $0.currency < $1.currency },
            isAvailable: result.isAvailable
        )
    }
}

enum DeepSeekKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Bundle.main.bundleIdentifier ?? "com.example.CodexMeter",
        kSecAttrAccount as String: "DeepSeek API key"
    ]

    static func read() throws -> String? {
        var result: CFTypeRef?
        var attributes = query
        attributes[kSecReturnData as String] = true
        switch SecItemCopyMatching(attributes as CFDictionary, &result) {
        case errSecItemNotFound: return nil
        case errSecSuccess:
            if let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty {
                return key
            }
            throw DeepSeekConnectionError.keychainUnavailable
        default: throw DeepSeekConnectionError.keychainUnavailable
        }
    }

    static func save(_ key: String) throws {
        let data = Data(key.utf8)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DeepSeekConnectionError.keychainUnavailable }
    }
}
