import Foundation

@MainActor
private func islandModelName(_ model: String?) -> String? {
    model.map { String(CostStatFormatter.modelName($0).unicodeScalars.prefix(32)) }
}

extension NotchiIslandUsage.Cost {
    @MainActor
    init(report: DailyCostReport, day requestedDay: Int?, series: [String: Int]? = nil, seriesCount: Int = 3) {
        let entries = Array(report.entries.suffix(30))
        todayUSD = report.todayCostUSD
        todayTokens = report.todayTokens
        windowUSD = report.windowCostUSD
        windowTokens = report.windowTokens
        topModel = islandModelName(report.topModel)
        partial = entries.contains { $0.pricedFraction < 1 }
        firstDay = entries.first?.date
        let maxDayCost = entries.map(\.costUSD).max() ?? 0
        bars = entries.map { entry in
            var weights = [UInt8](repeating: 0, count: seriesCount)
            guard maxDayCost > 0 else { return weights }
            for segment in entry.segments {
                let index = series.flatMap { $0[segment.models.first ?? ""] } ?? segment.rank
                guard weights.indices.contains(index) else { continue }
                let height = UInt8(max(1, min(100, (segment.costUSD / maxDayCost * 100).rounded())))
                weights[index] = UInt8(min(100, Int(weights[index]) + Int(height)))
            }
            return weights
        }
        selectedDay = requestedDay.flatMap { id in
            guard let index = entries.firstIndex(where: { Self.dayID($0.date) == id }) else { return nil }
            let entry = entries[index]
            return .init(index: index, date: entry.date, costUSD: entry.costUSD, tokens: entry.totalTokens,
                         topModel: islandModelName(entry.topModel),
                         partial: entry.pricedFraction < 1)
        }
    }
}

extension ClaudeAccount {
    var nativeIslandID: String { ClaudeAccountStore.storageSuffix(for: key) }
}

extension SessionStore {
    static func islandClaudeAccount(
        in enabled: [ClaudeAccount], requestedID: String?, sessionAccountID: String?
    ) -> ClaudeAccount? {
        if enabled.count == 1 { return enabled.first }
        if requestedID == "all" { return nil }
        let preferred = requestedID ?? sessionAccountID
        return enabled.first(where: { $0.nativeIslandID == preferred }) ?? enabled.first
    }

    func islandClaudeAccount(for session: SessionData?) -> ClaudeAccount? {
        let accounts = ClaudeAccountStore.shared
        let enabled = accounts.accounts.filter(\.isNotchiEnabled)
        let sessionAccount = ClaudeUsageServices.shared.account(forSession: session, accounts: accounts)
        return Self.islandClaudeAccount(in: enabled, requestedID: nil, sessionAccountID: sessionAccount?.nativeIslandID)
    }

    func islandClaudeUsage(for session: SessionData?) -> ClaudeUsageService {
        guard let account = islandClaudeAccount(for: session) else { return ClaudeUsageService.shared }
        return ClaudeUsageServices.shared.service(for: ClaudeAccountStore.shared.usageAccount(for: account))
    }

    func islandUsage(
        for session: SessionData?,
        provider requestedProvider: AgentProvider?,
        account requestedAccount: String?,
        day: Int?,
        accountPage: Int = 0
    ) -> NotchiIslandUsage {
        let claude = CostHistoryStore.shared
        let codex = CostHistoryStore.sharedCodex
        let devin = CostHistoryStore.sharedDevin
        let accounts = ClaudeAccountStore.shared
        let enabledAccounts = accounts.accounts.filter(\.isNotchiEnabled)
        let claudeAccountCosts = enabledAccounts.compactMap { account in
            ClaudeCostStores.shared.store(for: account).map { (account: account, cost: $0) }
        }
        let claudeBuckets = enabledAccounts.isEmpty
            ? claude.buckets
            : DailyCostReport.merged(claudeAccountCosts.map { $0.cost.buckets })
        let sources: [(provider: CostProvider, buckets: DayModelBuckets)] = [
            (.claude, claudeBuckets), (.codex, codex.buckets), (.devin, devin.buckets),
        ]
        let codexUsage = CodexUsageService.shared
        let devinUsage = DevinUsageService.shared
        func usageService(_ account: ClaudeAccount) -> ClaudeUsageService {
            ClaudeUsageServices.shared.service(for: accounts.usageAccount(for: account))
        }
        let claudeUsage = islandClaudeUsage(for: session)
        let providersWithData = UsageDetailView.providersWithData(
            claudeHasData: !claudeBuckets.isEmpty || claudeUsage.hasUsageData || claudeUsage.currentExtraUsage != nil
                || enabledAccounts.contains { usageService($0).hasUsageData || usageService($0).currentExtraUsage != nil },
            codexHasData: !codex.buckets.isEmpty || codexUsage.hasUsageData || codexUsage.currentExtraCreditsUSD != nil,
            devinHasData: !devin.buckets.isEmpty || devinUsage.hasUsageData
        )
        let hasCombined = sources.count(where: { !$0.buckets.isEmpty }) > 1
        let preferred = requestedProvider ?? session?.provider ?? AppSettings.lastUsedAgentProvider
        let provider = requestedProvider ?? (hasCombined ? nil :
            (providersWithData.contains(preferred) ? preferred : providersWithData.first ?? preferred))
        // Claude's page also hosts first-time connection and credential recovery.
        let providers = AgentProvider.allCases.filter {
            $0 == .claude || $0 == provider || providersWithData.contains($0)
        }

        let calendar = claude.calendar
        let today = Date()
        let startOfToday = calendar.startOfDay(for: today)
        let windowStart = calendar.date(byAdding: .day, value: -(claude.windowDays - 1), to: startOfToday) ?? startOfToday
        var report: DailyCostReport?
        var scanning = false
        var selectedAccount: NotchiIslandUsage.Account?
        var periods: [NotchiIslandUsage.Period] = []
        var extra: ExtraUsageDisplay?
        var credits: Double?
        var noCap = false
        var stale = false
        var plan: String?
        var providerTotals: [NotchiIslandUsage.ProviderTotal]?
        var breakdown: NotchiIslandUsage.AccountBreakdown?
        var claudeConnection: NotchiIslandUsage.ClaudeConnection?
        var palette: [String]?
        var chartIndices: [String: Int]?
        let accountCostsWithData = claudeAccountCosts.filter { !$0.cost.buckets.isEmpty }
        let canSplitClaude = accountCostsWithData.count > 1
        let accountSeries = accountCostsWithData.map { ($0.account.nativeIslandID, $0.cost.buckets) }
        func splitClaudeAccounts(including other: [(key: String, buckets: DayModelBuckets)] = []) -> DailyCostReport {
            // Accounts sharing a color also share a chart color. Their totals are still listed separately.
            let colorKeys = accountCostsWithData.map { $0.account.color.rawValue }
            let colors = ClaudeAccountColor.allCases.map(\.rawValue).filter { colorKeys.contains($0) } + other.map(\.key)
            palette = colors
            chartIndices = Dictionary(
                zip(accountSeries.map(\.0) + other.map(\.key), colorKeys + other.map(\.key)).compactMap { key, color in
                    colors.firstIndex(of: color).map { (key, $0) }
                },
                uniquingKeysWith: { first, _ in first }
            )
            let pageSize = 3
            let count = max(1, (accountCostsWithData.count + pageSize - 1) / pageSize)
            let page = min(max(0, accountPage), count - 1)
            let totals: [NotchiIslandUsage.AccountBreakdown.Total] =
                accountCostsWithData.dropFirst(page * pageSize).prefix(pageSize).map { item in
                    let report = DailyCostReport.make(provider: .claude, buckets: item.cost.buckets,
                                                      windowStart: windowStart, today: today, calendar: calendar)
                    return .init(id: item.account.nativeIslandID, title: String(item.account.name.unicodeScalars.prefix(28)),
                                 tint: item.account.color.rawValue, costUSD: report.windowCostUSD,
                                 tokens: report.windowTokens, topModel: islandModelName(report.topModel))
                }
            breakdown = .init(page: page, pageCount: count, totals: totals)
            return DailyCostReport.combined(accountSeries + other, provider: .claude, windowStart: windowStart,
                                            today: today, calendar: calendar)
        }

        switch provider {
        case .claude:
            let accountIDs = ["all"] + enabledAccounts.map(\.nativeIslandID)
            let account = Self.islandClaudeAccount(
                in: enabledAccounts, requestedID: requestedAccount,
                sessionAccountID: ClaudeUsageServices.shared.account(forSession: session)?.nativeIslandID
            )
            if enabledAccounts.count > 1 {
                let index = accountIDs.firstIndex(of: account?.nativeIslandID ?? "all") ?? 0
                selectedAccount = .init(
                    id: accountIDs[index], title: account.map { String($0.name.unicodeScalars.prefix(24)) } ?? String(localized: "All accounts"),
                    previous: accountIDs[(index + accountIDs.count - 1) % accountIDs.count],
                    next: accountIDs[(index + 1) % accountIDs.count]
                )
            }
            if let account {
                if let cost = ClaudeCostStores.shared.store(for: account) {
                    report = cost.buckets.isEmpty ? nil : cost.report
                    scanning = cost.isScanning
                }
            } else {
                if canSplitClaude {
                    report = splitClaudeAccounts()
                } else if !claudeBuckets.isEmpty {
                    report = DailyCostReport.make(provider: .claude, buckets: claudeBuckets, windowStart: windowStart,
                                                  today: today, calendar: calendar)
                }
                scanning = enabledAccounts.isEmpty ? claude.isScanning : claudeAccountCosts.contains { $0.cost.isScanning }
            }
            // An account's quota is never presented as a combined total.
            if let usage = account.map(usageService) ?? (enabledAccounts.isEmpty ? claudeUsage : nil) {
                periods = [
                    islandPeriod("session", String(localized: "Session"), usage.currentUsage, stale: usage.isUsageStale),
                    islandPeriod("weekly", String(localized: "Weekly"), usage.currentWeeklyUsage, stale: usage.isWeeklyUsageHeldOver),
                    islandPeriod("model", usage.currentModelUsageName ?? String(localized: "Model"),
                                 usage.currentModelUsage, stale: usage.isWeeklyUsageHeldOver),
                ].compactMap { $0 }
                extra = UsageMetrics.extraUsageDisplay(usage.currentExtraUsage)
                claudeConnection = Self.islandClaudeConnection(usage, accountID: account?.nativeIslandID)
            }
        case .codex:
            report = codex.buckets.isEmpty ? nil : codex.report
            scanning = codex.isScanning
            stale = codexUsage.isUsageStale
            periods = [
                islandPeriod("session", String(localized: "Session"), codexUsage.currentUsage, stale: stale),
                islandPeriod("weekly", String(localized: "Weekly"), codexUsage.currentWeeklyUsage, stale: stale),
                islandPeriod("reviews", String(localized: "Reviews"), codexUsage.currentReviewsUsage, stale: stale),
            ].compactMap { $0 }
            noCap = codexUsage.hasUnlimitedCredits
            if !noCap { credits = codexUsage.currentExtraCreditsUSD }
        case .devin:
            report = devin.buckets.isEmpty ? nil : devin.report
            scanning = devin.isScanning
            stale = devinUsage.isUsageStale
            periods = [
                islandPeriod("session", String(localized: "Daily"), devinUsage.currentUsage, stale: stale),
                islandPeriod("weekly", String(localized: "Weekly"), devinUsage.currentWeeklyUsage, stale: stale),
            ].compactMap { $0 }
            noCap = devinUsage.hasNoQuota
            plan = devinUsage.planName.map { String($0.unicodeScalars.prefix(24)) }
        case nil:
            if canSplitClaude && requestedAccount == NotchiIslandUsage.splitClaudeAccountsID {
                let other = sources.filter { $0.provider != .claude }.map { ($0.provider.rawValue, $0.buckets) }
                report = splitClaudeAccounts(including: other)
            } else {
                chartIndices = Dictionary(uniqueKeysWithValues: CostProvider.allCases.enumerated().map { ($0.element.rawValue, $0.offset) })
                report = DailyCostReport.combinedAcrossProviders(sources, windowStart: windowStart, today: today, calendar: calendar)
            }
            scanning = claude.isScanning || codex.isScanning || devin.isScanning
                || claudeAccountCosts.contains { $0.cost.isScanning }
            providerTotals = sources.compactMap { source in
                guard !source.buckets.isEmpty, let provider = AgentProvider(rawValue: source.provider.rawValue) else { return nil }
                let entries = DailyCostReport.make(provider: source.provider, buckets: source.buckets,
                                                   windowStart: windowStart, today: today, calendar: calendar)
                return .init(id: provider, costUSD: entries.windowCostUSD, tokens: entries.windowTokens,
                             topModel: islandModelName(entries.topModel))
            }
        }
        return .init(
            provider: provider, providers: providers, hasCombined: hasCombined, account: selectedAccount,
            cost: report.map { .init(report: $0, day: day, series: chartIndices, seriesCount: palette?.count ?? 3) },
            isScanning: scanning, periods: periods,
            extraUsedUSD: extra?.usedUSD, extraLimitUSD: extra?.monthlyLimitUSD, extraRemainingUSD: credits,
            noSpendingCap: noCap, stalePlan: stale, planName: plan, providerTotals: providerTotals, chartPalette: palette,
            canSplitClaudeAccounts: provider == nil && canSplitClaude ? true : nil, accountBreakdown: breakdown,
            claudeConnection: claudeConnection
        )
    }

    static func islandClaudeConnection(
        _ service: ClaudeUsageService, accountID: String?
    ) -> NotchiIslandUsage.ClaudeConnection? {
        if service.isLoading { return .init(message: String(localized: "Connecting...")) }
        let message = (service.error ?? service.statusMessage).map { String($0.unicodeScalars.prefix(72)) }
        switch service.recoveryAction {
        case .none:
            if !service.isConnected, !service.hasUsageData, message == nil, !service.isUsageStale {
                return .init(message: String(localized: "Claude usage not connected"),
                             actionTitle: String(localized: "Connect"),
                             action: .init(setting: .connectUsage, value: "", target: accountID))
            }
            return message.map { .init(message: $0) }
        case .waitForClaudeCode:
            return message.map { .init(message: $0) }
        case .retry:
            return .init(message: message, actionTitle: String(localized: "Retry"),
                         action: .init(setting: .retryUsage, value: "", target: accountID))
        case .reconnect:
            return .init(message: message, actionTitle: String(localized: "Reconnect"),
                         action: .init(setting: .connectUsage, value: "", target: accountID))
        }
    }

    func islandPeriod(_ id: String, _ title: String, _ quota: QuotaPeriod?, stale: Bool) -> NotchiIslandUsage.Period? {
        guard let quota, quota.utilization.isFinite else { return nil }
        return .init(id: id, title: String(title.unicodeScalars.prefix(24)),
                     percent: Int(min(100, max(0, quota.utilization)).rounded()), reset: quota.resetDate, stale: stale)
    }
}
