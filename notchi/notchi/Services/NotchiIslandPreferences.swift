import AppKit
import Combine
import CryptoKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os

@MainActor
@Observable
final class NotchiIslandPreferences {
    typealias Settings = NotchiIslandSettings
    typealias Row = Settings.Row
    typealias Change = Settings.Change

    private var hookStatuses: [AgentProvider: AgentHookInstallStatus] = [:]
    private var codexSetup: CodexHookSetup?
    private var checkingHooks = false
    private var changingHook = false
    private var feedback: [Settings.Page: String] = [:]
    private var updateState: UpdateState = .idle
    private var modelCatalog: [EmotionAnalysisModel] = []
    private var emotionTask: Task<Void, Never>?
    private var dialogOpen = false
    private var revision = 0
    private let logger = Logger(subsystem: "com.ruban.notchi", category: "IslandSettings")
    @ObservationIgnored private var updates: AnyCancellable?

    init() {
        updates = UpdateManager.shared.$state.removeDuplicates().sink { [weak self] in self?.updateState = $0 }
    }

    func snapshot(
        page: Settings.Page, index: Int, target: String? = nil, appearance: NotchiIslandSnapshot.Appearance
    ) -> Settings {
        _ = revision
        var size = 5
        var parent: Int?
        var title: String?
        var rows: [Row]
        switch page {
        case .root:
            rows = [
                nav("General", symbol: "gearshape", route: .settings(.general)),
                nav("Appearance", symbol: "paintbrush", route: .appearance),
                nav("Providers", symbol: "link", route: .settings(.providers)),
            ]
            if appearance.showsUsage {
                rows.append(nav("Usage", symbol: "chart.bar.xaxis", route: .usageFromSettings))
            }
            rows += [
                nav("Emotion Analysis", symbol: "face.smiling", route: .settings(.emotion)),
                nav("About Notchi", symbol: "info.circle", route: .settings(.about)),
            ]
            size = 6
        case .general:
            let sound = AppSettings.notificationSoundSelection.displayName(customSounds: AppSettings.customNotificationSounds)
            rows = [
                nav("Notification Sound", symbol: "speaker.wave.2", route: .settings(.sounds), value: sound),
                toggle("Mute", symbol: "speaker.slash", on: AppSettings.isMuted, setting: .mute),
                toggle("Launch at Login", symbol: "power", on: SMAppService.mainApp.status == .enabled, setting: .launchAtLogin),
                nav("Retire Sleeping Sessions", symbol: "moon.zzz", route: .settings(.retirement), value: AppSettings.sleepRetirement.displayName),
                nav("Toggle Island Shortcut", symbol: "keyboard", route: .settings(.shortcuts),
                    value: AppSettings.panelToggleShortcut.displayName),
            ]
        case .shortcuts:
            rows = [
                action("Record Shortcut", symbol: "record.circle", value: AppSettings.panelToggleShortcut.displayName,
                       change: .init(setting: .shortcutRecord, value: "")),
                action("Reset Shortcut", symbol: "arrow.counterclockwise",
                       change: .init(setting: .shortcutReset, value: "")),
            ]
        case .sounds:
            let selected = AppSettings.notificationSoundSelection
            rows = [
                action("Preview Sound", symbol: "play.fill", change: .init(setting: .previewSound, value: "")),
                nav("Custom Sounds", symbol: "waveform", route: .settings(.customSounds)),
            ]
            rows += NotificationSound.displayOrder.map {
                option($0.displayName, isSelected: selected == .system($0), setting: .sound, value: $0.rawValue)
            }
        case .customSounds:
            let selected = AppSettings.notificationSoundSelection
            rows = [action("Import Sound", symbol: "plus", change: .init(setting: .importSound, value: ""))]
            rows += AppSettings.customNotificationSounds.map {
                Row(id: $0.id.uuidString, title: String($0.displayName.unicodeScalars.prefix(32)), symbol: "waveform",
                    value: selected == .custom($0.id) ? String(localized: "Selected") : nil,
                    link: NotchiIslandRoute.settings(.soundDetails, target: $0.id.uuidString).url)
            }
        case .soundDetails:
            if let sound = customSound(for: target) {
                title = String(sound.displayName.unicodeScalars.prefix(32))
                let selected = AppSettings.notificationSoundSelection == .custom(sound.id)
                parent = AppSettings.customNotificationSounds.firstIndex(where: { $0.id == sound.id }).map { ($0 + 1) / 5 }
                rows = [
                    option(String(localized: "Use This Sound"), isSelected: selected, setting: .sound, value: sound.id.uuidString),
                    action("Preview Sound", symbol: "play.fill", change: .init(setting: .previewSound, value: "", target: target)),
                    action("Rename Sound", symbol: "pencil", change: .init(setting: .renameSound, value: "", target: target)),
                    action("Delete Sound", symbol: "trash", change: .init(setting: .deleteSound, value: "", target: target)),
                ]
            } else {
                rows = [Row(id: "unavailable", title: String(localized: "Sound Not Found"))]
            }
        case .retirement:
            rows = SleepRetirement.allCases.map {
                option($0.displayName, isSelected: AppSettings.sleepRetirement == $0, setting: .retirement, value: $0.rawValue)
            }
        case .terrain:
            let terrain = IslandBackground.resolve(appearance.terrain)
            rows = IslandBackground.allCases.map {
                option($0.displayName, isSelected: terrain == $0, setting: .terrain, value: $0.rawValue)
            }
        case .panelSize:
            let size = appearance.panelSize.flatMap(ExpandedPanelScale.init(rawValue:)) ?? .automatic
            rows = ExpandedPanelScale.allCases.map {
                option($0.displayName, isSelected: size == $0, setting: .panelSize, value: $0.rawValue)
            }
        case .displayOptions:
            rows = [
                toggle("Show Grass Island", symbol: "leaf", on: appearance.showsScene != false, setting: .showTerrain),
                toggle("Show Sprite When Idle", symbol: "moon.zzz", on: appearance.showsIdleSprite != false, setting: .showIdleSprite),
                toggle("Show Git Branch & PR", symbol: "arrow.triangle.branch", on: appearance.showsGit != false, setting: .showGit),
                toggle("Show Conversation", symbol: "bubble.left", on: appearance.showsConversation, setting: .showConversation),
                toggle("Show Usage in Island", symbol: "chart.bar.xaxis", on: appearance.showsUsage, setting: .showUsage),
            ]
        case .usagePeriod:
            let selected = AppSettings.mainUsageBarPeriod(fromRaw: appearance.usagePeriod)
            rows = MainUsageBarPeriod.allCases.map {
                option($0.displayName, isSelected: $0 == selected, setting: .usagePeriod, value: $0.rawValue)
            }
        case .providers:
            rows = providerRows()
        case .accounts:
            size = 4
            rows = ClaudeAccountStore.shared.accounts.flatMap { account in
                let id = account.nativeIslandID
                let name = String(account.name.unicodeScalars.prefix(28))
                let available = FileManager.default.fileExists(atPath: account.directory.path)
                return [
                    Row(id: "account-\(id)", title: name, symbol: "circle.fill",
                        value: available ? nil : String(localized: "Unavailable"), selected: available && account.isNotchiEnabled,
                        tint: account.color.rawValue,
                        change: available ? .init(setting: .account, value: String(!account.isNotchiEnabled), target: id) : nil),
                    nav("Account Settings", symbol: "person.crop.circle", route: .settings(.accountDetails, target: id)),
                ]
            }
        case .accountDetails:
            if let account = account(for: target) {
                title = String(account.name.unicodeScalars.prefix(32))
                parent = ClaudeAccountStore.shared.accounts.firstIndex(of: account).map { $0 / 2 }
                rows = [
                    action("Account Name", symbol: "person", change: .init(setting: .accountName, value: "", target: target)),
                    nav("Account Color", symbol: "paintpalette", route: .settings(.accountColors, target: target),
                        value: account.color.displayName),
                    Row(id: "folder", title: String(localized: "Folder"), symbol: "folder",
                        value: String(account.directory.lastPathComponent.unicodeScalars.prefix(28))),
                ]
            } else {
                rows = [Row(id: "unavailable", title: String(localized: "Account Not Found"))]
            }
        case .accountColors:
            size = 6
            if let account = account(for: target) {
                title = String(account.name.unicodeScalars.prefix(32))
                rows = ClaudeAccountColor.allCases.map { color in
                    Row(id: color.rawValue, title: color.displayName, selected: color == account.color,
                        tint: color.rawValue, change: .init(setting: .accountColor, value: color.rawValue, target: account.nativeIslandID))
                }
            } else {
                rows = [Row(id: "unavailable", title: String(localized: "Account Not Found"))]
            }
        case .emotion:
            let provider = AppSettings.emotionAnalysisProvider
            let selectedModel = AppSettings.selectedEmotionAnalysisModel(for: provider)
            let customEndpoint = EmotionAnalysisProvider.hasCustomEndpoint(baseURL: AppSettings.apiBaseURL(for: provider))
            let hasCredentials = EmotionAnalysisCredentials.shared.apiKey(for: provider)?.isEmpty == false
                || (provider == .claude && EmotionAnalysisCredentials.shared.claudeSettingsConfig() != nil)
            rows = [
                option("Claude", isSelected: provider == .claude, setting: .emotionProvider, value: EmotionAnalysisProvider.claude.rawValue),
                option("OpenAI", isSelected: provider == .openAI, setting: .emotionProvider, value: EmotionAnalysisProvider.openAI.rawValue),
                nav("Model", symbol: "cpu", route: .settings(.emotionModels), value: selectedModel.displayName),
                action("Base URL", symbol: "link", value: customEndpoint ? String(localized: "Custom") : String(localized: "Default"),
                       change: .init(setting: .emotionEndpoint, value: provider.rawValue)),
                action("API Key", symbol: "key",
                       value: hasCredentials ? String(localized: "Connected") : String(localized: "No Key"),
                       change: .init(setting: .emotionKey, value: provider.rawValue)),
                Row(id: "key-setup", title: String(localized: "Get API Key"), symbol: "arrow.up.right", link: provider.apiKeyURL),
            ]
            if hasCredentials {
                rows.append(action("Test Configuration", symbol: "checkmark.circle", change: .init(setting: .emotionTest, value: "")))
            }
        case .emotionModels:
            let provider = AppSettings.emotionAnalysisProvider
            let selectedModel = AppSettings.selectedEmotionAnalysisModel(for: provider)
            let customEndpoint = EmotionAnalysisProvider.hasCustomEndpoint(baseURL: AppSettings.apiBaseURL(for: provider))
            rows = []
            if customEndpoint {
                rows += [
                    action("Custom Model", symbol: "pencil", change: .init(setting: .emotionCustomModel, value: provider.rawValue)),
                    action("Fetch Models", symbol: "arrow.clockwise", change: .init(setting: .emotionFetchModels, value: "")),
                ]
            }
            rows += emotionModels(for: provider).map {
                option($0.displayName, isSelected: selectedModel == $0, setting: .emotionModel, value: Self.modelActionID($0))
            }
        case .about:
            size = 6
            rows = [
                Row(id: "version", title: "Notchi", symbol: "info.circle",
                    value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String),
                action("Check for Updates", symbol: "arrow.triangle.2.circlepath", value: updateStatus,
                       change: .init(setting: .checkForUpdates, value: "")),
                Row(id: "issue", title: String(localized: "Report an Issue"), symbol: "ladybug",
                    link: URL(string: "https://github.com/sk-ruban/notchi/issues/new?template=bug_report.yml")),
                Row(id: "source", title: "GitHub", symbol: "chevron.left.forwardslash.chevron.right",
                    link: URL(string: "https://github.com/sk-ruban/notchi")),
                Row(id: "sponsor", title: String(localized: "Sponsor"), symbol: "heart",
                    link: URL(string: "https://github.com/sponsors/sk-ruban")),
                action("Quit Notchi", symbol: "power", change: .init(setting: .terminate, value: "")),
            ]
        }
        let pageCount = max(1, (rows.count + size - 1) / size)
        let position = min(max(0, index), pageCount - 1)
        let visible = Array(rows.dropFirst(position * size).prefix(size))
        return Settings(page: page, index: position, pageCount: pageCount, rows: visible,
                        parentIndex: parent, feedback: feedback[page], target: target, title: title)
    }

    func refreshHooks() async {
        guard !checkingHooks else { return }
        checkingHooks = true
        let result = await Task.detached(priority: .utility) {
            let coordinator = IntegrationCoordinator.shared
            let statuses = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map { ($0, coordinator.installStatus(for: $0)) })
            let setup = statuses[.codex] == .installed ? CodexHookStatusService.check() : nil
            return (statuses, setup)
        }.value
        hookStatuses = result.0
        codexSetup = result.1
        checkingHooks = false
    }

    func apply(_ change: Change) async {
        let enabled = Bool(change.value)
        switch change.setting {
        case .sound:
            if let sound = NotificationSound(rawValue: change.value) {
                AppSettings.notificationSoundSelection = .system(sound)
            } else if let id = UUID(uuidString: change.value),
                      AppSettings.customNotificationSounds.contains(where: { $0.id == id }) {
                AppSettings.notificationSoundSelection = .custom(id)
            }
            SoundService.shared.previewSound(AppSettings.notificationSoundSelection)
        case .mute:
            if let enabled, enabled != AppSettings.isMuted { AppSettings.toggleMute() }
        case .previewSound:
            let selection = customSound(for: change.target).map { NotificationSoundSelection.custom($0.id) }
            SoundService.shared.previewSound(selection ?? AppSettings.notificationSoundSelection)
        case .importSound:
            presentSystemDialog { [self] in importSound() }
        case .renameSound:
            if let sound = customSound(for: change.target) {
                presentSystemDialog {
                    let alert = Self.dialog("Rename Sound")
                    alert.addButton(withTitle: String(localized: "Save"))
                    alert.addButton(withTitle: String(localized: "Cancel"))
                    let field = Self.textField(in: alert, value: sound.displayName)
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                    AppSettings.renameCustomNotificationSound(id: sound.id, displayName: field.stringValue)
                }
            }
        case .deleteSound:
            if let sound = customSound(for: change.target) {
                presentSystemDialog {
                    let alert = Self.dialog("Delete Custom Sound?")
                    alert.informativeText = sound.displayName
                    alert.addButton(withTitle: String(localized: "Cancel"))
                    alert.addButton(withTitle: String(localized: "Delete")).hasDestructiveAction = true
                    if alert.runModal() == .alertSecondButtonReturn {
                        AppSettings.deleteCustomNotificationSound(id: sound.id)
                    }
                }
            }
        case .launchAtLogin:
            if let enabled, enabled != (SMAppService.mainApp.status == .enabled) {
                do {
                    if enabled { try SMAppService.mainApp.register() }
                    else { try await SMAppService.mainApp.unregister() }
                    feedback[.general] = SMAppService.mainApp.status == .requiresApproval
                        ? String(localized: "Needs Approval") : nil
                } catch {
                    logger.error("Could not change login item: \(error.localizedDescription, privacy: .private)")
                    feedback[.general] = String(localized: "Could not change Launch at Login")
                }
            }
        case .shortcutRecord:
            presentSystemDialog { [self] in recordShortcut() }
        case .shortcutReset:
            AppSettings.panelToggleShortcut = .defaultTogglePanel
            GlobalShortcutService.shared.reloadShortcut()
        case .retirement:
            if let retirement = SleepRetirement(rawValue: change.value) { AppSettings.sleepRetirement = retirement }
        case .terrain:
            if let terrain = IslandBackground(rawValue: change.value) { AppSettings.islandBackground = terrain }
        case .panelSize:
            if let size = ExpandedPanelScale(rawValue: change.value) { AppSettings.expandedPanelScale = size }
        case .showTerrain:
            if let enabled { UserDefaults.standard.set(enabled, forKey: AppSettings.showGrassIslandKey) }
        case .showIdleSprite:
            if let enabled { UserDefaults.standard.set(enabled, forKey: AppSettings.showSpriteWhenIdleKey) }
        case .showGit:
            if let enabled { UserDefaults.standard.set(enabled, forKey: AppSettings.showGitBranchAndPullRequestKey) }
        case .showConversation:
            if let enabled { AppSettings.showsIslandConversation = enabled }
        case .showUsage:
            if let enabled { AppSettings.showsIslandUsage = enabled }
        case .usagePeriod:
            if let period = MainUsageBarPeriod(rawValue: change.value) { AppSettings.mainUsageBarPeriod = period }
        case .provider:
            if let enabled, let target = change.target, let provider = AgentProvider(rawValue: target), provider != .claude {
                await setHooks(enabled, for: provider)
            }
        case .account:
            if let enabled, let account = account(for: change.target), account.isNotchiEnabled != enabled {
                let success = ClaudeAccountStore.shared.setNotchiEnabled(enabled, for: account)
                feedback[.accounts] = success ? nil : String(localized: "Could not change hooks")
            }
        case .accountName:
            if let account = account(for: change.target) {
                presentSystemDialog {
                    let alert = Self.dialog("Account Name")
                    alert.addButton(withTitle: String(localized: "Save"))
                    alert.addButton(withTitle: String(localized: "Cancel"))
                    let field = Self.textField(in: alert, value: account.name)
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                    ClaudeAccountStore.shared.rename(account, to: field.stringValue)
                }
            }
        case .accountColor:
            if let color = ClaudeAccountColor(rawValue: change.value), let account = account(for: change.target) {
                ClaudeAccountStore.shared.setColor(color, for: account)
            }
        case .connectUsage, .retryUsage:
            let usage = ClaudeUsageServices.shared
            if let target = change.target {
                let accounts = ClaudeAccountStore.shared
                guard let account = account(for: target), account.isNotchiEnabled else { return }
                let usageAccount = accounts.usageAccount(for: account)
                if change.setting == .retryUsage {
                    usage.service(for: usageAccount).retryNow()
                } else {
                    usage.connectAndStartPolling(for: usageAccount)
                }
            } else if change.setting == .retryUsage {
                ClaudeUsageService.shared.retryNow()
            } else {
                usage.connectAndStartPolling(for: .default)
            }
        case .connectAllUsage:
            ClaudeUsageServices.shared.connectAndStartPolling()
        case .recheckProviders:
            await ClaudeAccountStore.shared.refreshInBackground()
            await refreshHooks()
        case .openCodexSetup:
            if let executable = codexSetup?.executableURL,
               let launcher = try? CodexHookStatusService.writeLauncher(executable: executable) {
                NSWorkspace.shared.open(launcher)
            }
        case .emotionProvider:
            if let provider = EmotionAnalysisProvider(rawValue: change.value), provider != AppSettings.emotionAnalysisProvider {
                AppSettings.emotionAnalysisProvider = provider
                resetEmotionFeedback()
            }
        case .emotionModel:
            let provider = AppSettings.emotionAnalysisProvider
            if let model = emotionModels(for: provider).first(where: { Self.modelActionID($0) == change.value }) {
                if AppSettings.selectedEmotionAnalysisModel(for: provider) != model { cancelEmotionRequest() }
                AppSettings.setEmotionAnalysisModel(model, for: provider)
                feedback[.emotion] = nil
            }
        case .emotionCustomModel, .emotionEndpoint, .emotionKey:
            if let provider = EmotionAnalysisProvider(rawValue: change.value) {
                presentSystemDialog { [self] in editEmotionSetting(change.setting, provider: provider) }
            }
        case .emotionTest, .emotionFetchModels:
            refreshEmotionConfiguration(fetchModels: change.setting == .emotionFetchModels)
        case .checkForUpdates:
            if case .upToDate = updateState {
                if let url = URL(string: "https://github.com/sk-ruban/notchi/releases/latest") { NSWorkspace.shared.open(url) }
            } else {
                UpdateManager.shared.checkForUpdates()
            }
        case .notchSlot, .dismissSession:
            break // Handled by the presentation, which owns the current selection.
        case .terminate:
            NSApp.terminate(nil)
        }
        revision += 1
    }

    private func account(for id: String?) -> ClaudeAccount? {
        ClaudeAccountStore.shared.accounts.first { $0.nativeIslandID == id }
    }

    private func customSound(for id: String?) -> CustomNotificationSound? {
        guard let id = id.flatMap(UUID.init(uuidString:)) else { return nil }
        return AppSettings.customNotificationSounds.first { $0.id == id }
    }

    // Live Activities have no editable bindings. These AppKit dialogs are shown only on a user action.
    private func presentSystemDialog(_ show: @escaping @MainActor () -> Void) {
        guard !dialogOpen else { return }
        dialogOpen = true
        Task { @MainActor in
            defer {
                dialogOpen = false
                revision += 1
            }
            NSApp.activate()
            show()
        }
    }

    private static func dialog(_ title: LocalizedStringResource) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: title)
        return alert
    }

    private static func textField(in alert: NSAlert, value: String = "", secure: Bool = false) -> NSTextField {
        let frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        let field = secure ? NSSecureTextField(frame: frame) : NSTextField(frame: frame)
        field.stringValue = value
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return field
    }

    private func importSound() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let sound = try AppSettings.importCustomNotificationSound(from: url)
            AppSettings.notificationSoundSelection = .custom(sound.id)
            SoundService.shared.previewSound(.custom(sound.id))
            feedback[.customSounds] = nil
        } catch {
            feedback[.customSounds] = String(localized: "Sound Import Failed")
        }
    }

    private func recordShortcut() {
        let alert = Self.dialog("Record Shortcut")
        let save = alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let display = NSTextField(labelWithString: String(localized: "Press a key combination"))
        display.frame.size.width = 240
        alert.accessoryView = display
        save.isEnabled = false
        var shortcut: GlobalShortcut?
        GlobalShortcutService.shared.suspendShortcut()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === alert.window, let captured = GlobalShortcut(event: event) else { return event }
            shortcut = captured
            display.stringValue = captured.displayName
            save.isEnabled = true
            return nil
        }
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            GlobalShortcutService.shared.reloadShortcut()
        }
        if alert.runModal() == .alertFirstButtonReturn, let shortcut { AppSettings.panelToggleShortcut = shortcut }
    }

    private func emotionModels(for provider: EmotionAnalysisProvider) -> [EmotionAnalysisModel] {
        var seen = Set<EmotionAnalysisModel>()
        return (EmotionAnalysisModel.models(for: provider) + [AppSettings.selectedEmotionAnalysisModel(for: provider)] + modelCatalog)
            .filter { $0.provider == provider && seen.insert($0).inserted }
    }

    // Model IDs from custom endpoints need not fit in a Live Activity snapshot.
    static func modelActionID(_ model: EmotionAnalysisModel) -> String {
        let digest = SHA256.hash(data: Data("\(model.provider.rawValue):\(model.rawValue)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func editEmotionSetting(_ setting: Settings.Setting, provider: EmotionAnalysisProvider) {
        let secure = setting == .emotionKey
        let editingEndpoint = setting == .emotionEndpoint
        let title: LocalizedStringResource = secure ? "API Key" : editingEndpoint ? "Base URL" : "Custom Model"
        let alert = Self.dialog(title)
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if secure { alert.addButton(withTitle: String(localized: "Remove Key")).hasDestructiveAction = true }
        let field = Self.textField(in: alert, value: editingEndpoint ? AppSettings.apiBaseURL(for: provider) ?? "" : "", secure: secure)
        let result = alert.runModal()
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if secure {
            guard result == .alertThirdButtonReturn || (result == .alertFirstButtonReturn && !value.isEmpty) else { return }
            resetEmotionFeedback()
            if !AppSettings.setApiKey(result == .alertThirdButtonReturn ? nil : value, for: provider) {
                feedback[.emotion] = String(localized: "Could not save key")
            }
        } else if result == .alertFirstButtonReturn {
            if editingEndpoint {
                if !value.isEmpty, provider.endpointURL(fromBaseURL: value) == nil {
                    feedback[.emotion] = String(localized: "Invalid Base URL")
                    return
                }
                AppSettings.setApiBaseURL(value, for: provider)
                resetEmotionFeedback()
            } else if !value.isEmpty {
                cancelEmotionRequest()
                AppSettings.setEmotionAnalysisModel(EmotionAnalysisModel.resolve(value, for: provider), for: provider)
                feedback[.emotion] = nil
            }
        }
    }

    private func refreshEmotionConfiguration(fetchModels: Bool) {
        guard emotionTask == nil else { return }
        let provider = AppSettings.emotionAnalysisProvider
        let model = AppSettings.selectedEmotionAnalysisModel(for: provider)
        let key = EmotionAnalysisCredentials.shared.apiKey(for: provider)
        let url = AppSettings.apiBaseURL(for: provider)
        let page: Settings.Page = fetchModels ? .emotionModels : .emotion
        feedback[page] = fetchModels ? String(localized: "Fetching Models") : String(localized: "Testing Configuration")
        emotionTask = Task { @MainActor in
            defer { if !Task.isCancelled { emotionTask = nil } }
            do {
                if fetchModels {
                    let models = try await ModelCatalogService.shared.fetchModels(provider: provider, apiKey: key, baseURL: url)
                    guard !Task.isCancelled else { return }
                    modelCatalog = models
                    feedback[page] = String(localized: "\(models.count) Models Found")
                } else {
                    let result = try await EmotionAnalyzer.shared.testConfiguration(provider: provider, model: model, apiKey: key, baseURL: url)
                    guard !Task.isCancelled else { return }
                    let emotion = NotchiEmotion(rawValue: result.emotion.lowercased())?.displayName ?? String(localized: "Connected")
                    feedback[page] = String(localized: "\(emotion), \(result.latencyMilliseconds) ms")
                }
            } catch {
                guard !Task.isCancelled else { return }
                feedback[page] = fetchModels ? String(localized: "Could not fetch models") : String(localized: "Test failed")
            }
        }
    }

    private func resetEmotionFeedback() {
        cancelEmotionRequest()
        modelCatalog = []
        feedback[.emotion] = nil
        feedback[.emotionModels] = nil
    }

    private func cancelEmotionRequest() {
        emotionTask?.cancel()
        emotionTask = nil
        feedback[.emotion] = nil
        feedback[.emotionModels] = nil
    }

    private var updateStatus: String? {
        switch updateState {
        case .idle: nil
        case .checking: String(localized: "Checking...")
        case .upToDate: String(localized: "Up to date")
        case .updateAvailable(let version): version
        case .downloading: String(localized: "Downloading...")
        case .readyToInstall: String(localized: "Ready to install")
        case .error(let failure): failure.label
        }
    }

    private func setHooks(_ enabled: Bool, for provider: AgentProvider) async {
        guard !checkingHooks, !changingHook else { return }
        changingHook = true
        let status = await Task.detached(priority: .userInitiated) {
            IntegrationCoordinator.shared.setHooksEnabled(enabled, for: provider)
        }.value
        hookStatuses[provider] = status
        feedback[.providers] = status == .failed ? String(localized: "Could not change hooks") : nil
        await refreshHooks()
        changingHook = false
    }

    private func providerRows() -> [Row] {
        let accounts = ClaudeAccountStore.shared.accounts
        var rows = [nav("Claude Accounts", symbol: "person.2", route: .settings(.accounts),
                        value: "\(accounts.count(where: \.isNotchiEnabled))/\(accounts.count)")]
        for provider in [AgentProvider.codex, .devin] {
            let status = hookStatuses[provider]
            let current = AppSettings.areHooksEnabled(for: provider)
            let value: String? = switch status {
            case .installed:
                if provider == .codex {
                    switch codexSetup?.readiness {
                    case .approved: String(localized: "Active")
                    case .needsApproval: String(localized: "Needs Approval")
                    case .disabled: String(localized: "Off in Codex")
                    case .notRegistered: String(localized: "Not Registered")
                    case .unverified, nil: String(localized: "Unverified")
                    }
                } else {
                    String(localized: "Installed")
                }
            case .notInstalled: String(localized: "Not Installed")
            case .providerUnavailable: String(localized: "Unavailable")
            case .failed: String(localized: "Error")
            case .disabled: String(localized: "Off")
            case nil: checkingHooks ? String(localized: "Checking...") : nil
            }
            let available = status != nil && status != .providerUnavailable && !checkingHooks && !changingHook
            let nextValue = !current || status == .notInstalled || status == .failed
            rows.append(Row(id: provider.rawValue, title: provider.displayName, symbol: "link", value: value,
                            selected: current && status == .installed,
                            change: available ? .init(setting: .provider, value: String(nextValue), target: provider.rawValue) : nil))
        }
        let connected = ClaudeUsageServices.shared.isAnyAccountConnected
        rows.append(action(connected ? "Reconnect Claude Usage" : "Connect Claude Usage", symbol: "arrow.clockwise.circle",
                           value: connected ? String(localized: "Connected") : nil,
                           change: .init(setting: .connectAllUsage, value: "")))
        if codexSetup?.executableURL != nil && codexSetup?.readiness != .approved {
            rows.append(action("Open Codex for /hooks", symbol: "terminal",
                               change: .init(setting: .openCodexSetup, value: "")))
        }
        rows.append(action("Recheck Hooks", symbol: "arrow.clockwise", change: .init(setting: .recheckProviders, value: "")))
        return rows
    }

    private func nav(
        _ title: LocalizedStringResource, symbol: String, route: NotchiIslandRoute, value: String? = nil
    ) -> Row {
        Row(id: route.url.absoluteString, title: String(localized: title), symbol: symbol,
            value: value.map { String($0.unicodeScalars.prefix(28)) }, link: route.url)
    }

    private func toggle(_ title: LocalizedStringResource, symbol: String, on: Bool, setting: Settings.Setting) -> Row {
        Row(id: setting.rawValue, title: String(localized: title), symbol: symbol,
            selected: on, change: .init(setting: setting, value: String(!on)))
    }

    private func action(_ title: LocalizedStringResource, symbol: String, value: String? = nil, change: Change) -> Row {
        Row(id: change.setting.rawValue, title: String(localized: title), symbol: symbol, value: value, change: change)
    }

    private func option(_ title: String, isSelected: Bool, setting: Settings.Setting, value: String) -> Row {
        Row(id: value, title: String(title.unicodeScalars.prefix(32)), selected: isSelected,
            change: .init(setting: setting, value: value))
    }
}
