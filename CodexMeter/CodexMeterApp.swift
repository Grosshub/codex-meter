import AppKit
import Combine
import SwiftUI

@main
struct CodexMeterApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let controller = MenuBarController()
        application.setActivationPolicy(.accessory)
        application.mainMenu = makeMainMenu()
        application.delegate = controller

        withExtendedLifetime(controller) {
            application.run()
        }
    }

    @MainActor
    private static func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        mainMenu.addItem(editItem)
        mainMenu.setSubmenu(editMenu, for: editItem)
        return mainMenu
    }
}

@MainActor
final class MenuBarController: NSObject, NSApplicationDelegate {
    private var usageSource: UsageSource = .real
    private lazy var store: UsageStore = {
        #if CODEXMETER_PLAYGROUND
        return UsageStore(service: usageSource, watchesNetworkRecovery: false, initialProvider: .codex)
        #else
        return UsageStore(service: usageSource)
        #endif
    }()
    #if CODEXMETER_PLAYGROUND
    private var scenarioWindow: NSWindow?
    #endif
    private let popover = NSPopover()
    private let codexSignIn = CodexSignIn()
    private var statusItem: NSStatusItem?
    private var usageObservation: AnyCancellable?

    private var iconTimer: Timer?
    private var iconFrame = 0

    private enum IconBadge {
        case error
        case setup

        var symbol: String {
            switch self {
            case .error: return "xmark.circle.fill"
            case .setup: return "gearshape.fill"
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if CODEXMETER_PLAYGROUND
        showScenarioPicker()
        #else
        startMenuBar()
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        codexSignIn.cancel()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        #if CODEXMETER_PLAYGROUND
        if let scenarioWindow {
            scenarioWindow.makeKeyAndOrderFront(nil)
            return false
        }
        #endif

        guard let statusItem, statusItem.isVisible,
              let button = statusItem.button,
              let window = button.window,
              window.isVisible,
              let screen = window.screen,
              screen.frame.intersects(window.convertToScreen(button.convert(button.bounds, to: nil))) else {
            return false
        }

        showPopover(anchoredTo: button)
        return false
    }

    private func startMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.button?.imagePosition = .imageLeft
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        popover.behavior = .transient
        let panel = NSHostingController(rootView: usagePanel(state: store.state))
        panel.sizingOptions = [.preferredContentSize]
        popover.contentViewController = panel

        usageObservation = store.$state.sink { [weak self, weak panel] state in
            guard let self else { return }
            self.updateStatusItem(state: state)
            panel?.rootView = self.usagePanel(state: state)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(usageDisplaySettingsChanged),
            name: UserDefaults.didChangeNotification,
            object: nil
        )
        store.startRefreshing()
    }

    #if CODEXMETER_PLAYGROUND
    private func showScenarioPicker() {
        let picker = PlaygroundScenarioPicker { [weak self] source in
            guard let self, self.statusItem == nil else { return }
            self.scenarioWindow?.close()
            self.scenarioWindow = nil
            self.usageSource = source
            self.startMenuBar()
            self.togglePopover()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: picker))
        window.title = "CodexMeter Playground"
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled]
        window.center()
        scenarioWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    #endif

    private func usagePanel(state: UsageState) -> UsagePanel {
        UsagePanel(
            state: state,
            provider: store.provider,
            setProvider: { [weak self] in self?.store.setProvider($0) },
            connectDeepSeek: { [weak self] key in
                guard let self else { throw CancellationError() }
                try await self.store.connectDeepSeek(apiKey: key)
            },
            setStartingBalance: { [weak self] in self?.store.setStartingBalance($0, currency: $1) },
            retry: { [weak self] in self?.store.startRefreshing() },
            refreshSeconds: store.refreshSeconds,
            setRefreshInterval: { [weak self] seconds in self?.store.setRefreshInterval(seconds) },
            signIn: codexSignIn,
            startSignIn: { [weak self] in
                guard let self else { return }
                #if CODEXMETER_PLAYGROUND
                self.store.startRefreshing()
                #else
                self.codexSignIn.start { [weak self] in
                    guard let self, self.store.provider == .codex else { return }
                    self.store.startRefreshing()
                }
                #endif
            },
            quit: { NSApp.terminate(nil) }
        )
    }

    @objc private func usageDisplaySettingsChanged() {
        updateStatusItem(state: store.state)
    }

    private func updateStatusItem(state: UsageState) {
        updateStatusIcon(state: state)
        let provider = store.provider
        switch state {
        case .value(let snapshot):
            showCodexUsage(snapshot)
        case .balance(let meters, let isAvailable):
            let amounts = meters.map { $0.balance.formatted($0.balance.amount) }
            let detailedAmounts = zip(meters, amounts).map { meter, amount in
                meter.balance.isUSD ? amount : "\(amount) (\(meter.balance.currency))"
            }
            var description = meters.isEmpty
                ? "No DeepSeek balance reported"
                : "DeepSeek balance: " + detailedAmounts.joined(separator: ", ")
            if !isAvailable {
                description += ". Insufficient funds for API calls"
            }
            setStatusTitle(amounts.joined(separator: " · "), description: description)
        case .loading:
            setStatusTitle("", description: provider.loadingMessage)
        case .setupRequired, .deepSeekSetup(nil):
            let description = provider == .codex ? "Connect Codex to see usage" : "Connect DeepSeek to see your balance"
            setStatusTitle("", description: description)
        case .deepSeekSetup(let issue):
            setStatusTitle("", description: issue?.localizedDescription ?? "Connect DeepSeek to see your balance")
        case .failed(let reason):
            setStatusTitle("", description: reason.message(for: provider))
        }
    }

    private func showCodexUsage(_ snapshot: UsageSnapshot) {
        let defaults = UserDefaults.standard
        let showFiveHour = defaults.bool(forKey: "showFiveHourLimit")
        let showWeekly = defaults.object(forKey: "showWeeklyLimit") as? Bool ?? true
        let mode = defaults.string(forKey: UsageDisplayMode.preferenceKey)
            .flatMap(UsageDisplayMode.init(rawValue:)) ?? .remaining
        let fiveHour = "\(mode.percent(for: snapshot.fiveHour))%"
        let weekly = "\(mode.percent(for: snapshot.weekly))%"
        let labels = [
            showFiveHour ? fiveHour : nil,
            showWeekly ? weekly : nil
        ].compactMap { $0 }
        let description = [
            "Codex Usage",
            showFiveHour ? "5-hour limit: \(fiveHour) \(mode.suffix)" : nil,
            showWeekly ? "Weekly limit: \(weekly) \(mode.suffix)" : nil
        ].compactMap { $0 }.joined(separator: ", ")
        setStatusTitle(labels.joined(separator: " · "), description: description)
    }

    private func setStatusTitle(_ title: String, description: String) {
        statusItem?.button?.title = title
        statusItem?.button?.toolTip = description
        statusItem?.button?.setAccessibilityLabel(description)
    }

    private func updateStatusIcon(state: UsageState) {
        if case .loading = state {
            guard iconTimer == nil else { return }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                statusItem?.button?.image = makeStatusIcon(heights: [5, 9, 13])
                return
            }
            iconFrame = 0
            advanceLoadingIcon()
            let timer = Timer(timeInterval: 0.18, target: self, selector: #selector(advanceLoadingIcon), userInfo: nil, repeats: true)
            iconTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            return
        }

        iconTimer?.invalidate()
        iconTimer = nil
        let badge: IconBadge?
        switch state {
        case .failed: badge = .error
        case .setupRequired, .deepSeekSetup: badge = .setup
        default: badge = nil
        }
        statusItem?.button?.image = makeStatusIcon(heights: [5, 9, 13], badge: badge)
    }

    @objc private func advanceLoadingIcon() {
        let frames: [[CGFloat]] = [[12, 8, 5], [8, 12, 8], [5, 8, 12], [8, 5, 8]]
        statusItem?.button?.image = makeStatusIcon(heights: frames[iconFrame])
        iconFrame = (iconFrame + 1) % frames.count
    }

    private func makeStatusIcon(heights: [CGFloat], badge: IconBadge? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 17), flipped: false) { _ in
            NSColor.black.setFill()
            for (index, height) in heights.enumerated() {
                let bar = NSRect(x: 2 + CGFloat(index) * 5, y: 3, width: 3, height: height)
                NSBezierPath(roundedRect: bar, xRadius: 0.8, yRadius: 0.8).fill()
            }

            if let badge,
               let symbol = NSImage(systemSymbolName: badge.symbol, accessibilityDescription: nil) {
                let cutout = NSRect(x: 9, y: 0, width: 10, height: 10)
                NSColor.clear.setFill()
                cutout.fill(using: .copy)
                let symbolRect = cutout.insetBy(dx: 0.5, dy: 0.5)
                symbol.draw(in: symbolRect, from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.close()
        } else {
            showPopover(anchoredTo: button)
        }
    }

    private func showPopover(anchoredTo button: NSStatusBarButton) {
        NSApp.activate(ignoringOtherApps: true)
        if !popover.isShown {
            store.refreshIfIdle()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        popover.contentViewController?.view.window?.makeKey()
    }
}
