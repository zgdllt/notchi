import Foundation

nonisolated struct NotchiIslandSnapshot: Codable, Hashable, Sendable {
    enum Phase: String, Codable, Sendable {
        case permission, question, waiting, compacting, working, idle, sleeping

        var needsAttention: Bool {
            self == .permission || self == .question || self == .waiting
        }

        var priority: Int {
            switch self {
            case .permission, .question: 0
            case .waiting: 1
            case .working, .compacting: 2
            case .idle: 3
            case .sleeping: 4
            }
        }
    }

    struct Session: Codable, Hashable, Sendable, Identifiable {
        let id: UUID
        let provider: String
        let project: String
        let phase: Phase
        let sprite: Mascot
        let startedAt: Date
        var branch: String? = nil
        var pullRequest: Int? = nil
        var contextPercent: Int? = nil
        var mode: String? = nil
        var number: Int? = nil
        var topic: String? = nil
        var name: String? = nil

        var displayName: String { name ?? (project.isEmpty ? provider : project) }
        var title: String { number.map { "\(displayName) #\($0)" } ?? displayName }
    }

    struct Scene: Codable, Hashable, Sendable {
        struct Character: Codable, Hashable, Sendable, Identifiable {
            let id: UUID
            let sprite: Mascot
            let x: Int
            let depth: Int
        }

        let terrain: String
        let characters: [Character]
    }

    struct Mascot: Codable, Hashable, Sendable {
        let sheet: String
        let frame: Int
        var mirrored: Bool? = nil

        static let claude = Self(sheet: "claude_idle_neutral", frame: 0)
        static let codex = Self(sheet: "codex_idle_neutral", frame: 0)
    }

    enum CompactSlot: Codable, Hashable, Sendable {
        case mascot(sessionID: UUID, provider: String, phase: Phase, sprite: Mascot)
        case ring(provider: AgentProvider, percent: Int?, stale: Bool, account: String? = nil)

        var route: NotchiIslandRoute {
            switch self {
            case .mascot(let id, _, _, _): .session(id)
            case .ring(let provider, _, _, let account): .usage(provider: provider, account: account)
            }
        }

        var isMascot: Bool {
            if case .mascot = self { return true }
            return false
        }
    }

    struct Conversation: Codable, Hashable, Sendable {
        let prompt: String?
        let reply: String?

        init?(prompt: String?, reply: String?) {
            self.prompt = Self.snippet(prompt, limit: 72)
            self.reply = Self.snippet(reply, limit: 128)
            if self.prompt == nil && self.reply == nil { return nil }
        }

        static func snippet(_ value: String?, limit: Int) -> String? {
            guard let value else { return nil }
            // Bound scalars rather than graphemes to bound the encoded ActivityKit payload.
            let line = String(value.unicodeScalars.prefix(512))
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            guard !line.isEmpty else { return nil }
            let prefix = line.unicodeScalars.prefix(limit)
            return String(prefix) + (prefix.endIndex == line.unicodeScalars.endIndex ? "" : "\u{2026}")
        }
    }

    struct Quota: Codable, Hashable, Sendable, Identifiable {
        let provider: String
        let current: Int?
        let weekly: Int?
        let stale: Bool
        var unlimited: Bool? = nil

        var id: String { provider }
    }

    struct ToolActivity: Codable, Hashable, Sendable {
        enum Status: String, Codable, Hashable, Sendable { case running, completed, failed }
        let name: String
        let status: Status
        var fileName: String? = nil
    }

    struct ActivityPage: Codable, Hashable, Sendable {
        struct Item: Codable, Hashable, Sendable {
            enum Role: String, Codable, Sendable { case user, assistant }

            let time: Date
            let tool: ToolActivity?
            let text: String?
            var role: Role? = nil
        }

        let index: Int
        let count: Int
        let rows: [Item]
    }

    struct Appearance: Codable, Hashable, Sendable {
        let left: NotchSlotContent
        let right: NotchSlotContent
        let showsUsage: Bool
        let showsConversation: Bool
        var terrain: String? = nil
        var showsScene: Bool? = nil
        var showsIdleSprite: Bool? = nil
        var showsGit: Bool? = nil
        var usagePeriod: String? = nil
        var panelSize: String? = nil
        var usageTrackingEnabled: Bool? = nil
    }

    enum Side: String, Codable, Hashable, Sendable {
        case left, right
    }

    enum Selection: Equatable {
        case overview(page: Int)
        case session(UUID, fromPage: Int, activityPage: Int? = nil)
        case usage(fromPage: Int, provider: AgentProvider? = nil, account: String? = nil, day: Int? = nil, accountPage: Int = 0)
        case appearance
        case slots(Side)
        case settings(NotchiIslandSettings.Page, index: Int, target: String? = nil)
    }

    static let pageSize = 3
    let page: Int
    let pageCount: Int
    let sessions: [Session]
    let sessionCount: Int
    let pendingCount: Int
    let phase: Phase
    let detail: Session?
    let quotas: [Quota]?
    let leading: CompactSlot?
    let trailing: CompactSlot?
    let conversation: Conversation?
    let latestTool: ToolActivity?
    let appearance: Appearance?
    let editingSide: Side?
    var scene: Scene? = nil
    var activity: ActivityPage? = nil
    var usage: NotchiIslandUsage? = nil
    var settings: NotchiIslandSettings? = nil
    var mainUsage: NotchiIslandUsage.Period? = nil
    var showsUsageLink: Bool? = nil
    var usageProvider: AgentProvider? = nil
    var largeContent: Bool? = nil
    var sceneOnly: Bool? = nil
    var usageReturnsToSettings: Bool? = nil

    var canPresent: Bool { sessionCount > 0 || leading != nil || trailing != nil }

    // An open page remains usable even if its last session or quota disappears.
    var keepsActivity: Bool { canPresent || settings != nil || appearance != nil || usage != nil }

    var minimal: CompactSlot? {
        if trailing?.isMascot == true { return trailing }
        if leading?.isMascot == true { return leading }
        return trailing ?? leading
    }

    var compactFallback: String? {
        guard minimal == nil else { return nil }
        if pendingCount > 0 { return "exclamationmark.circle.fill" }
        if sessionCount > 0 { return "list.bullet" }
        if settings != nil || appearance != nil { return "gearshape" }
        if usage != nil { return "chart.bar.xaxis" }
        return nil
    }

    var compactRoute: NotchiIslandRoute {
        // Compact presentations share one system tap target.
        if leading != nil, trailing != nil { return .sessions() }
        if sessionCount == 0 {
            if let settings { return .settings(settings.page, index: settings.index, target: settings.target) }
            if minimal == nil {
                if appearance != nil { return editingSide.map(NotchiIslandRoute.slots) ?? .appearance }
                if let usage {
                    return .usage(provider: usage.provider, account: usage.routeAccount,
                                  day: usage.cost?.selectedDay.map { NotchiIslandUsage.Cost.dayID($0.date) },
                                  accountPage: usage.accountBreakdown?.page ?? 0)
                }
            }
        }
        return (trailing ?? leading)?.route ?? .sessions()
    }
}

nonisolated enum NotchiIslandRoute: Equatable, Sendable {
    case sessions(page: Int = 0)
    case session(UUID, fromPage: Int = 0, activityPage: Int? = nil)
    case usage(fromPage: Int = 0, provider: AgentProvider? = nil, account: String? = nil, day: Int? = nil, accountPage: Int = 0)
    case usageFromSettings
    case showActivity(Bool)
    case appearance
    case slots(NotchiIslandSnapshot.Side)
    case settings(NotchiIslandSettings.Page = .root, index: Int = 0, target: String? = nil)
    case close
    case openAgent(UUID)
    case openPullRequest(UUID)

    var url: URL {
        let path: String = switch self {
        case .sessions(let page): "sessions/\(page)"
        case .session(let id, let page, let activityPage):
            "session/\(id.uuidString)/\(page)" + (activityPage.map { "/\($0)" } ?? "")
        case .usage(let page, let provider, let account, let day, let accountPage):
            "usage/\(page)/\(provider?.rawValue ?? "all")" + (
                account == nil && day == nil && accountPage == 0 ? "" : "/\(account ?? "default")/\(day ?? -1)"
            ) + (accountPage == 0 ? "" : "/\(accountPage)")
        case .usageFromSettings: "settings-usage"
        case .showActivity(let visible): visible ? "show-activity" : "hide-activity"
        case .appearance: "appearance"
        case .slots(let side): "slots/\(side.rawValue)"
        case .settings(let page, let index, let target):
            "settings/\(page.rawValue)/\(index)" + (target.map { "/\($0)" } ?? "")
        case .close: "close"
        case .openAgent(let id): "open-agent/\(id.uuidString)"
        case .openPullRequest(let id): "open-pr/\(id.uuidString)"
        }
        return URL(string: "notchi-island://\(path)")!
    }

    init?(url: URL) {
        guard url.scheme == "notchi-island",
              let host = url.host,
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }

        let segments = url.path.split(separator: "/").map(String.init)
        switch (host, segments.count) {
        case ("sessions", 0): self = .sessions()
        case ("usage", 0): self = .usage()
        case ("settings-usage", 0): self = .usageFromSettings
        case ("show-activity", 0): self = .showActivity(true)
        case ("hide-activity", 0): self = .showActivity(false)
        case ("settings", 0): self = .settings()
        case ("appearance", 0): self = .appearance
        case ("close", 0): self = .close
        case ("sessions", 1):
            guard let page = Int(segments[0]) else { return nil }
            self = .sessions(page: page)
        case ("session", 1):
            guard let id = UUID(uuidString: segments[0]) else { return nil }
            self = .session(id)
        case ("session", 2), ("session", 3):
            guard let id = UUID(uuidString: segments[0]), let page = Int(segments[1]) else { return nil }
            let activityPage = segments.count == 3 ? Int(segments[2]) : nil
            guard segments.count == 2 || activityPage != nil else { return nil }
            self = .session(id, fromPage: page, activityPage: activityPage)
        case ("usage", 2), ("usage", 4), ("usage", 5):
            guard let page = Int(segments[0]),
                  segments[1] == "all" || AgentProvider(rawValue: segments[1]) != nil else { return nil }
            var account: String?
            var day: Int?
            if segments.count >= 4 {
                let id = segments[2]
                guard Self.validIdentifier(id),
                      let requestedDay = Int(segments[3]), requestedDay >= -1 else { return nil }
                if id != "default" { account = id }
                if requestedDay >= 0 { day = requestedDay }
            }
            let accountPage = segments.count == 5 ? Int(segments[4]) : 0
            guard let accountPage, accountPage >= 0 else { return nil }
            self = .usage(fromPage: page, provider: AgentProvider(rawValue: segments[1]),
                          account: account, day: day, accountPage: accountPage)
        case ("settings", 2), ("settings", 3):
            guard let page = NotchiIslandSettings.Page(rawValue: segments[0]), let index = Int(segments[1]) else { return nil }
            let target = segments.count == 3 ? segments[2] : nil
            if let target, !Self.validIdentifier(target) { return nil }
            self = .settings(page, index: index, target: target)
        case ("slots", 1):
            guard let side = NotchiIslandSnapshot.Side(rawValue: segments[0]) else { return nil }
            self = .slots(side)
        case ("open-agent", 1):
            guard let id = UUID(uuidString: segments[0]) else { return nil }
            self = .openAgent(id)
        case ("open-pr", 1):
            guard let id = UUID(uuidString: segments[0]) else { return nil }
            self = .openPullRequest(id)
        default: return nil
        }
    }

    private static func validIdentifier(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
        }
    }
}

// Earlier macOS SDKs have the module, but ActivityAttributes is unavailable on macOS.
#if canImport(ActivityKit, _version: 313.3.7)
import ActivityKit

@available(macOS 27.3, *)
nonisolated struct NotchiActivityAttributes: ActivityAttributes {
    typealias ContentState = NotchiIslandSnapshot
    let supportsActions: Bool
    var fallbackActionToken: UUID? = nil

    func fittingContent(_ snapshot: ContentState) -> ContentState? {
        if fitsContentBudget(snapshot) { return snapshot }
        // Keep the chart, totals, and navigation when optional subtitles exceed the budget.
        guard var usage = snapshot.usage else { return nil }
        usage.omitBreakdownModels()
        var trimmed = snapshot
        trimmed.usage = usage
        return fitsContentBudget(trimmed) ? trimmed : nil
    }

    func fitsContentBudget(_ snapshot: ContentState) -> Bool {
        let encoder = JSONEncoder()
        guard let state = try? encoder.encode(snapshot), let attributes = try? encoder.encode(self) else { return false }
        return state.count + attributes.count <= 4096
    }
}
#endif
