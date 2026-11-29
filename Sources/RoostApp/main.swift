import AppKit
import Foundation
import Observation
import RoostAppModel
import RoostCore
import RoostIPC
import SwiftUI
import os

private let appLogger = Logger(subsystem: "com.bbugyi.roost", category: "app")

// AppKit invokes local event monitors synchronously on the main event loop. This box
// lets the monitor hand its event into that same synchronous MainActor context.
private struct MonitoredEvent: @unchecked Sendable {
    let value: NSEvent
}

@MainActor
private enum AppEntrypoint {
    static func run() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--render-gallery" {
            guard arguments.count >= 2 else {
                fputs("usage: Roost --render-gallery DIR\n", stderr)
                exit(2)
            }
            let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
            do {
                try GalleryRenderer.render(to: directory)
            } catch {
                fputs("Roost: gallery render failed: \(error)\n", stderr)
                exit(1)
            }
            return
        }
        if arguments.first == "--version" {
            print(RoostCore.version)
            return
        }
        if arguments.first == "--notification-status" {
            exit(printNotificationStatus(arguments: Array(arguments.dropFirst())))
        }
        if let argument = arguments.first {
            fputs("Roost: unknown option `\(argument)`\n", stderr)
            exit(2)
        }

        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.bbugyi.roost"
        let processIdentifier = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains(where: { $0.processIdentifier != processIdentifier })
        {
            appLogger.info("another Roost app instance is already running")
            return
        }

        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        application.run()
    }

    /// `Roost --notification-status [--json]`: print the system's notification settings
    /// for the bundle and exit. It needs the bundle context and never starts the app.
    private static func printNotificationStatus(arguments: [String]) -> Int32 {
        let json: Bool
        switch arguments {
        case []: json = false
        case ["--json"]: json = true
        default:
            fputs(Copy.App.notificationStatusUsage + "\n", stderr)
            return 2
        }
        guard NotificationContext.isAvailable else {
            fputs(Copy.App.notificationStatusNeedsBundle + "\n", stderr)
            return 1
        }
        guard let report = NotificationBridge.statusReport(timeout: 5) else {
            fputs(Copy.App.notificationStatusTimedOut + "\n", stderr)
            return 1
        }
        do {
            print(json ? try report.jsonText() : report.humanText(), terminator: "")
        } catch {
            fputs("Roost: \(error)\n", stderr)
            return 1
        }
        return 0
    }
}

@MainActor
@Observable
final class LiveAppModel {
    private(set) var state = AppState()
    private(set) var symbolBounceToken = 0
    private(set) var configurationPath = Config.defaultPath()

    var onStateChange: (() -> Void)?
    var onOpenPanel: (() -> Void)?
    var onClosePanel: (() -> Void)?
    /// Nil outside the app bundle; posts then fail, so the daemon's fallback fires.
    var notifications: NotificationBridge?
    private let lidSound = LidSoundPlayer()

    private let socketPath: String
    private let defaults: UserDefaults
    private var subscriptionRunning = false
    private var subscriptionGeneration = 0
    private var reconnectTask: Task<Void, Never>?
    private var snapshotReceivedAt: Date?

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) {
        self.socketPath = SocketPaths.client(environment: environment)
        self.defaults = defaults
    }

    var statusPresentation: StatusItemPresentation {
        AppPresenter.statusItem(presentationState)
    }
    var panelPresentation: PanelPresentation { AppPresenter.panel(presentationState) }

    func launch() {
        let configuration = loadConfiguration()
        if configuration.config.lidCloseSound { lidSound.preload() }
        let firstRunDone = defaults.bool(forKey: Self.firstRunDefaultsKey)
        send(
            .launch(
                config: configuration.config, policy: configuration.policy,
                firstRunDone: firstRunDone))
        send(
            .reloadConfig(
                config: configuration.config, policy: configuration.policy,
                error: configuration.error))
    }

    func reloadConfiguration() {
        let configuration = loadConfiguration()
        send(
            .reloadConfig(
                config: configuration.config, policy: configuration.policy,
                error: configuration.error))
    }

    func send(_ input: AppInput) {
        let oldPresentation = statusPresentation
        let oldConnection = state.connection
        let oldProblem = state.isProblem
        let receivedAt = Date()
        let result = AppReducer.reduce(state: state, input: input, env: currentEnvironment)
        state = result.0
        if case .response = input {
            snapshotReceivedAt = receivedAt
        } else if case .requestResult = input {
            snapshotReceivedAt = receivedAt
        }
        if statusPresentation != oldPresentation { symbolBounceToken &+= 1 }
        if state.connection == .connected {
            reconnectTask?.cancel()
            reconnectTask = nil
        }
        if state.connection != oldConnection {
            appLogger.info(
                "daemon connection changed: \(String(describing: self.state.connection), privacy: .public)"
            )
        }
        if state.isProblem != oldProblem {
            appLogger.notice(
                "daemon problem state changed: \(self.state.isProblem, privacy: .public)"
            )
        }
        execute(result.1)
        onStateChange?()
    }

    /// Feeds the current notification authorization to the reducer.
    func refreshAuthorization() {
        guard let notifications else { return }
        notifications.readAuthorization { [weak self] authorization in
            guard let self, self.state.authorization != authorization else { return }
            appLogger.info(
                "notification authorization: \(authorization.rawValue, privacy: .public)")
            self.send(.authorizationChanged(authorization))
        }
    }

    func stopTimers() {
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    private static let firstRunDefaultsKey = "roost.firstRunDone"

    private var currentEnvironment: AppEnvironment {
        AppEnvironment(
            now: Date(), localeIdentifier: Locale.current.identifier,
            timeZoneIdentifier: TimeZone.current.identifier)
    }

    private var presentationState: AppState {
        var value = state
        guard
            let receivedAt = snapshotReceivedAt, var snapshot = value.snapshot,
            var session = snapshot.session
        else { return value }
        session.remainingSeconds =
            max(
                session.remainingSeconds, 0) - Date().timeIntervalSince(receivedAt)
        session.remainingSeconds = max(session.remainingSeconds, 0)
        snapshot.session = session
        value.snapshot = snapshot
        value.now = Date()
        return value
    }

    private func loadConfiguration() -> (config: Config, policy: Policy, error: String?) {
        var config = Config()
        var errorText: String?
        do {
            let loaded = try Config.load()
            config = loaded.config
            configurationPath = loaded.path
        } catch {
            configurationPath = Config.defaultPath()
            errorText = error.localizedDescription
        }

        var policy = config.policy
        let policyLoad = PolicyFile.load(from: MachineLayout.production.policyURL)
        if !policyLoad.missing {
            policy.maxDuration = policyLoad.policy.maxDuration
            policy.minFloor = policyLoad.policy.minFloor
        }
        policy.warnBefore = config.policy.warnBefore
        policy.warnFloorGap = config.policy.warnFloorGap
        policy.maxBatteryTemperatureC = config.policy.maxBatteryTemperatureC
        policy.thermalStop = config.policy.thermalStop
        return (config, policy.clamped(), errorText)
    }

    private func execute(_ effects: [AppEffect]) {
        for effect in effects {
            switch effect {
            case .send(let request):
                if request.operation == .subscribe {
                    startSubscription()
                } else {
                    sendRequest(request)
                }
            case .post(let plan):
                post(plan)
            case .ack(let eventID):
                appLogger.info("acknowledging daemon event \(eventID, privacy: .public)")
                sendRequest(Request(operation: .ack, eventID: eventID))
            case .playLidSound:
                lidSound.play()
            case .scheduleReconnect(let delay):
                scheduleReconnect(after: delay)
            case .openPanel:
                onOpenPanel?()
            case .closePanel:
                onClosePanel?()
            case .requestAuthorization:
                requestAuthorization()
            case .fetchLog(let limit):
                sendRequest(Request(operation: .log, limit: limit))
            case .persistFirstRunDone:
                defaults.set(true, forKey: Self.firstRunDefaultsKey)
            case .runHook(let hook):
                runHook(hook)
            }
        }
    }

    /// Runs a user hook off the main thread, then reports back so a held stop
    /// ack can go out.
    private func runHook(_ hook: HookRun) {
        appLogger.info(
            "running \(hook.event.rawValue, privacy: .public) hook \(hook.id, privacy: .public)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = HookRunner.run(hook)
            let outcome: String
            if let error = result.launchError {
                outcome = "launch failed: \(error)"
            } else if result.timedOut {
                outcome = "timed out after \(Int(EndingPolicy.hookTimeout))s"
            } else {
                outcome = "exit \(result.exitCode ?? -1)"
            }
            appLogger.info(
                "\(hook.event.rawValue, privacy: .public) hook \(hook.id, privacy: .public) \(outcome, privacy: .public) in \(String(format: "%.2f", result.duration), privacy: .public)s"
            )
            DispatchQueue.main.async {
                self?.send(.hookFinished(id: hook.id, holdsAckFor: hook.holdsAckFor))
            }
        }
    }

    private func post(_ plan: NotificationPlan) {
        guard let notifications else {
            appLogger.info(
                "notifications unavailable; not posting \(plan.identifier, privacy: .public)")
            send(.notificationPosted(identifier: plan.identifier, success: false))
            return
        }
        appLogger.info(
            "posting notification \(plan.identifier, privacy: .public) category \(plan.category.rawValue, privacy: .public)"
        )
        notifications.post(plan) { [weak self] result in
            let error = result.error ?? "none"
            appLogger.info(
                "notification \(plan.identifier, privacy: .public) added=\(result.added, privacy: .public) authorization=\(result.authorization.rawValue, privacy: .public) error=\(error, privacy: .public)"
            )
            guard let self else { return }
            if self.state.authorization != result.authorization {
                self.send(.authorizationChanged(result.authorization))
            }
            self.send(.notificationPosted(identifier: plan.identifier, success: result.added))
        }
    }

    private func requestAuthorization() {
        guard let notifications else {
            appLogger.notice("notification authorization unavailable outside the app bundle")
            return
        }
        appLogger.notice("requesting notification authorization")
        notifications.requestAuthorization { [weak self] authorization in
            appLogger.notice(
                "notification authorization: \(authorization.rawValue, privacy: .public)")
            self?.send(.authorizationChanged(authorization))
        }
    }

    private func startSubscription() {
        guard !subscriptionRunning else { return }
        subscriptionRunning = true
        subscriptionGeneration &+= 1
        let generation = subscriptionGeneration
        let path = socketPath
        let client = UnixSocketClient()
        appLogger.info("connecting to daemon socket \(path, privacy: .public)")

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let failure: String?
            do {
                try client.stream(Request(operation: .subscribe), at: path) {
                    [weak self] response in
                    Task { @MainActor [weak self] in
                        self?.receive(response)
                    }
                    return true
                }
                failure = "subscription ended"
            } catch {
                failure = error.localizedDescription
            }

            let reason: AppDisconnection =
                FileManager.default.fileExists(atPath: path)
                ? .unreachable : .notInstalled
            Task { @MainActor [weak self] in
                guard let self, self.subscriptionGeneration == generation else { return }
                self.subscriptionRunning = false
                appLogger.error(
                    "daemon subscription ended: \(failure ?? "unknown", privacy: .public)")
                self.send(.disconnected(reason))
            }
        }
    }

    private func receive(_ response: Response) {
        if let entries = response.log {
            send(.logEntries(entries))
            return
        }
        if let error = response.error {
            send(.requestRefused(error))
        } else {
            if let event = response.event {
                appLogger.info("received daemon event \(event.type.rawValue, privacy: .public)")
                // Hooks come from the file as it is now, not as it was at launch.
                if [.started, .warning, .ending].contains(event.type) { reloadConfiguration() }
            }
            send(.response(response))
        }
    }

    private func sendRequest(_ request: Request) {
        let path = socketPath
        let client = UnixSocketClient()
        appLogger.info("sending daemon request \(request.operation.rawValue, privacy: .public)")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                guard let response = try client.exchange(request, at: path).first else {
                    throw UnixSocketError.streamTimedOut
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let error = response.error {
                        self.send(.requestRefused(error))
                    } else if let entries = response.log {
                        self.send(.logEntries(entries))
                    } else {
                        self.send(.requestResult(response))
                    }
                }
            } catch {
                let reason: AppDisconnection =
                    FileManager.default.fileExists(atPath: path)
                    ? .unreachable : .notInstalled
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    appLogger.error("daemon request failed: \(message, privacy: .public)")
                    self.send(.disconnected(reason))
                }
            }
        }
    }

    private func scheduleReconnect(after delay: TimeInterval) {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(delay, 0)))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.state.connection != .connected else { return }
            self.send(.reconnect)
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = LiveAppModel()
    private let notifications = NotificationBridge.makeIfAvailable()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var keyboardMonitor: Any?
    private var uiTickTask: Task<Void, Never>?
    private var minuteRefreshTask: Task<Void, Never>?

    override init() {
        super.init()
        model.onStateChange = { [weak self] in self?.refreshStatusItem() }
        model.onOpenPanel = { [weak self] in self?.showPopover() }
        model.onClosePanel = { [weak self] in self?.closePopover() }
        model.notifications = notifications
        notifications?.onAction = { [weak self] action in
            self?.handleNotificationAction(action)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        notifications?.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        createStatusItem()
        model.launch()
        model.refreshAuthorization()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshAuthorization()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.state.snapshot?.active == true else { return .terminateNow }
        appLogger.notice("quit ignored while a Roost session is active")
        model.send(.userAction(.openPanel))
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeKeyboardMonitor()
        model.stopTimers()
        uiTickTask?.cancel()
        minuteRefreshTask?.cancel()
    }

    func popoverDidClose(_ notification: Notification) {
        removeKeyboardMonitor()
        popover?.contentViewController = nil
        model.send(.userAction(.closePanel))
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
        refreshStatusItem()
    }

    private func refreshStatusItem() {
        guard let button = statusItem?.button else { return }
        let presentation = model.statusPresentation
        button.image = StatusItemArt.image(
            for: presentation, appearance: button.effectiveAppearance)
        button.toolTip = presentation.tooltip
        button.setAccessibilityLabel(presentation.voiceOverLabel)
        refreshTimers()
    }

    private func refreshTimers() {
        let active = model.state.snapshot?.active == true
        if active, model.state.panelOpen {
            if uiTickTask == nil {
                uiTickTask = Task { [weak self] in
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(for: .seconds(1))
                        } catch {
                            return
                        }
                        guard !Task.isCancelled, let self else { return }
                        self.model.send(.tick)
                    }
                }
            }
        } else {
            uiTickTask?.cancel()
            uiTickTask = nil
        }

        if active {
            if minuteRefreshTask == nil {
                minuteRefreshTask = Task { [weak self] in
                    while !Task.isCancelled {
                        let remainder = Date().timeIntervalSince1970.truncatingRemainder(
                            dividingBy: 60)
                        let delay = max(60 - remainder, 0.2)
                        do {
                            try await Task.sleep(for: .seconds(delay))
                        } catch {
                            return
                        }
                        guard !Task.isCancelled, let self else { return }
                        self.model.send(.tick)
                    }
                }
            }
        } else {
            minuteRefreshTask?.cancel()
            minuteRefreshTask = nil
        }
    }

    private func handleNotificationAction(_ action: AppNotificationAction) {
        if action == .open { NSApp.activate() }
        model.send(.notificationAction(action))
    }

    @objc private func togglePopover(_ sender: Any?) {
        model.send(.userAction(.togglePanel))
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        if popover?.isShown == true { return }
        model.reloadConfiguration()
        model.refreshAuthorization()

        let panel = popover ?? NSPopover()
        panel.behavior = .transient
        panel.delegate = self
        panel.contentViewController = NSHostingController(
            rootView: LivePanelRoot(
                model: model,
                onOpenConfig: { [weak self] in self?.openConfiguration() },
                onAbout: { NSApp.orderFrontStandardAboutPanel(nil) },
                onQuit: { [weak self] in self?.requestQuit() }))
        popover = panel
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        installKeyboardMonitor()
    }

    private func closePopover() {
        guard popover?.isShown == true else { return }
        popover?.close()
    }

    private func installKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            let monitoredEvent = MonitoredEvent(value: event)
            let consumesEvent = MainActor.assumeIsolated { () -> Bool in
                let event = monitoredEvent.value
                guard let self, self.popover?.isShown == true else { return false }
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if modifiers.contains(.command), event.charactersIgnoringModifiers == "." {
                    self.model.send(.userAction(.keyboard(.commandPeriod)))
                    return true
                }
                if event.keyCode == 53 {
                    self.model.send(.userAction(.keyboard(.escape)))
                    return true
                }
                if event.keyCode == 36 || event.keyCode == 76 {
                    self.model.send(.userAction(.keyboard(.return)))
                    return true
                }
                return false
            }
            return consumesEvent ? nil : event
        }
    }

    private func removeKeyboardMonitor() {
        if let keyboardMonitor {
            NSEvent.removeMonitor(keyboardMonitor)
            self.keyboardMonitor = nil
        }
    }

    private func openConfiguration() {
        let path = model.configurationPath
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        var directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        while !fileManager.fileExists(atPath: directory.path), directory.path != "/" {
            directory.deleteLastPathComponent()
        }
        NSWorkspace.shared.open(directory)
    }

    private func requestQuit() {
        guard model.panelPresentation.quitVisible else { return }
        NSApp.terminate(nil)
    }
}

@MainActor
private struct LivePanelRoot: View {
    @Bindable var model: LiveAppModel
    var onOpenConfig: () -> Void
    var onAbout: () -> Void
    var onQuit: () -> Void

    var body: some View {
        PanelView(
            presentation: model.panelPresentation,
            customDurationText: model.state.customDurationText,
            recentSessions: model.state.recentSessions,
            symbolBounceToken: model.symbolBounceToken,
            onAction: { model.send(.userAction($0)) }, onOpenConfig: onOpenConfig,
            onAbout: onAbout, onQuit: onQuit)
    }
}

AppEntrypoint.run()
