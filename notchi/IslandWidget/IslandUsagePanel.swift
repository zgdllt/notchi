#if canImport(ActivityKit, _version: 313.3.7)
import SwiftUI

@available(macOS 27.3, *)
struct IslandUsagePanel: View {
    let usage: NotchiIslandUsage
    let interactive: Bool
    let sessionPage: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if usage.providers.count > 1 || usage.hasCombined {
                HStack(spacing: 3) {
                    ForEach(usage.providers, id: \.self) { provider in
                        tab(provider.displayName, provider: provider)
                    }
                    if usage.hasCombined { tab(String(localized: "All"), provider: nil) }
                }
                .frame(maxWidth: .infinity)
            } else if let provider = usage.provider {
                Text(provider.displayName).font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            if let account = usage.account {
                HStack(spacing: 3) {
                    accountButton(account.previous, symbol: "chevron.left", label: "Previous Account")
                    Text(account.title).lineLimit(1).font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                    accountButton(account.next, symbol: "chevron.right", label: "Next Account")
                }
            }

            if let cost = usage.cost {
                costSummary(cost)
                chart(cost)
                if cost.partial {
                    Text("Some models lack pricing, so cost is partial")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(.orange)
                        .lineLimit(2)
                }
            } else if usage.isScanning {
                Text("Scanning usage…").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34)
            } else if usage.periods.isEmpty && !usage.noSpendingCap && usage.extraRemainingUSD == nil
                        && usage.extraUsedUSD == nil && usage.claudeConnection == nil {
                Text("No usage data").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }

            ForEach(usage.periods) { period in IslandQuotaBar(period: period) }
            extraUsage
            if let status = usage.claudeConnection {
                claudeConnection(status)
            }
            if let totals = usage.providerTotals {
                ForEach(totals) { total in
                    if total.id == .claude, usage.canSplitClaudeAccounts == true {
                        let split = usage.accountBreakdown != nil
                        IslandLink(route: .usage(fromPage: sessionPage, account: split ? nil : NotchiIslandUsage.splitClaudeAccountsID,
                                                 day: selectedDayID), interactive: interactive) {
                            totalRow(total.id.displayName, color: seriesColor(total.id), cost: total.costUSD, count: total.tokens,
                                     topModel: total.topModel,
                                     disclosure: split ? "chevron.down" : "chevron.right")
                        }
                        .accessibilityHint(split ? "Hide Claude accounts" : "Show Claude accounts")
                    } else {
                        IslandLink(route: .usage(fromPage: sessionPage, provider: total.id), interactive: interactive) {
                            totalRow(total.id.displayName, color: seriesColor(total.id), cost: total.costUSD,
                                     count: total.tokens, topModel: total.topModel)
                        }
                    }
                    if total.id == .claude, let accounts = usage.accountBreakdown { accountBreakdown(accounts) }
                }
            } else if let accounts = usage.accountBreakdown {
                accountBreakdown(accounts)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func claudeConnection(_ status: NotchiIslandUsage.ClaudeConnection) -> some View {
        HStack(spacing: 5) {
            if let message = status.message {
                Text(message).foregroundStyle(.secondary).lineLimit(2)
            }
            if let action = status.action, let title = status.actionTitle {
                Spacer(minLength: 2)
                IslandSettingControl(change: action, interactive: interactive) {
                    Label(title, systemImage: "arrow.clockwise")
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .frame(minHeight: 22)
                        .contentShape(Rectangle())
                }
            }
        }
        .font(.system(size: 10, weight: .medium))
    }

    private func accountBreakdown(_ accounts: NotchiIslandUsage.AccountBreakdown) -> some View {
        VStack(spacing: 2) {
            ForEach(accounts.totals) { total in
                IslandLink(route: .usage(fromPage: sessionPage, provider: .claude, account: total.id),
                           interactive: interactive) {
                    totalRow(total.title, color: islandAccountTint(total.tint), cost: total.costUSD,
                             count: total.tokens, topModel: total.topModel)
                }
            }
            if accounts.pageCount > 1 {
                HStack(spacing: 2) {
                    Spacer()
                    accountPageButton(accounts.page - 1, count: accounts.pageCount, symbol: "chevron.left", label: "Previous Accounts")
                    Text("\(accounts.page + 1)/\(accounts.pageCount)").monospacedDigit().foregroundStyle(.secondary)
                    accountPageButton(accounts.page + 1, count: accounts.pageCount, symbol: "chevron.right", label: "Next Accounts")
                }
                .font(.system(size: 10))
            }
        }
        .padding(.leading, 9)
    }

    @ViewBuilder
    private func accountPageButton(_ page: Int, count: Int, symbol: String, label: LocalizedStringResource) -> some View {
        let icon = Image(systemName: symbol).frame(width: 24, height: 18).contentShape(Rectangle())
        if (0..<count).contains(page) {
            IslandLink(route: usageRoute(day: selectedDayID, accountPage: page), interactive: interactive) {
                icon.accessibilityLabel(Text(label))
            }
        } else {
            icon.foregroundStyle(.tertiary).accessibilityHidden(true)
        }
    }

    private func totalRow(
        _ title: String, color: Color, cost: Double, count: Int, topModel: String?, disclosure: String? = nil
    ) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Text(title)
                    if let disclosure {
                        Image(systemName: disclosure).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                if let topModel {
                    Text(topModel).font(.system(size: 9)).foregroundStyle(.secondary)
                        .accessibilityLabel("Top model: \(topModel)")
                }
            }
            Spacer(minLength: 2)
            HStack(spacing: 5) {
                Text(tokens(count)).foregroundStyle(.secondary)
                Text(usd(cost)).fontWeight(.semibold)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .font(.system(size: 10))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .frame(minHeight: 18).contentShape(Rectangle())
    }

    private func tab(_ title: String, provider: AgentProvider?) -> some View {
        IslandLink(route: .usage(fromPage: sessionPage, provider: provider), interactive: interactive) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(usage.provider == provider ? .white : .secondary)
                .frame(maxWidth: .infinity, minHeight: 21)
                .background(usage.provider == provider ? .white.opacity(0.12) : .clear, in: .rect(cornerRadius: 5))
                .contentShape(Rectangle())
                .accessibilityAddTraits(usage.provider == provider ? .isSelected : [])
        }
    }

    private func accountButton(_ id: String, symbol: String, label: LocalizedStringResource) -> some View {
        IslandLink(route: .usage(fromPage: sessionPage, provider: .claude, account: id), interactive: interactive) {
            Image(systemName: symbol).frame(width: 24, height: 20).contentShape(Rectangle())
                .accessibilityLabel(Text(label))
        }
    }

    private func costSummary(_ cost: NotchiIslandUsage.Cost) -> some View {
        let selected = cost.selectedDay
        return Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 4) {
            GridRow {
                stat(selected.map { $0.date.formatted(.dateTime.month(.abbreviated).day()) } ?? String(localized: "Today"),
                     value: usd(selected?.costUSD ?? cost.todayUSD))
                stat(selected == nil ? String(localized: "Today's toks") : String(localized: "Tokens"),
                     value: tokens(selected?.tokens ?? cost.todayTokens))
                stat(String(localized: "Top model"), value: (selected == nil ? cost.topModel : selected?.topModel) ?? "\u{2013}")
            }
            GridRow {
                stat(String(localized: "30d"), value: usd(cost.windowUSD))
                stat(String(localized: "30d toks"), value: tokens(cost.windowTokens))
                if let selected {
                    IslandLink(route: usageRoute(day: nil), interactive: interactive) {
                        Image(systemName: "arrow.counterclockwise")
                            .frame(minWidth: 27, minHeight: 23).contentShape(Rectangle())
                            .accessibilityLabel("Today")
                            .accessibilityHint(Text(selected.date, style: .date))
                    }
                } else {
                    Color.clear.frame(height: 1).accessibilityHidden(true)
                }
            }
        }
        .monospacedDigit()
    }

    private func stat(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .semibold))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var selectedDayID: Int? {
        usage.cost?.selectedDay.map { NotchiIslandUsage.Cost.dayID($0.date) }
    }

    private func usageRoute(day: Int?, accountPage: Int? = nil) -> NotchiIslandRoute {
        .usage(fromPage: sessionPage, provider: usage.provider, account: usage.routeAccount, day: day,
               accountPage: accountPage ?? usage.accountBreakdown?.page ?? 0)
    }

    private func chart(_ cost: NotchiIslandUsage.Cost) -> some View {
        let baseline = 43.0
        let colors = chartColors
        return VStack(spacing: 2) {
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(Array(cost.bars.enumerated()), id: \.offset) { index, weights in
                    if let day = cost.dayID(at: index) {
                        IslandLink(route: usageRoute(day: day), interactive: interactive) {
                            VStack(spacing: 0) {
                                let denominator = max(100, weights.reduce(0) { $0 + Int($1) })
                                ForEach(Array(weights.enumerated().reversed()), id: \.offset) { rank, weight in
                                    if colors.indices.contains(rank), weight > 0 {
                                        RoundedRectangle(cornerRadius: 1)
                                            .fill(colors[rank])
                                            .frame(height: baseline * Double(weight) / Double(denominator))
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .opacity(cost.selectedDay.map { $0.index == index ? 1 : 0.48 } ?? 1)
                            .overlay(alignment: .bottom) {
                                if cost.selectedDay?.index == index {
                                    Rectangle().fill(.white).frame(height: 1)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(Date(timeIntervalSince1970: Double(day)), format: .dateTime.month(.abbreviated).day()))
                        .accessibilityAddTraits(cost.selectedDay?.index == index ? .isSelected : [])
                    }
                }
            }
            .frame(height: baseline)
            HStack {
                if let first = cost.firstDay {
                    Text(first, format: .dateTime.month(.abbreviated).day()).foregroundStyle(.secondary)
                }
                Spacer()
                let index = cost.selectedDay?.index ?? cost.bars.count - 1
                dayButton(index - 1, count: cost.bars.count, symbol: "chevron.left", label: "Previous Day")
                dayButton(index + 1, count: cost.bars.count, symbol: "chevron.right", label: "Next Day")
            }
            .font(.system(size: 10))
        }
    }

    @ViewBuilder
    private func dayButton(_ index: Int, count: Int, symbol: String, label: LocalizedStringResource) -> some View {
        if (0..<count).contains(index), let day = usage.cost?.dayID(at: index) {
            IslandLink(route: usageRoute(day: day), interactive: interactive) {
                Image(systemName: symbol).frame(width: 24, height: 18).contentShape(Rectangle())
                    .accessibilityLabel(Text(label))
            }
        } else {
            Image(systemName: symbol).frame(width: 24, height: 18)
                .foregroundStyle(.tertiary).accessibilityHidden(true)
        }
    }

    private var chartColors: [Color] {
        if let palette = usage.chartPalette {
            return palette.map { key in
                if let provider = AgentProvider(rawValue: key) { return seriesColor(provider) }
                return islandAccountTint(key)
            }
        }
        return switch usage.provider {
        case .claude: TerminalColors.claudeChartShades
        case .codex: TerminalColors.codexChartShades
        case .devin: TerminalColors.devinChartShades
        case nil: AgentProvider.allCases.map(seriesColor)
        }
    }

    private func seriesColor(_ provider: AgentProvider) -> Color {
        switch provider {
        case .claude: TerminalColors.claudeOrange
        case .codex: TerminalColors.codexAccent
        case .devin: TerminalColors.devinAccent
        }
    }

    @ViewBuilder
    private var extraUsage: some View {
        if let remaining = usage.extraRemainingUSD {
            HStack {
                Text("Extra usage")
                Spacer(minLength: 4)
                Text("\(usd(remaining)) remaining").foregroundStyle(.secondary)
            }
            .font(.system(size: 10))
        } else if let used = usage.extraUsedUSD, let limit = usage.extraLimitUSD, let percent = usage.extraPercent {
            IslandQuotaBar(
                period: .init(id: "extra", title: String(localized: "Extra usage"), percent: percent, reset: nil, stale: false),
                detail: Text("\(usd(used)) / \(usd(limit))")
            )
        } else if usage.noSpendingCap {
            HStack(spacing: 5) {
                Label("No spending cap", systemImage: "infinity")
                if let plan = usage.planName { Text(plan).foregroundStyle(.secondary).lineLimit(1) }
                if usage.stalePlan { Text("stale data").foregroundStyle(.orange) }
            }
            .font(.system(size: 10))
        }
    }

    private func usd(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    private func tokens(_ value: Int) -> String { value.formatted(.number.notation(.compactName)) }
}

@available(macOS 27.3, *)
struct IslandQuotaBar: View {
    let period: NotchiIslandUsage.Period
    var detail: Text? = nil

    var body: some View {
        let tint = TerminalColors.usageColor(forPercentUsed: period.percent)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(period.title).fontWeight(.semibold).lineLimit(1)
                if let detail {
                    detail.foregroundStyle(.secondary).lineLimit(1)
                } else if let reset = period.reset, reset > .now {
                    (Text("Resets in ") + Text(reset, style: .relative))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                if period.stale {
                    Image(systemName: "clock").foregroundStyle(.orange).accessibilityLabel("Stale")
                }
                Text("\(Double(period.percent) / 100, format: .percent)")
                    .monospacedDigit().foregroundStyle(tint)
            }
            .font(.system(size: 10))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.13))
                    Capsule().fill(tint).frame(width: geometry.size.width * Double(period.percent) / 100)
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}
#endif
