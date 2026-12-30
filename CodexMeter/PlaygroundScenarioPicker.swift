#if CODEXMETER_PLAYGROUND
import AppKit
import SwiftUI

struct PlaygroundSelection {
    enum Scenario {
        case success
        case insufficientFunds
        case setupRequired
        case failure(UsageFailure)
    }

    let provider: MeterProvider
    let scenario: Scenario
    var currentBalance: Decimal = 4
    var startingBalance: Decimal = 5

    @MainActor
    func makeStore(defaults: UserDefaults = .standard) -> UsageStore {
        let delay: TimeInterval = 2
        let codexSource: UsageSource
        switch (provider, scenario) {
        case (.codex, .setupRequired):
            codexSource = .mockError(.setupRequired, delay: delay)
        case (.codex, .failure(let reason)):
            codexSource = .mockError(.failed(reason), delay: delay)
        default:
            codexSource = .mock(data: .sample(), delay: delay)
        }

        let deepSeekScenario = provider == .deepSeek ? scenario : .success
        let deepSeekAccess = DeepSeekAccess(
            readKey: {
                if case .setupRequired = deepSeekScenario { return nil }
                return "demo-key"
            },
            saveKey: { _ in },
            loadBalance: { _ in
                try await Task.sleep(for: .seconds(delay))
                switch deepSeekScenario {
                case .failure(let reason):
                    throw UsageSourceError.failed(reason)
                case .insufficientFunds:
                    return DeepSeekBalanceSnapshot(
                        balances: [DeepSeekBalance(currency: "USD", amount: 0)],
                        isAvailable: false
                    )
                case .success, .setupRequired:
                    return DeepSeekBalanceSnapshot(
                        balances: [DeepSeekBalance(currency: "USD", amount: currentBalance)],
                        isAvailable: currentBalance > 0
                    )
                }
            }
        )
        return UsageStore(
            service: codexSource,
            defaults: defaults,
            watchesNetworkRecovery: false,
            initialProvider: provider,
            deepSeekAccess: deepSeekAccess,
            sampleStartingBalances: ["USD": startingBalance]
        )
    }
}

struct PlaygroundScenarioPicker: View {
    let select: (PlaygroundSelection) -> Void
    @State private var provider = MeterProvider.codex
    @State private var currentBalanceInput = "4"
    @State private var startingBalanceInput = "5"

    private var currentBalance: Decimal? {
        DeepSeekBalance.parseAmount(currentBalanceInput)
    }

    private var startingBalance: Decimal? {
        guard let amount = DeepSeekBalance.parseAmount(startingBalanceInput), amount > 0 else { return nil }
        return amount
    }

    private var hasInvalidBalances: Bool {
        provider == .deepSeek && (currentBalance == nil || startingBalance == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a usage scenario")
                .font(.headline)
            Picker("Provider", selection: $provider) {
                ForEach(MeterProvider.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            if provider == .deepSeek {
                balanceFields
            }
            Button("Success") {
                start(.success)
            }
            .disabled(hasInvalidBalances)
            if provider == .deepSeek {
                Button("Insufficient Funds") {
                    start(.insufficientFunds)
                }
                .disabled(startingBalance == nil)
            }
            Menu("Failed") {
                ForEach(UsageFailure.allCases, id: \.self) { reason in
                    Button(reason.message(for: provider)) {
                        start(.failure(reason))
                    }
                }
            }
            Button("Setup Required") {
                start(.setupRequired)
            }
            .disabled(hasInvalidBalances)
            Divider()
            HStack {
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Quit CodexMeter")
                .help("Quit CodexMeter")
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 320, alignment: .leading)
    }

    private var balanceFields: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Current balance ($)")
                TextField("Amount", text: $currentBalanceInput)
                    .accessibilityLabel("Current balance in dollars")
            }
            GridRow {
                Text("Starting balance ($)")
                TextField("Amount", text: $startingBalanceInput)
                    .accessibilityLabel("Starting balance in dollars")
            }
            if hasInvalidBalances {
                Text("Enter a current balance and a starting balance greater than zero.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .gridCellColumns(2)
            }
        }
    }

    private func start(_ scenario: PlaygroundSelection.Scenario) {
        var selection = PlaygroundSelection(provider: provider, scenario: scenario)
        if provider == .deepSeek {
            selection.currentBalance = currentBalance ?? selection.currentBalance
            selection.startingBalance = startingBalance ?? selection.startingBalance
        }
        select(selection)
    }
}
#endif
