import Foundation

nonisolated struct NotchiIslandUsage: Codable, Hashable, Sendable {
    static let splitClaudeAccountsID = "claude-accounts"

    struct Cost: Codable, Hashable, Sendable {
        let todayUSD: Double
        let todayTokens: Int
        let windowUSD: Double
        let windowTokens: Int
        let topModel: String?
        let partial: Bool
        let firstDay: Date?
        // One short array per day; values are visual weights relative to the largest day.
        let bars: [[UInt8]]
        let selectedDay: Day?

        static func dayID(_ date: Date) -> Int {
            Int(date.timeIntervalSince1970)
        }

        func dayID(at index: Int, calendar: Calendar = .autoupdatingCurrent) -> Int? {
            guard bars.indices.contains(index), let firstDay,
                  let date = calendar.date(byAdding: .day, value: index, to: firstDay) else { return nil }
            return Self.dayID(date)
        }
    }

    struct Day: Codable, Hashable, Sendable {
        let index: Int
        let date: Date
        let costUSD: Double
        let tokens: Int
        let topModel: String?
        let partial: Bool
    }

    struct Period: Codable, Hashable, Sendable, Identifiable {
        let id: String
        let title: String
        let percent: Int
        let reset: Date?
        let stale: Bool
    }

    struct Account: Codable, Hashable, Sendable {
        let id: String
        let title: String
        let previous: String
        let next: String
    }

    struct ClaudeConnection: Codable, Hashable, Sendable {
        let message: String?
        var actionTitle: String? = nil
        var action: NotchiIslandSettings.Change? = nil
    }

    struct ProviderTotal: Codable, Hashable, Sendable, Identifiable {
        let id: AgentProvider
        let costUSD: Double
        let tokens: Int
        var topModel: String? = nil
    }

    struct AccountBreakdown: Codable, Hashable, Sendable {
        struct Total: Codable, Hashable, Sendable, Identifiable {
            let id: String
            let title: String
            let tint: String
            let costUSD: Double
            let tokens: Int
            var topModel: String? = nil
        }

        let page: Int
        let pageCount: Int
        var totals: [Total]
    }

    let provider: AgentProvider?
    let providers: [AgentProvider]
    let hasCombined: Bool
    let account: Account?
    let cost: Cost?
    let isScanning: Bool
    let periods: [Period]
    let extraUsedUSD: Double?
    let extraLimitUSD: Double?
    let extraRemainingUSD: Double?
    let noSpendingCap: Bool
    let stalePlan: Bool
    let planName: String?
    var providerTotals: [ProviderTotal]? = nil
    var chartPalette: [String]? = nil
    var canSplitClaudeAccounts: Bool? = nil
    var accountBreakdown: AccountBreakdown? = nil
    var claudeConnection: ClaudeConnection? = nil

    var routeAccount: String? {
        provider == nil && accountBreakdown != nil ? Self.splitClaudeAccountsID : account?.id
    }

    var extraPercent: Int? {
        guard let extraUsedUSD, let extraLimitUSD, extraLimitUSD > 0 else { return nil }
        let fraction = min(1, max(0, extraUsedUSD / extraLimitUSD))
        return Int((fraction * 100).rounded())
    }

    mutating func omitBreakdownModels() {
        providerTotals = providerTotals?.map {
            var total = $0
            total.topModel = nil
            return total
        }
        if var breakdown = accountBreakdown {
            for index in breakdown.totals.indices {
                breakdown.totals[index].topModel = nil
            }
            accountBreakdown = breakdown
        }
    }
}
