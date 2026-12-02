import Foundation

nonisolated struct NotchiIslandSettings: Codable, Hashable, Sendable {
    enum Page: String, Codable, Hashable, Sendable {
        case root, general, sounds, customSounds, soundDetails, shortcuts, retirement
        case providers, accounts, accountDetails, accountColors, emotion, emotionModels, about
        case terrain, panelSize, displayOptions, usagePeriod
    }

    enum Setting: String, Codable, Hashable, Sendable {
        case sound, mute, previewSound, importSound, renameSound, deleteSound
        case launchAtLogin, shortcutRecord, shortcutReset, retirement
        case notchSlot, terrain, panelSize, showTerrain, showIdleSprite, showGit, showConversation, showUsage, usagePeriod
        case provider, account, accountName, accountColor, connectUsage, connectAllUsage, retryUsage, recheckProviders, openCodexSetup
        case emotionProvider, emotionModel, emotionCustomModel, emotionKey, emotionEndpoint, emotionTest, emotionFetchModels
        case checkForUpdates, dismissSession, terminate
    }

    struct Change: Codable, Hashable, Sendable {
        let setting: Setting
        let value: String
        var target: String? = nil
    }

    struct Row: Codable, Hashable, Sendable, Identifiable {
        let id: String
        let title: String
        var symbol: String? = nil
        var value: String? = nil
        var selected: Bool? = nil
        var tint: String? = nil
        var link: URL? = nil
        var change: Change? = nil
    }

    let page: Page
    let index: Int
    let pageCount: Int
    let rows: [Row]
    var parentIndex: Int? = nil
    var feedback: String? = nil
    var target: String? = nil
    var title: String? = nil
}

// An unsigned build can navigate via WidgetKit links, but linkd cannot run its intents.
// Mutating links carry a per-activity capability and can only select a currently visible action.
nonisolated struct NotchiIslandActionLink {
    let token: UUID
    let change: NotchiIslandSettings.Change

    init(token: UUID, change: NotchiIslandSettings.Change) {
        self.token = token
        self.change = change
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = "notchi-island"
        components.host = "action"
        components.queryItems = [
            .init(name: "token", value: token.uuidString),
            .init(name: "setting", value: change.setting.rawValue),
            .init(name: "value", value: change.value),
        ] + (change.target.map { [.init(name: "target", value: $0)] } ?? [])
        return components.url!
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "notchi-island", components.host == "action", components.path.isEmpty,
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil,
              let items = components.queryItems, items.count == 3 || items.count == 4,
              items[0].name == "token", let token = items[0].value.flatMap(UUID.init(uuidString:)),
              items[1].name == "setting", let setting = items[1].value.flatMap(NotchiIslandSettings.Setting.init(rawValue:)),
              items[2].name == "value", let value = items[2].value else { return nil }
        let target: String?
        if items.count == 4 {
            guard items[3].name == "target", let value = items[3].value else { return nil }
            target = value
        } else {
            target = nil
        }
        self.init(token: token, change: .init(setting: setting, value: value, target: target))
    }

    var requiresAuthentication: Bool {
        switch change.setting {
        case .sound, .mute, .previewSound, .shortcutReset, .retirement, .notchSlot, .terrain,
             .panelSize, .showTerrain, .showIdleSprite, .showGit, .showUsage, .usagePeriod,
             .accountColor, .recheckProviders:
            return false
        case .importSound, .renameSound, .deleteSound, .launchAtLogin, .shortcutRecord,
             .showConversation, .provider, .account, .accountName, .connectUsage, .connectAllUsage,
             .retryUsage, .openCodexSetup, .emotionProvider, .emotionModel, .emotionCustomModel,
             .emotionKey, .emotionEndpoint, .emotionTest, .emotionFetchModels, .checkForUpdates,
             .dismissSession, .terminate:
            return true
        }
    }

    func isAllowed(token currentToken: UUID?, in snapshot: NotchiIslandSnapshot) -> Bool {
        guard token == currentToken else { return false }
        switch change.setting {
        case .notchSlot:
            guard let side = snapshot.editingSide else { return false }
            return change.target == side.rawValue && NotchSlotContent(rawValue: change.value) != nil
        case .dismissSession:
            return change.value.isEmpty && snapshot.detail.map { $0.id.uuidString == change.target } == true
        default:
            return snapshot.settings?.rows.contains { $0.change == change } == true
                || snapshot.usage?.claudeConnection?.action == change
        }
    }
}
