#if canImport(ActivityKit, _version: 313.3.7)
import AppIntents
import Foundation

@available(macOS 27.3, *)
struct NotchiIslandNavigationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Navigate Notchi Island"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Destination") var destination: String
    @Parameter(title: "Activity") var activityID: String

    init() {}

    init(_ route: NotchiIslandRoute, activityID: String) {
        destination = route.url.absoluteString
        self.activityID = activityID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOTCHI_ISLAND_WIDGET
        let presentation = NotchiPresentation.shared
        if presentation.isCurrentActivity(activityID),
           let url = URL(string: destination), let route = NotchiIslandRoute(url: url) {
            await presentation.open(route)
        }
        #endif
        return .result()
    }
}

@available(macOS 27.3, *)
struct NotchiIslandSettingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Change Notchi Settings"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Setting") var setting: String
    @Parameter(title: "Value") var value: String
    @Parameter(title: "Target") var target: String?
    @Parameter(title: "Activity") var activityID: String

    init() {}

    init(_ change: NotchiIslandSettings.Change, activityID: String) {
        setting = change.setting.rawValue
        value = change.value
        target = change.target
        self.activityID = activityID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOTCHI_ISLAND_WIDGET
        let presentation = NotchiPresentation.shared
        if presentation.isCurrentActivity(activityID), let setting = NotchiIslandSettings.Setting(rawValue: setting) {
            await presentation.apply(.init(setting: setting, value: value, target: target))
        }
        #endif
        return .result()
    }
}
#endif
