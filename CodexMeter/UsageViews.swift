import AppKit
import SwiftUI

struct UsagePanel: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: UsageState
    let retry: () -> Void
    let refreshSeconds: Int
    let setRefreshInterval: (Int) -> Void
    @State private var showsSettings = false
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
        if case .setupRequired = state { return true }
        return false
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
                RefreshSettings(seconds: refreshSeconds, save: setRefreshInterval)
            } else if needsSetup {
                CodexSetupView(signIn: signIn, startSignIn: startSignIn)
            } else {
                usageContent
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
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                if let snapshot = state.snapshot {
                    UsageBreakdown(snapshot: snapshot)
                } else {
                    switch state {
                    case .loading:
                        statusContent("Loading Codex usage") {
                            TetrisLoadingView(size: 120, speed: 0.8)
                        }
                    case .failed(let reason) where reason == .noInternetConnection:
                        statusContent(reason.message) {
                            Image(systemName: "wifi.slash")
                                .font(.system(size: 24))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    case .failed(let reason):
                        statusContent(reason.message) {
                            Button("Retry", action: retry)
                        }
                    case .value, .setupRequired:
                        EmptyView()
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 186, alignment: .center)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if showsSettings {
                Button {
                    showsSettings = false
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
            Text(showsSettings ? "Settings" : "CodexMeter")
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

private struct UsageBreakdown: View {
    @AppStorage(UsageDisplayMode.preferenceKey) private var displayMode = UsageDisplayMode.remaining
    let snapshot: UsageSnapshot

    private let colors: [Color] = [.cyan, .blue, .purple]
    private let ringWidth: CGFloat = 12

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
        return ZStack {
            Circle()
                .strokeBorder(.primary.opacity(0.10), lineWidth: ringWidth)
            if end > start {
                Circle()
                    .trim(from: start, to: end)
                    .stroke(
                        LinearGradient(colors: colors, startPoint: .bottomTrailing, endPoint: .topLeading),
                        style: StrokeStyle(lineWidth: ringWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .padding(ringWidth / 2)
            }

            VStack(alignment: .center, spacing: 2) {
                Text("\(percent)%")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(displayMode.suffix)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(width: 112, height: 112)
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
                                .fill(.linearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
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
    private let save: (Int) -> Void

    init(seconds: Int, save: @escaping (Int) -> Void) {
        _refreshSeconds = State(initialValue: seconds)
        self.save = save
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
