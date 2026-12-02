import AppKit
import Darwin
import LocalAuthentication
import Observation
import SwiftUI
import os

@MainActor
final class NotchiPresentation: NSObject, NSMenuDelegate {
    static let shared = NotchiPresentation()

    private static var supportsNativeIsland: Bool {
        #if canImport(ActivityKit, _version: 313.3.7)
        if #available(macOS 27.3, *) {
            return Bundle.main.builtInPlugInsURL.map {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("NotchiIslandWidget.appex").path)
            } == true
        }
        #endif
        return false
    }

    private static let modelIdentifier: String? = {
        var length = 0
        guard sysctlbyname("hw.model", nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        guard bytes.withUnsafeMutableBytes({ sysctlbyname("hw.model", $0.baseAddress, &length, nil, 0) }) == 0 else {
            return nil
        }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }()

    private let logger = Logger(subsystem: "com.ruban.notchi", category: "IslandPresentation")
    private var showClassicNotch: (@MainActor (Bool) -> Void)?
    private var mode: NotchiDisplayMode.Resolved?
    private var modeSwitchTask: Task<Void, Never>?
    var usesClassicNotch: Bool { mode == .classicNotch && modeSwitchTask == nil }
    private var usesNativeIsland: Bool { mode == .nativeIsland && modeSwitchTask == nil }

    #if canImport(ActivityKit, _version: 313.3.7)
    @Observable
    fileprivate final class IslandViewState {
        var selection: NotchiIslandSnapshot.Selection = .overview(page: 0)
        var preferences = NotchiIslandSnapshot.Appearance.current
        var sceneOnly = false
        var usageReturnsToSettings = false
    }

    private let sessionStore = SessionStore.shared
    private let viewState = IslandViewState()
    private let islandPreferences = NotchiIslandPreferences()
    private var nativeActivity: Any?
    private var pendingActivation: UUID?
    private var supportsIslandIntents = false
    private var snapshotTask: Task<Void, Never>?
    @available(macOS 27.3, *)
    private var activity: NativeIslandActivity? { nativeActivity as? NativeIslandActivity }
    private var snapshot: NotchiIslandSnapshot {
        let selection = viewState.selection
        var snapshot = sessionStore.islandSnapshot(
            selection: selection, preferences: viewState.preferences, sceneOnly: viewState.sceneOnly
        )
        if case .usage = selection, viewState.usageReturnsToSettings {
            snapshot.usageReturnsToSettings = true
        }
        if case .settings(let page, let index, let target) = selection {
            snapshot.settings = islandPreferences.snapshot(
                page: page, index: index, target: target, appearance: viewState.preferences
            )
        }
        return snapshot
    }
    #endif
    private var recoveryItem: NSStatusItem?

    private var activityStatus: IslandActivityStatus {
        #if canImport(ActivityKit, _version: 313.3.7)
        if #available(macOS 27.3, *) { return activity?.status ?? .unavailable }
        #endif
        return .unavailable
    }
    var hasActivityToStop: Bool { activityStatus == .active || activityStatus == .stopping }

    func start(showClassicNotch: @escaping @MainActor (Bool) -> Void) {
        guard self.showClassicNotch == nil else { return }
        self.showClassicNotch = showClassicNotch
        #if canImport(ActivityKit, _version: 313.3.7)
        if #available(macOS 27.3, *), Self.supportsNativeIsland {
            reloadPreferences()
            supportsIslandIntents = NativeIslandActivity.supportsIntents(in: .main)
            nativeActivity = NativeIslandActivity(supportsActions: supportsIslandIntents) { [weak self] in
                self?.snapshot.keepsActivity == true
            }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            item.menu = menu
            recoveryItem = item
            updateRecoveryItem(waiting: false)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(defaultsChanged),
                name: UserDefaults.didChangeNotification,
                object: nil
            )
        }
        #endif
        refreshDisplayMode()
    }

    func stopObserving() {
        modeSwitchTask?.cancel()
        #if canImport(ActivityKit, _version: 313.3.7)
        stopObservingNative()
        NotificationCenter.default.removeObserver(self)
        #endif
    }

    func togglePresentation() {
        if usesClassicNotch {
            NotchPanelManager.shared.toggle()
        } else if usesNativeIsland {
            toggleIsland()
        }
    }

    func refreshDisplayMode() {
        guard let showClassicNotch, modeSwitchTask == nil else { return }
        let desired = AppSettings.displayMode.resolved(
            nativeAvailable: Self.supportsNativeIsland,
            hasIslandDisplay: NotchiDisplayMode.hasIslandDisplay(
                model: Self.modelIdentifier, builtInDisplayIsOnline: NSScreen.screens.contains(where: \.isBuiltIn)
            )
        )
        guard desired != mode else { return }

        #if canImport(ActivityKit, _version: 313.3.7)
        if desired == .classicNotch {
            stopObservingNative()
            if hasActivityToStop {
                // Wait for this app's activity to leave before showing the overlay.
                modeSwitchTask = Task {
                    await stopActivity()
                    guard !Task.isCancelled else { return }
                    modeSwitchTask = nil
                    refreshDisplayMode()
                    if usesNativeIsland { observeNative() }
                }
                return
            }
        }
        #endif

        mode = desired
        switch desired {
        case .classicNotch:
            showClassicNotch(true)
            updateRecoveryItem(waiting: false)
        case .nativeIsland:
            showClassicNotch(false)
            #if canImport(ActivityKit, _version: 313.3.7)
            observeNative()
            #endif
        }
        logger.notice("Display mode: \(desired.rawValue, privacy: .public)")
    }

    #if canImport(ActivityKit, _version: 313.3.7)
    private func observeNative() {
        guard #available(macOS 27.3, *), snapshotTask == nil else { return }
        snapshotTask = Task {
            for await state in Observations({ self.snapshot }) {
                guard usesNativeIsland else { return }
                publish(state)
            }
        }
    }

    private func stopObservingNative() {
        pendingActivation = nil
        snapshotTask?.cancel()
        snapshotTask = nil
    }

    private func publish(_ state: NotchiIslandSnapshot) {
        if #available(macOS 27.3, *) { activity?.publish(state) }
        updateRecoveryItem(waiting: state.pendingCount > 0)
    }

    @objc private nonisolated func defaultsChanged() {
        Task { @MainActor [weak self] in
            self?.reloadPreferences()
            self?.refreshDisplayMode()
        }
    }

    private func reloadPreferences() {
        let preferences = NotchiIslandSnapshot.Appearance.current
        if viewState.preferences != preferences { viewState.preferences = preferences }
    }
    #endif

    private func updateRecoveryItem(waiting: Bool) {
        let label = waiting ? String(localized: "Notchi: Needs Attention") : String(localized: "Notchi")
        guard let button = recoveryItem?.button, button.toolTip != label else { return }
        button.image = NSImage(
            systemSymbolName: waiting ? "exclamationmark.circle" : "capsule",
            accessibilityDescription: label
        )
        button.toolTip = label
    }

    private func toggleIsland() {
        #if canImport(ActivityKit, _version: 313.3.7)
        if hasActivityToStop {
            Task { await stopActivity() }
        } else {
            showFromUserAction()
        }
        #endif
    }

    private func showFromUserAction() {
        #if canImport(ActivityKit, _version: 313.3.7)
        startFromUserAction(.overview(page: 0))
        #endif
    }

    func stopActivity() async {
        #if canImport(ActivityKit, _version: 313.3.7)
        pendingActivation = nil
        if #available(macOS 27.3, *) { await activity?.stop() }
        #endif
    }

    func isCurrentActivity(_ id: String) -> Bool {
        #if canImport(ActivityKit, _version: 313.3.7)
        if #available(macOS 27.3, *), usesNativeIsland { return activity?.isCurrent(id) == true }
        #endif
        return false
    }

    func openIslandURLs(_ urls: [URL]) async {
        for url in urls {
            if let route = NotchiIslandRoute(url: url) {
                await open(route)
                return
            }
            #if canImport(ActivityKit, _version: 313.3.7)
            if #available(macOS 27.3, *), usesNativeIsland, !supportsIslandIntents,
               let link = NotchiIslandActionLink(url: url),
               link.isAllowed(token: activity?.fallbackActionToken, in: snapshot) {
                if link.requiresAuthentication {
                    let reason = String(localized: "Confirm this Notchi action.")
                    guard (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true,
                          link.isAllowed(token: activity?.fallbackActionToken, in: snapshot) else { return }
                }
                await apply(link.change)
                return
            }
            #endif
        }
    }

    func open(_ route: NotchiIslandRoute) async {
        #if canImport(ActivityKit, _version: 313.3.7)
        guard #available(macOS 27.3, *), usesNativeIsland, let activity, activity.status == .active else { return }
        switch route {
        case .sessions(let page): viewState.selection = .overview(page: page)
        case .showActivity(let visible):
            let current = snapshot
            guard current.scene != nil else { return }
            viewState.sceneOnly = !visible
            viewState.selection = .overview(page: current.page)
        case .session(let id, let page, let activityPage):
            if let session = sessionStore.session(islandID: id) { sessionStore.selectSession(session.sessionKey) }
            viewState.selection = .session(id, fromPage: page, activityPage: activityPage)
        case .usage(let page, let provider, let account, let day, let accountPage):
            // Provider, account and chart links stay in the current dashboard.
            if case .usage = viewState.selection {} else { viewState.usageReturnsToSettings = false }
            viewState.selection = .usage(fromPage: page, provider: provider, account: account, day: day, accountPage: accountPage)
        case .usageFromSettings:
            viewState.usageReturnsToSettings = true
            viewState.selection = .usage(fromPage: snapshot.page)
        case .appearance: viewState.selection = .appearance
        case .slots(let side): viewState.selection = .slots(side)
        case .settings(let page, let index, let target):
            viewState.selection = .settings(page, index: index, target: target)
            if page == .providers { Task { await islandPreferences.refreshHooks() } }
        case .close:
            guard snapshot.canPresent else {
                await stopActivity()
                return
            }
            viewState.selection = .overview(page: 0)
        case .openAgent(let id):
            if let session = sessionStore.session(islandID: id) { TerminalJumpService.shared.jump(to: session) }
            return
        case .openPullRequest(let id):
            if viewState.preferences.showsGit != false,
               let pullRequest = sessionStore.session(islandID: id)?.gitPullRequest,
               let url = URL(string: pullRequest.url), url.scheme == "https" {
                NSWorkspace.shared.open(url)
            }
            return
        }
        await activity.publishAndWait(snapshot)
        #endif
    }

    func apply(_ change: NotchiIslandSettings.Change) async {
        #if canImport(ActivityKit, _version: 313.3.7)
        guard #available(macOS 27.3, *), usesNativeIsland, let activity, activity.status == .active else { return }
        if change.setting == .notchSlot {
            if let side = change.target.flatMap(NotchiIslandSnapshot.Side.init(rawValue:)),
               let slot = NotchSlotContent(rawValue: change.value) {
                await setSlot(slot, for: side)
            }
            return
        } else if change.setting == .dismissSession, let id = change.target.flatMap(UUID.init(uuidString:)),
           let session = sessionStore.session(islandID: id) {
            NotchiStateMachine.shared.dismissSession(matchingStableId: session.id)
        } else {
            await islandPreferences.apply(change)
        }
        reloadPreferences()
        await activity.publishAndWait(snapshot)
        #endif
    }

    #if canImport(ActivityKit, _version: 313.3.7)
    private func startFromUserAction(_ selection: NotchiIslandSnapshot.Selection) {
        guard #available(macOS 27.3, *), usesNativeIsland, let activity, activity.status.canStart else { return }
        reloadPreferences()
        viewState.selection = selection
        viewState.usageReturnsToSettings = false
        let id = UUID()
        pendingActivation = id
        Task { [weak self] in
            guard let self, pendingActivation == id else { return }
            defer { if pendingActivation == id { pendingActivation = nil } }
            let workspace = NSWorkspace.shared
            if workspace.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                // AppKit's activation notification can precede ActivityKit's foreground check.
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                do {
                    _ = try await workspace.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
                } catch {
                    logger.error("Could not activate Notchi: \(error.localizedDescription, privacy: .public)")
                    return
                }
            }
            // Launch Services can return before ActivityKit sees the app as foreground.
            // Retry only this user-initiated request and only for a visibility refusal.
            for attempt in 0...5 {
                guard pendingActivation == id, usesNativeIsland else { return }
                let result = activity.startFromUserAction(with: snapshot, retryVisibility: attempt < 5)
                guard result == .waitingForForeground else { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func showFromMenu(_ route: NotchiIslandRoute, selection: NotchiIslandSnapshot.Selection) {
        if activityStatus == .active {
            Task { await open(route) }
        } else {
            startFromUserAction(selection)
        }
    }
    #endif

    func setSlot(_ slot: NotchSlotContent, for side: NotchiIslandSnapshot.Side) async {
        switch side {
        case .left: AppSettings.notchLeftContent = slot
        case .right: AppSettings.notchRightContent = slot
        }
        #if canImport(ActivityKit, _version: 313.3.7)
        reloadPreferences()
        #endif
        await open(.appearance)
    }

    func setConversation(_ enabled: Bool) async {
        AppSettings.showsIslandConversation = enabled
        #if canImport(ActivityKit, _version: 313.3.7)
        reloadPreferences()
        #endif
        await open(.appearance)
    }

    func setUsageVisibility(_ enabled: Bool) async {
        AppSettings.showsIslandUsage = enabled
        #if canImport(ActivityKit, _version: 313.3.7)
        reloadPreferences()
        #endif
        await open(.appearance)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if usesClassicNotch {
            addItem("Toggle Panel", action: #selector(togglePresentationFromMenu), to: menu)
        }
        #if canImport(ActivityKit, _version: 313.3.7)
        if usesNativeIsland { populateNativeMenu(menu) }
        #endif
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let modes = NSMenu()
        modes.autoenablesItems = false
        for mode in NotchiDisplayMode.allCases {
            let item = addItem(mode.title, action: #selector(selectDisplayMode(_:)),
                               enabled: modeSwitchTask == nil, to: modes)
            item.representedObject = mode.rawValue
            item.state = AppSettings.displayMode == mode ? .on : .off
        }
        addItem("Display Mode", action: nil, to: menu).submenu = modes
        addItem("Quit Notchi", action: #selector(quitFromMenu), to: menu)
    }

    #if canImport(ActivityKit, _version: 313.3.7)
    private func populateNativeMenu(_ menu: NSMenu) {
        let status = activityStatus
        switch status {
        case .active, .stopping:
            addItem("Stop Island", action: #selector(togglePresentationFromMenu), enabled: status == .active, to: menu)
        case .disabled:
            addItem("Live Activities Off", action: nil, enabled: false, to: menu)
        case .failed:
            addItem("Retry Start Island", action: #selector(togglePresentationFromMenu), enabled: status.canStart, to: menu)
        case .ready:
            addItem("Start Island", action: #selector(togglePresentationFromMenu), enabled: status.canStart, to: menu)
        case .unavailable:
            addItem("Start Island", action: nil, enabled: false, to: menu)
        }
        menu.addItem(.separator())
        let canOpen = status.canStart || status == .active
        addItem("Island Settings", action: #selector(showSettingsFromMenu), enabled: canOpen, to: menu)
        addItem("Island Usage", action: #selector(showUsageFromMenu),
                enabled: canOpen && viewState.preferences.showsUsage, to: menu)
        if !supportsIslandIntents || !canOpen {
            let preferences = NotchiIslandSnapshot.Appearance.current
            slotMenu("Notch Left", side: .left, current: preferences.left, parent: menu)
            slotMenu("Notch Right", side: .right, current: preferences.right, parent: menu)
            addItem("Show Conversation in Island", action: #selector(toggleConversationFromMenu), to: menu)
                .state = preferences.showsConversation ? .on : .off
            addItem("Show Usage in Island", action: #selector(toggleUsageFromMenu), to: menu)
                .state = preferences.showsUsage ? .on : .off
            addItem("Reconnect Claude Usage", action: #selector(reconnectUsageFromMenu), to: menu)
            addItem("Mute", action: #selector(toggleMuteFromMenu), to: menu).state = AppSettings.isMuted ? .on : .off
            let providers = NSMenu()
            providers.autoenablesItems = false
            for provider in [AgentProvider.codex, .devin] where AppSettings.areHooksEnabled(for: provider) {
                addItem("Disable \(provider.displayName) Hooks", action: #selector(disableProviderFromMenu(_:)), to: providers)
                    .representedObject = provider.rawValue
            }
            for account in ClaudeAccountStore.shared.accounts where account.isNotchiEnabled {
                addItem("Disable Hooks: \(account.name)", action: #selector(disableAccountFromMenu(_:)), to: providers)
                    .representedObject = account.nativeIslandID
            }
            if !providers.items.isEmpty {
                addItem("Installed Hooks", action: nil, to: menu).submenu = providers
            }
        }
    }
    #endif

    @discardableResult
    private func addItem(
        _ title: LocalizedStringResource, action: Selector?, enabled: Bool = true, to menu: NSMenu
    ) -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    private func slotMenu(
        _ title: LocalizedStringResource, side: NotchiIslandSnapshot.Side, current: NotchSlotContent, parent: NSMenu
    ) {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for slot in NotchSlotContent.allCases {
            let item = NSMenuItem(title: slot.displayName, action: #selector(selectSlotFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = slot.rawValue
            item.tag = side == .left ? 0 : 1
            item.state = slot == current ? .on : .off
            submenu.addItem(item)
        }
        addItem(title, action: nil, to: parent).submenu = submenu
    }

    @objc private func togglePresentationFromMenu() { togglePresentation() }
    @objc private func selectDisplayMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = NotchiDisplayMode(rawValue: raw) else { return }
        AppSettings.displayMode = mode
        refreshDisplayMode()
    }
    @objc private func showSettingsFromMenu() {
        #if canImport(ActivityKit, _version: 313.3.7)
        showFromMenu(.settings(), selection: .settings(.root, index: 0))
        #endif
    }
    @objc private func showUsageFromMenu() {
        #if canImport(ActivityKit, _version: 313.3.7)
        viewState.usageReturnsToSettings = false
        showFromMenu(.usage(), selection: .usage(fromPage: 0))
        #endif
    }
    @objc private func reconnectUsageFromMenu() { ClaudeUsageServices.shared.connectAndStartPolling() }
    @objc private func toggleMuteFromMenu() { AppSettings.toggleMute() }
    @objc private func disableProviderFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let provider = AgentProvider(rawValue: raw) else { return }
        Task.detached { _ = IntegrationCoordinator.shared.setHooksEnabled(false, for: provider) }
    }
    @objc private func disableAccountFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let account = ClaudeAccountStore.shared.accounts.first(where: { $0.nativeIslandID == id }) else { return }
        _ = ClaudeAccountStore.shared.setNotchiEnabled(false, for: account)
    }
    @objc private func toggleConversationFromMenu() {
        Task { await setConversation(!AppSettings.showsIslandConversation) }
    }
    @objc private func selectSlotFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let slot = NotchSlotContent(rawValue: raw) else { return }
        Task { await setSlot(slot, for: sender.tag == 0 ? .left : .right) }
    }
    @objc private func toggleUsageFromMenu() {
        Task { await setUsageVisibility(!AppSettings.showsIslandUsage) }
    }
    @objc private func quitFromMenu() { NSApp.terminate(nil) }
}
