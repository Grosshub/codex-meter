import SwiftUI

struct DeepSeekSetupView: View {
    var issue: DeepSeekConnectionError?
    var onConnected: () -> Void = {}
    let connect: (String) async throws -> Void

    @State private var key = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect DeepSeek to see your balance")
                .font(.headline)
            Divider()
            #if CODEXMETER_PLAYGROUND
            Text("Enter a test key such as demo-key.")
                .foregroundStyle(.secondary)
            #else
            Link("Create an API key on the DeepSeek Platform", destination: URL(string: "https://platform.deepseek.com/api_keys")!)
            #endif
            SecureField("DeepSeek API key", text: $key)
                .disabled(isConnecting)
                .onSubmit(submit)
            if let message = errorMessage ?? issue?.errorDescription {
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if isConnecting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Connecting to DeepSeek")
                }
                Button("Connect", action: submit)
                    .disabled(trimmedKey.isEmpty || isConnecting)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: isConnecting) {
            guard isConnecting else { return }
            defer { isConnecting = false }
            do {
                try await connect(trimmedKey)
                key = ""
                onConnected()
            } catch UsageSourceError.failed(let reason) {
                guard !Task.isCancelled else { return }
                errorMessage = reason.message(for: .deepSeek)
            } catch let problem as DeepSeekConnectionError {
                guard !Task.isCancelled else { return }
                errorMessage = problem.errorDescription
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = UsageFailure.unavailable.message(for: .deepSeek)
            }
        }
    }

    private func submit() {
        guard !isConnecting, !trimmedKey.isEmpty else { return }
        guard trimmedKey.utf8.allSatisfy({ (33...126).contains($0) }) else {
            errorMessage = "Enter a DeepSeek API key without spaces."
            return
        }
        errorMessage = nil
        isConnecting = true
    }
}

struct DeepSeekBalanceView: View {
    static let showLastUpdatedKey = "deepSeekShowLastUpdated"

    @AppStorage(DeepSeekBalanceView.showLastUpdatedKey) private var showLastUpdated = false
    let meters: [DeepSeekBalanceMeter]
    let isAvailable: Bool
    let updatedAt: Date

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 6) {
                ForEach(meters) { meter in
                    balanceRing(meter)
                }
                VStack(spacing: 4) {
                    Text("DeepSeek Balance")
                        .font(.headline)
                    if showLastUpdated {
                        TimelineView(BalanceUpdateSchedule(updatedAt: updatedAt)) { context in
                            Text("Last updated \(Self.updateAge(since: updatedAt, now: context.date))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .id(updatedAt)
                    }
                }
                .padding(.top, 10)
            }
            if meters.isEmpty {
                Text("No balance reported.")
                    .foregroundStyle(.secondary)
            }
            if !isAvailable {
                Text("DeepSeek reports insufficient funds for API calls.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 186)
    }

    static func updateAge(since date: Date, now: Date) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < BalanceUpdateSchedule.justNowDuration { return "just now" }
        let minutes = Int(elapsed / 60)
        switch minutes {
        case 0:
            return "less than a minute ago"
        case 1..<60:
            return minutes == 1 ? "1 min ago" : "\(minutes) mins ago"
        case 60..<1_440:
            let hours = minutes / 60
            return hours == 1 ? "1 hr ago" : "\(hours) hrs ago"
        default:
            let days = minutes / 1_440
            return days == 1 ? "1 day ago" : "\(days) days ago"
        }
    }

    private func balanceRing(_ meter: DeepSeekBalanceMeter) -> some View {
        let amount = meter.balance.formatted(meter.balance.amount)
        let startingAmount = meter.startingBalance.flatMap { startingBalance in
            startingBalance == meter.balance.amount ? nil : meter.balance.formatted(startingBalance)
        }
        let balanceDescription = startingAmount.map { "\(amount) of \($0)" } ?? amount
        let accessibleBalance = meter.balance.isUSD
            ? balanceDescription
            : "\(balanceDescription) \(meter.balance.currency)"
        return ProgressRing(start: 1 - meter.fraction, end: 1, scale: 1.2) {
            VStack(spacing: 2) {
                Text(amount)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                if let startingAmount {
                    Text("of \(startingAmount)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.45)
            .padding(.horizontal, 22)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Available balance")
        .accessibilityValue(accessibleBalance)
    }
}

private struct BalanceUpdateSchedule: TimelineSchedule {
    static let justNowDuration: TimeInterval = 3
    let updatedAt: Date

    func entries(from startDate: Date, mode: Mode) -> AnySequence<Date> {
        let justNowEnds = updatedAt.addingTimeInterval(Self.justNowDuration)
        return AnySequence(sequence(first: startDate) { date in
            if date < justNowEnds { return justNowEnds }

            let elapsed = date.timeIntervalSince(updatedAt)
            let nextMinute = (floor(elapsed / 60) + 1) * 60
            return updatedAt.addingTimeInterval(nextMinute)
        })
    }
}

struct DeepSeekStartingBalanceSetting: View {
    let meter: DeepSeekBalanceMeter
    let save: (Decimal) -> Void
    @State private var input = ""

    private var amount: Decimal? {
        guard let amount = DeepSeekBalance.parseAmount(input), amount > 0 else { return nil }
        return amount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Starting balance (\(meter.balance.isUSD ? "$" : meter.balance.currency))")
                .font(.subheadline.weight(.semibold))
            HStack {
                TextField("Amount", text: $input)
                    .accessibilityLabel("Starting balance in \(meter.balance.currency)")
                    .onSubmit(saveAmount)
                Button("Save", action: saveAmount)
                    .disabled(amount == nil || amount == meter.startingBalance)
            }
            Button("Use current balance") {
                update(meter.balance.amount)
            }
            .disabled(meter.balance.amount <= 0 || meter.balance.amount == meter.startingBalance)
            if amount == nil, !input.isEmpty {
                Text("Enter an amount greater than zero.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { show(meter.startingBalance) }
        .onChange(of: meter.startingBalance) { show($0) }
    }

    private func saveAmount() {
        guard let amount else { return }
        update(amount)
    }

    private func update(_ amount: Decimal) {
        save(amount)
        show(amount)
    }

    private func show(_ amount: Decimal?) {
        guard let amount else {
            input = ""
            return
        }
        let separator = Locale.current.decimalSeparator ?? "."
        input = NSDecimalNumber(decimal: amount).stringValue.replacingOccurrences(of: ".", with: separator)
    }
}
