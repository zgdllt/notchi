import AppKit
import os.log
import Sparkle
import SwiftUI

private let logger = Logger(subsystem: "com.ruban.notchi", category: "AppDelegate")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private let presentation = NotchiPresentation.shared
    private let integrationCoordinator = IntegrationCoordinator.shared
    private let globalShortcutService = GlobalShortcutService.shared
    private var notchPanel: NotchPanel?
    private let windowHeightSlack: CGFloat = 50
    private var observedPanelScale = AppSettings.expandedPanelScale
    private var observedExpandOnHover = AppSettings.expandOnHover
    private var minimizeShortcutMonitor: Any?
    private var defaultsObserverToken: NSObjectProtocol?

    private var updaterStarted = false
    private var temporarilyRegularForUpdateSession = false
    private lazy var standardUserDriver = SPUStandardUserDriver(
        hostBundle: .main,
        delegate: self
    )
    private lazy var updateUserDriver = NotchiUpdateUserDriver(
        standardUserDriver: standardUserDriver,
        shouldHandleUpdaterErrorsInline: { UpdateManager.shared.shouldHandleUpdaterErrorInline },
        didBeginUpdateCheck: { cancellation in
            UpdateManager.shared.beginChecking(cancellation: cancellation)
        },
        didFinishCustomSession: { [weak self] in
            UpdateManager.shared.finishUpdateSession()
            self?.restoreAccessoryModeIfNeeded()
        }
    )
    private lazy var updater = SPUUpdater(
        hostBundle: .main,
        applicationBundle: .main,
        userDriver: updateUserDriver,
        delegate: self
    )
    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.registerDefaults()
        guard !isRunningTests else { return }

        NSApplication.shared.setActivationPolicy(.accessory)
        presentation.start { [weak self] visible in
            self?.setClassicNotchVisible(visible)
        }
        installMinimizeShortcutGuard()
        observeScreenChanges()
        observePanelExpansionChanges()
        globalShortcutService.start()
        observeWakeNotifications()
        startProviderServices()
        startUpdater()
    }

    // WHY: launch preparation and hook installation can run shell probes with
    // multi-second timeouts, so they must stay off the main thread. Usage polling starts afterwards so its CLI
    // probes reuse the cached config resolution.
    private func startProviderServices() {
        Task.detached(priority: .utility) { [integrationCoordinator] in
            integrationCoordinator.prepareForLaunch()
            integrationCoordinator.installHooksIfNeeded()
            await MainActor.run {
                NotificationCenter.default.post(name: .notchiLaunchHookInstallDidFinish, object: nil)
            }
            integrationCoordinator.start { event in
                NotchiStateMachine.shared.handleEvent(event)
            }
            await ClaudeUsageService.shared.startPolling()
            // Builds the account list after the hooks install, which also starts each other account's usage.
            await ClaudeAccountStore.shared.refreshInBackground()
            await CodexUsageService.shared.startPolling()
            await DevinUsageService.shared.startPolling()
            await DevinCloudService.shared.startPolling()
            await CostHistoryStore.shared.start()
            await CostHistoryStore.sharedCodex.start()
            await CostHistoryStore.sharedDevin.start()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { await presentation.openIslandURLs(urls) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard presentation.hasActivityToStop else { return .terminateNow }
        Task {
            await presentation.stopActivity()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        presentation.stopObserving()
        setClassicNotchVisible(false)
        if let minimizeShortcutMonitor { NSEvent.removeMonitor(minimizeShortcutMonitor) }
        if let defaultsObserverToken { NotificationCenter.default.removeObserver(defaultsObserverToken) }
        globalShortcutService.stop()
        integrationCoordinator.stop()
        ClaudeUsageService.shared.stopPolling()
        ClaudeUsageServices.shared.stopPolling()
        CodexUsageService.shared.stopPolling()
        DevinUsageService.shared.stopPolling()
        DevinCloudService.shared.stopPolling()
    }

    private func setClassicNotchVisible(_ visible: Bool) {
        if visible {
            setupNotchWindow()
        } else {
            integrationCoordinator.setHandlesClaudePrompts(false)
            SessionStore.shared.handoffPendingPromptsToClient()
            guard let notchPanel else { return }
            NotchPanelManager.shared.suspendPresentation()
            AnimationVisibility.shared.stop()
            notchPanel.orderOut(nil)
            self.notchPanel = nil
        }
    }

    private func setupNotchWindow() {
        guard notchPanel == nil else { return }
        ScreenSelector.shared.refreshScreens()
        guard let screen = ScreenSelector.shared.selectedScreen else {
            integrationCoordinator.setHandlesClaudePrompts(false)
            return
        }
        NotchPanelManager.shared.updateGeometry(for: screen)
        NotchPanelManager.shared.resumePresentation()

        let panel = NotchPanel(frame: windowFrame(for: screen))
        let hostingView = NSHostingView(rootView: NotchContentView())
        // The hosting view is pinned to the panel by constraints below; letting it also publish
        // its SwiftUI content's ideal and maximum size as constraints makes every animation
        // frame re-measure the whole notch view tree for Auto Layout.
        hostingView.sizingOptions = []

        let hitTestView = NotchHitTestView()
        hitTestView.panelManager = NotchPanelManager.shared
        hitTestView.addSubview(hostingView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: hitTestView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: hitTestView.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: hitTestView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: hitTestView.trailingAnchor),
        ])
        panel.contentView = hitTestView
        panel.orderFrontRegardless()
        AnimationVisibility.shared.start(observing: panel)
        notchPanel = panel
        integrationCoordinator.setHandlesClaudePrompts(true)
    }

    private func installMinimizeShortcutGuard() {
        minimizeShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  NSApp.activationPolicy() == .accessory,
                  notchPanel?.isVisible == true,
                  NotchPanel.isMiniaturizeShortcut(event) else { return event }
            return nil
        }
    }

    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    private func observePanelExpansionChanges() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshPanelTrackingAreas),
            name: .notchiPanelExpansionDidChange, object: nil
        )
        defaultsObserverToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let scale = AppSettings.expandedPanelScale
                let hover = AppSettings.expandOnHover
                if scale != observedPanelScale {
                    observedPanelScale = scale
                    repositionWindow()
                }
                if hover != observedExpandOnHover {
                    observedExpandOnHover = hover
                    refreshPanelTrackingAreas()
                }
            }
        }
    }

    @objc private func refreshPanelTrackingAreas() {
        MainActor.assumeIsolated { notchPanel?.contentView?.updateTrackingAreas() }
    }

    @objc private func screenParametersChanged() {
        MainActor.assumeIsolated {
            presentation.refreshDisplayMode()
            repositionWindow()
        }
    }

    private func repositionWindow() {
        guard presentation.usesClassicNotch else { return }
        guard let panel = notchPanel else {
            setupNotchWindow()
            return
        }
        ScreenSelector.shared.refreshScreens()
        guard let screen = ScreenSelector.shared.selectedScreen else {
            setClassicNotchVisible(false)
            return
        }
        NotchPanelManager.shared.updateGeometry(for: screen)
        panel.setFrame(windowFrame(for: screen), display: true)
        panel.contentView?.updateTrackingAreas()
    }

    private func windowFrame(for screen: NSScreen) -> NSRect {
        let frame = screen.frame
        let height = NotchPanelManager.shared.panelRect.height + windowHeightSlack
        return NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
    }

    private func observeWakeNotifications() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleSystemWake() {
        MainActor.assumeIsolated {
            ClaudeUsageService.shared.startPolling(afterSystemWake: true)
            ClaudeUsageServices.shared.startPolling(afterSystemWake: true)
            Task { await CodexUsageService.shared.refreshFromAPI() }
            Task { await DevinUsageService.shared.refresh() }
        }
    }

    private func startUpdater() {
        guard !updaterStarted else { return }

        do {
            try updater.start()
        } catch {
            logger.error("Failed to start Sparkle updater: \(error.localizedDescription, privacy: .public)")
            return
        }
        UpdateManager.shared.setUpdater(updater)
        updaterStarted = true
    }

    private func presentUpdateUIIfNeeded() {
        guard NSApp.activationPolicy() != .regular else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        temporarilyRegularForUpdateSession = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func restoreAccessoryModeIfNeeded() {
        guard temporarilyRegularForUpdateSession else { return }
        temporarilyRegularForUpdateSession = false
        NSApp.setActivationPolicy(.accessory)
    }

}

extension Notification.Name {
    static let notchiLaunchHookInstallDidFinish = Notification.Name("notchiLaunchHookInstallDidFinish")
}

// MARK: - SPUUpdaterDelegate

extension AppDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        UpdateManager.shared.updateFound(version: item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        UpdateManager.shared.noUpdateFound()
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        UpdateManager.shared.userMadeChoice(
            choice,
            stage: state.stage,
            version: updateItem.displayVersionString
        )
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        UpdateManager.shared.downloadStarted()
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        UpdateManager.shared.readyToInstall(version: item.displayVersionString)
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        UpdateManager.shared.readyToInstall(version: item.displayVersionString)
        return false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        UpdateManager.shared.finishUpdateSession()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let nsError = error as NSError

        if UpdateManager.shouldIgnoreAbortError(nsError) {
            return
        }

        logSparkleAbort(nsError)
        UpdateManager.shared.updateError()
    }

    private func logSparkleAbort(_ error: NSError) {
        let failureReason = error.localizedFailureReason ?? "nil"
        let recoverySuggestion = error.localizedRecoverySuggestion ?? "nil"
        let noUpdateReason = (error.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.stringValue ?? "nil"
        let latestVersion = (error.userInfo[SPULatestAppcastItemFoundKey] as? SUAppcastItem)?.displayVersionString ?? "nil"

        logger.error(
            """
            Sparkle updater aborted. domain=\(error.domain, privacy: .public) code=\(error.code, privacy: .public) description=\(error.localizedDescription, privacy: .public) failureReason=\(failureReason, privacy: .public) recoverySuggestion=\(recoverySuggestion, privacy: .public) noUpdateReason=\(noUpdateReason, privacy: .public) latestAppcastVersion=\(latestVersion, privacy: .public)
            """
        )
    }
}

// MARK: - SPUStandardUserDriverDelegate

extension AppDelegate {
    func standardUserDriverWillShowModalAlert() {
        presentUpdateUIIfNeeded()
    }

    func standardUserDriverWillFinishUpdateSession() {
        UpdateManager.shared.finishUpdateSession()
        restoreAccessoryModeIfNeeded()
    }
}
