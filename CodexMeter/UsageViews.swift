import AppKit
import SwiftUI

struct UsagePanel: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: UsageState
    let provider: MeterProvider
    let setProvider: (MeterProvider) -> Void
    let connectDeepSeek: (String) async throws -> Void
    let setStartingBalance: (Decimal, String) -> Void
    let retry: () -> Void
    let refreshSeconds: Int
    let setRefreshInterval: (Int) -> Void
    @State private var showsSettings = false
    @State private var editsDeepSeekKey = false
    let signIn: CodexSignIn
    let startSignIn: () -> Void
    let quit: () -> Void

    private static let headerLogo: NSImage? = {
        guard let url = Bundle.main.url(forResource: "logo", withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()

    private var needsSetup: Bool {
        switch state {
        case .setupRequired, .deepSeekSetup: return true
        default: return false
        }
    }

    private var panelWidth: CGFloat {
        if showsSettings { return 340 }
        return needsSetup ? 380 : 280
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(height: 1)
            if showsSettings {
                if editsDeepSeekKey {
                    DeepSeekSetupView(onConnected: { editsDeepSeekKey = false }, connect: connectDeepSeek)
                } else {
                    RefreshSettings(
                        seconds: refreshSeconds,
                        save: setRefreshInterval,
                        provider: provider,
                        setProvider: setProvider,
                        state: state,
                        setStartingBalance: setStartingBalance,
                        editDeepSeekKey: { editsDeepSeekKey = true }
                    )
                }
            } else {
                switch state {
                case .setupRequired:
                    CodexSetupView(signIn: signIn, startSignIn: startSignIn)
                case .deepSeekSetup(let issue):
                    DeepSeekSetupView(issue: issue, connect: connectDeepSeek)
                case .balance(let meters, let isAvailable, let updatedAt):
                    DeepSeekBalanceView(meters: meters, isAvailable: isAvailable, updatedAt: updatedAt)
                case .value, .loading, .failed:
                    usageContent
                }
            }
        }
        .padding(16)
        .frame(width: panelWidth)
        .background {
            if !needsSetup {
                LinearGradient(
                    colors: [
                        .blue.opacity(colorScheme == .dark ? 0.30 : 0.16),
                        .cyan.opacity(colorScheme == .dark ? 0.08 : 0.05),
                        .indigo.opacity(colorScheme == .dark ? 0.20 : 0.10)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    private var usageContent: some View {
        Group {
            switch state {
            case .value(let snapshot):
                UsageBreakdown(snapshot: snapshot)
            case .loading:
                statusContent(provider.loadingMessage) {
                    TetrisLoadingView(size: 120, speed: 0.8)
                }
            case .failed(let reason) where reason == .noInternetConnection:
                statusContent(reason.message(for: provider)) {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            case .failed(let reason):
                statusContent(reason.message(for: provider)) {
                    Button("Retry", action: retry)
                }
            case .balance, .setupRequired, .deepSeekSetup:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 186, alignment: .center)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if showsSettings {
                Button {
                    if editsDeepSeekKey {
                        editsDeepSeekKey = false
                    } else {
                        showsSettings = false
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Back")
                .help("Back")
            } else if let logo = Self.headerLogo {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 32, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityHidden(true)
            }
            Text(editsDeepSeekKey ? "DeepSeek API key" : showsSettings ? "Settings" : "CodexMeter")
                .font(.system(.headline, design: .rounded, weight: .semibold))
            Spacer()
            if !showsSettings {
                Button {
                    showsSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Settings")
                .help("Open settings")
            }
            Button(action: quit) {
                Image(systemName: "power")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Quit CodexMeter")
            .help("Quit CodexMeter")
        }
    }

    private func statusContent<Content: View>(
        _ message: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 10) {
            content()
                .frame(height: 120)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private let usageColors: [Color] = [.cyan, .blue, .purple]

struct ProgressRing<Content: View>: View {
    let start: Double
    let end: Double
    var scale: CGFloat = 1
    @ViewBuilder let content: Content

    private var diameter: CGFloat { 112 * scale }
    private let ringWidth: CGFloat = 12

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(.primary.opacity(0.10), lineWidth: ringWidth)
            if end > start {
                Circle()
                    .trim(from: start, to: end)
                    .stroke(
                        LinearGradient(colors: usageColors, startPoint: .bottomTrailing, endPoint: .topLeading),
                        style: StrokeStyle(lineWidth: ringWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .padding(ringWidth / 2)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: diameter, height: diameter)
    }
}

private struct UsageBreakdown: View {
    @AppStorage(UsageDisplayMode.preferenceKey) private var displayMode = UsageDisplayMode.remaining
    let snapshot: UsageSnapshot

    private static let resetTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 8) {
                Label("5-hour limit", systemImage: "clock")
                    .font(.system(.headline, design: .rounded, weight: .semibold))
                fiveHourRing
                if let reset = snapshot.fiveHour.resetsAt {
                    TimelineView(.everyMinute) { context in
                        Text(countdown(to: reset, now: context.date))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(resetDate(reset))
                }
            }
            .frame(maxWidth: .infinity)

            weeklyUsage
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fiveHourRing: some View {
        let limit = snapshot.fiveHour
        let used = min(max(limit.fractionUsed, 0), 1)
        let start = displayMode == .remaining ? used : 0
        let end = displayMode == .remaining ? 1 : used
        let percent = displayMode.percent(for: limit)
        return ProgressRing(start: start, end: end) {
            VStack(alignment: .center, spacing: 2) {
                Text("\(percent)%")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(displayMode.suffix)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("5-hour usage")
        .accessibilityValue("\(percent) percent \(displayMode.suffix)")
    }

    private var weeklyUsage: some View {
        let limit = snapshot.weekly
        let percent = displayMode.percent(for: limit)
        let progress = fraction(for: limit)
        let usageLabel = displayMode.suffix
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Weekly limit", systemImage: "calendar")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(percent)% \(usageLabel)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .accessibilityLabel("Weekly limit: \(percent) percent \(usageLabel)")
            }
            GeometryReader { geometry in
                Capsule()
                    .fill(.primary.opacity(0.10))
                    .overlay(alignment: .leading) {
                        if progress > 0 {
                            Capsule()
                                .fill(.linearGradient(colors: usageColors, startPoint: .leading, endPoint: .trailing))
                                .frame(width: geometry.size.width * progress)
                        }
                    }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            if let reset = limit.resetsAt {
                Text(resetDate(reset))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func fraction(for limit: UsageLimit) -> Double {
        min(max(displayMode.fraction(for: limit), 0), 1)
    }

    private func resetDate(_ date: Date) -> String {
        let day = date.formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US")))
        return "Resets \(day) at \(Self.resetTimeFormatter.string(from: date))"
    }

    private func countdown(to reset: Date, now: Date) -> String {
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return "Reset due" }
        let minutes = Int(ceil(seconds / 60))
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours == 0 { return "Resets in \(remainingMinutes)m" }
        if remainingMinutes == 0 { return "Resets in \(hours)h" }
        return "Resets in \(hours)h \(remainingMinutes)m"
    }
}

struct RefreshSettings: View {
    @AppStorage(UsageDisplayMode.preferenceKey) private var displayMode = UsageDisplayMode.remaining
    @State private var refreshSeconds: Int
    @AppStorage("showFiveHourLimit") private var showFiveHour = false
    @AppStorage("showWeeklyLimit") private var showWeekly = true
    @AppStorage(DeepSeekBalanceView.showLastUpdatedKey) private var showLastUpdated = false
    private let save: (Int) -> Void
    let provider: MeterProvider
    let setProvider: (MeterProvider) -> Void
    let state: UsageState
    let setStartingBalance: (Decimal, String) -> Void
    let editDeepSeekKey: () -> Void

    init(
        seconds: Int,
        save: @escaping (Int) -> Void,
        provider: MeterProvider,
        setProvider: @escaping (MeterProvider) -> Void,
        state: UsageState,
        setStartingBalance: @escaping (Decimal, String) -> Void,
        editDeepSeekKey: @escaping () -> Void
    ) {
        _refreshSeconds = State(initialValue: seconds)
        self.save = save
        self.provider = provider
        self.setProvider = setProvider
        self.state = state
        self.setStartingBalance = setStartingBalance
        self.editDeepSeekKey = editDeepSeekKey
    }

    private var intervalOptions: [Int] {
        Set([10, 20, 30, 60, 120, 300, 600, refreshSeconds]).sorted()
    }

    private func intervalLabel(for seconds: Int) -> String {
        if seconds.isMultiple(of: 60) {
            let minutes = seconds / 60
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        }
        return seconds == 1 ? "1 second" : "\(seconds) seconds"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Provider")
                Spacer()
                Picker("Provider", selection: Binding(get: { provider }, set: setProvider)) {
                    ForEach(MeterProvider.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            HStack {
                Text("Refresh status every")
                Spacer()
                Picker("Refresh status every", selection: $refreshSeconds) {
                    ForEach(intervalOptions, id: \.self) { seconds in
                        Text(intervalLabel(for: seconds)).tag(seconds)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .onChange(of: refreshSeconds, perform: save)
            }
            Divider()
            if provider == .codex {
                codexSettings
            } else {
                deepSeekSettings
            }
        }
    }

    private var codexSettings: some View {
        Group {
            Picker("Show percentages as", selection: $displayMode) {
                ForEach(UsageDisplayMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text("Show in the menu bar")
                .font(.subheadline.weight(.semibold))
            Toggle("5-hour limit", isOn: $showFiveHour)
                .toggleStyle(.checkbox)
            Toggle("Weekly limit", isOn: $showWeekly)
                .toggleStyle(.checkbox)
        }
    }

    private var deepSeekSettings: some View {
        Group {
            Toggle("Show last updated", isOn: $showLastUpdated)
                .toggleStyle(.checkbox)
            switch state {
            case .deepSeekSetup:
                Text("Go back to connect DeepSeek.")
                    .foregroundStyle(.secondary)
            case .balance(let meters, _, _):
                ForEach(meters) { meter in
                    DeepSeekStartingBalanceSetting(meter: meter) { amount in
                        setStartingBalance(amount, meter.id)
                    }
                }
                if !meters.isEmpty { Divider() }
                Button("Change API key", action: editDeepSeekKey)
            case .failed:
                Button("Change API key", action: editDeepSeekKey)
            default:
                EmptyView()
            }
        }
    }
}

struct CodexSetupView: View {
    @ObservedObject var signIn: CodexSignIn
    let startSignIn: () -> Void

    private var signingIn: Bool { signIn.state == .waitingForBrowser }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect Codex to see your limits")
                .font(.headline)
            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Install Codex CLI with Homebrew")
                    .font(.headline)
                SetupCommandView(command: "brew install --cask codex")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("2. Sign in from Terminal")
                    .font(.headline)
                SetupCommandView(command: "codex login")
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Or sign in through your browser")
                    .font(.headline)
                Group {
                    if signingIn {
                        Text("Finish signing in in your browser, or click below to start again.")
                    } else if signIn.state == .failed {
                        Text("Sign-in failed. Check that Codex CLI is installed and try again.")
                    } else {
                        Text("If Codex CLI is already installed, you can sign in here.")
                    }
                }
                .foregroundStyle(.secondary)

                Button("Sign in with ChatGPT", action: startSignIn)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SetupCommandView: View {
    let command: String
    @State private var copiedAt: Date?

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
            Spacer()
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                if pasteboard.setString(command, forType: .string) {
                    copiedAt = .now
                }
            } label: {
                Label(
                    copiedAt == nil ? "Copy" : "Copied",
                    systemImage: copiedAt == nil ? "square.on.square" : "checkmark"
                )
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 4)
                .frame(minHeight: 24)
                .fixedSize()
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copiedAt == nil ? "Copy command" : "Command copied")
            .help(copiedAt == nil ? "Copy command to clipboard" : "Copied")
            .task(id: copiedAt) {
                guard let timestamp = copiedAt else { return }
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                if copiedAt == timestamp {
                    copiedAt = nil
                }
            }
        }
        .padding(8)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}
