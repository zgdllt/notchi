import SwiftUI
import WidgetKit

@main
struct NotchiIslandWidgets: WidgetBundle {
    var body: some Widget {
        #if canImport(ActivityKit, _version: 313.3.7)
        if #available(macOS 27.3, *) {
            NotchiIslandWidget()
        }
        #endif
    }
}

#if canImport(ActivityKit, _version: 313.3.7)
import ActivityKit
import AppIntents

private struct IslandActivityIDKey: EnvironmentKey {
    static let defaultValue = ""
}

private struct IslandFallbackActionTokenKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var islandActivityID: String {
        get { self[IslandActivityIDKey.self] }
        set { self[IslandActivityIDKey.self] = newValue }
    }

    var islandFallbackActionToken: UUID? {
        get { self[IslandFallbackActionTokenKey.self] }
        set { self[IslandFallbackActionTokenKey.self] = newValue }
    }
}

@available(macOS 27.3, *)
private struct NotchiIslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NotchiActivityAttributes.self) { context in
            HStack(spacing: 8) {
                Text("Notchi").fontWeight(.semibold)
                Spacer(minLength: 0)
                CompactSlotView(slot: context.state.minimal, fallback: context.state.compactFallback)
            }
            .padding()
            .foregroundStyle(.white)
            .activityBackgroundTint(.black)
            .widgetURL(context.state.compactRoute.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if let leading = context.state.leading {
                        expandedSlot(leading, interactive: context.attributes.supportsActions)
                            .environment(\.islandActivityID, context.activityID)
                    } else {
                        Text("Notchi").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let trailing = context.state.trailing {
                        expandedSlot(trailing, interactive: context.attributes.supportsActions)
                            .environment(\.islandActivityID, context.activityID)
                    } else if context.state.pendingCount > 0 {
                        Label("\(context.state.pendingCount)", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.yellow)
                            .accessibilityLabel("\(context.state.pendingCount) sessions need attention")
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandPanel(state: context.state, interactive: context.attributes.supportsActions)
                        .environment(\.islandActivityID, context.activityID)
                        .environment(\.islandFallbackActionToken, context.attributes.fallbackActionToken)
                }
            } compactLeading: {
                CompactSlotView(slot: context.state.leading)
            } compactTrailing: {
                CompactSlotView(slot: context.state.trailing, fallback: context.state.compactFallback)
            } minimal: {
                CompactSlotView(slot: context.state.minimal, fallback: context.state.compactFallback)
            }
            .contentMargins(.horizontal, 16, for: .expanded)
            .widgetURL(context.state.compactRoute.url)
        }
    }

    private func expandedSlot(_ slot: NotchiIslandSnapshot.CompactSlot, interactive: Bool) -> some View {
        IslandLink(route: slot.route, interactive: interactive) {
            CompactSlotView(slot: slot)
        }
    }
}

@available(macOS 27.3, *)
private struct CompactSlotView: View {
    let slot: NotchiIslandSnapshot.CompactSlot?
    var fallback: String? = nil

    @ViewBuilder
    var body: some View {
        if let slot {
            Group {
                switch slot {
                case .mascot(_, let provider, let phase, let sprite):
                    NotchiIslandMascot(mascot: sprite, size: 28)
                        .accessibilityRepresentation {
                            Text("\(provider), \(String(localized: phase.title))")
                        }
                case .ring(let provider, let percent, let stale, _):
                    UsageRingView(content: percent.map(UsageRingView.Content.percentage) ?? .unlimited, isStale: stale)
                        .accessibilityRepresentation {
                            if let percent {
                                Text("\(provider.displayName), \(Double(percent) / 100, format: .percent) used")
                            } else {
                                Text("\(provider.displayName), No spending cap")
                            }
                        }
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        } else if let fallback {
            Image(systemName: fallback)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .accessibilityLabel("Notchi")
        }
    }
}

@available(macOS 27.3, *)
struct IslandLink<Label: View>: View {
    @Environment(\.islandActivityID) private var activityID
    let route: NotchiIslandRoute
    let interactive: Bool
    @ViewBuilder var label: () -> Label

    var body: some View {
        if interactive {
            Button(intent: NotchiIslandNavigationIntent(route, activityID: activityID), label: label)
                .buttonStyle(.plain)
        } else {
            Link(destination: route.url, label: label)
                .buttonStyle(.plain)
        }
    }
}

@available(macOS 27.3, *)
struct IslandSettingControl<Label: View>: View {
    @Environment(\.islandActivityID) private var activityID
    @Environment(\.islandFallbackActionToken) private var fallbackToken
    let change: NotchiIslandSettings.Change
    let interactive: Bool
    @ViewBuilder var label: () -> Label

    var body: some View {
        if interactive {
            Button(intent: NotchiIslandSettingIntent(change, activityID: activityID), label: label)
                .buttonStyle(.plain)
        } else if let fallbackToken {
            Link(destination: NotchiIslandActionLink(token: fallbackToken, change: change).url, label: label)
                .buttonStyle(.plain)
        }
    }
}

@available(macOS 27.3, *)
private struct IslandPanel: View {
    typealias Snapshot = NotchiIslandSnapshot
    let state: Snapshot
    let interactive: Bool
    private var contentScale: CGFloat { state.largeContent == true ? 1.25 : 1 }

    var body: some View {
        VStack(spacing: 5) {
            if let settings = state.settings {
                IslandSettingsPanel(settings: settings, interactive: interactive, sessionPage: state.page, hasContent: state.canPresent)
            } else if let appearance = state.appearance {
                appearancePanel(appearance)
            } else if let usage = state.usage {
                IslandUsagePanel(usage: usage, interactive: interactive, sessionPage: state.page)
                toolbar {
                    if state.usageReturnsToSettings == true {
                        navigation(.settings()) { toolIcon("chevron.left", label: "Settings") }
                    } else if state.sessionCount > 0 {
                        navigation(.sessions(page: state.page)) { toolIcon("chevron.left", label: "Sessions") }
                    } else if !state.canPresent {
                        navigation(.close) { toolIcon("xmark", label: "Close Island") }
                    }
                    Spacer()
                    if state.usageReturnsToSettings != true { settingsLink }
                }
            } else if let quotas = state.quotas {
                quotaTable(quotas)
                toolbar {
                    if state.sessionCount > 0 {
                        navigation(.sessions(page: state.page)) {
                            toolIcon("list.bullet", label: "Sessions")
                        }
                    }
                    Spacer()
                    settingsLink
                }
            } else if let session = state.detail {
                detail(session)
            } else {
                overview
            }
        }
        .frame(idealWidth: 300 * contentScale, maxWidth: 300 * contentScale)
        .foregroundStyle(.white)
        .font(.system(size: 12))
    }

    private var overview: some View {
        VStack(spacing: 5) {
            if let scene = state.scene {
                islandScene(scene)
            }
            if state.sceneOnly != true {
                sessionList
            }

            if let quota = state.mainUsage {
                navigation(.usage(fromPage: state.page, provider: state.usageProvider)) {
                    IslandQuotaBar(period: quota)
                }
            }

            toolbar {
                if !state.canPresent {
                    navigation(.close) { toolIcon("xmark", label: "Close Island") }
                }
                if state.scene != nil {
                    let hidden = state.sceneOnly == true
                    navigation(.showActivity(hidden)) {
                        toolIcon(hidden ? "chevron.down" : "chevron.up", label: hidden ? "Show activity" : "Hide activity")
                    }
                }
                if state.sceneOnly != true, state.pageCount > 1 {
                    pageButton(offset: -1, symbol: "chevron.left", label: "Previous Sessions")
                    Text("\(state.page + 1)/\(state.pageCount)")
                        .monospacedDigit()
                        .accessibilityLabel("Page \(state.page + 1) of \(state.pageCount)")
                    pageButton(offset: 1, symbol: "chevron.right", label: "Next Sessions")
                } else if state.sceneOnly != true, state.sessionCount == 1, let session = state.sessions.first {
                    navigation(.session(session.id, fromPage: state.page)) {
                        toolIcon("list.bullet.rectangle", label: "Session Details")
                    }
                    openSession(session)
                }
                Spacer(minLength: 2)
                if state.showsUsageLink != false {
                    navigation(.usage(fromPage: state.page)) {
                        toolIcon("chart.bar.xaxis", label: "Usage")
                    }
                }
                settingsLink
            }
        }
    }

    @ViewBuilder
    private var sessionList: some View {
        if state.sessions.isEmpty {
            Text("No active sessions")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(height: 55)
        } else if state.sessionCount == 1, let session = state.sessions.first {
            sessionHeader(session)
            activityPreview(for: session)
        } else {
            VStack(spacing: 0) {
                ForEach(state.sessions) { session in
                    navigation(.session(session.id, fromPage: state.page)) {
                        sessionRow(session)
                    }
                }
            }
        }
    }

    private func sessionRow(_ session: Snapshot.Session) -> some View {
        HStack(spacing: 6) {
            NotchiIslandMascot(mascot: session.sprite, size: 23)
            VStack(alignment: .leading, spacing: 1) {
                sessionName(session, size: 12)
                if let subtitle = session.topic ?? sessionProjectSubtitle(session) {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .privacySensitive()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(session.phase.shortTitle)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(session.phase.tint)
                .minimumScaleFactor(0.85)
                .accessibilityLabel(Text(session.phase.title))
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .lineLimit(1)
        .frame(minHeight: 24)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(session.provider))
    }

    private func islandScene(_ scene: Snapshot.Scene) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                sceneBackground(scene.terrain, size: geometry.size)

                ForEach(scene.characters) { character in
                    let size: CGFloat = (scene.characters.count > 4 ? 36 : 48) * contentScale
                    let title = state.sessions.first(where: { $0.id == character.id })?.title
                    navigation(.session(character.id, fromPage: state.page)) {
                        NotchiIslandMascot(mascot: character.sprite, size: size)
                            .contentShape(Rectangle())
                    }
                    .position(x: size / 2 + (geometry.size.width - size) * CGFloat(character.x) / 100,
                              y: geometry.size.height - size / 2 + CGFloat(character.depth) / 2 - 5)
                    .accessibilityLabel(title ?? String(localized: "Session"))
                    .privacySensitive()
                }

                if state.sessionCount > scene.characters.count {
                    Text("+\(state.sessionCount - scene.characters.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.65), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(.rect(cornerRadius: 7))
        }
        .frame(height: (state.sceneOnly == true ? 91 : 67) * contentScale)
    }

    private func sceneBackground(_ asset: String, size: CGSize) -> some View {
        ZStack {
            if asset == "GrassIsland" {
                Image(asset).resizable().interpolation(.none).scaledToFill()
                    .frame(width: size.width, height: size.height).clipped()
            } else {
                Rectangle().fill(ImagePaint(image: Image(asset).interpolation(.none), scale: 2))
            }
            if asset == "IslandGround" {
                let craterSize = min(size.width * 0.23, size.height * 0.5)
                ForEach(0..<2) { index in
                    Image("IslandCrater").resizable().interpolation(.none)
                        .frame(width: craterSize, height: craterSize)
                        .position(x: size.width * (index == 0 ? 0.25 : 0.75),
                                  y: size.height * (index == 0 ? 0.4 : 0.65))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func detail(_ session: Snapshot.Session) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sessionHeader(session)
            if let feed = state.activity {
                activityFeed(feed, session: session)
            } else {
                activityPreview(for: session)
            }
            toolbar {
                if state.activity != nil {
                    navigation(.session(session.id, fromPage: state.page)) {
                        toolIcon("chevron.left", label: "Session Details")
                    }
                } else {
                    navigation(.sessions(page: state.page)) {
                        toolIcon("chevron.left", label: "Sessions")
                    }
                }
                Spacer(minLength: 0)
                if state.activity == nil {
                    navigation(.session(session.id, fromPage: state.page, activityPage: 0)) {
                        toolIcon("list.bullet.rectangle", label: "Activity")
                    }
                }
                openSession(session)
                IslandSettingControl(change: .init(setting: .dismissSession, value: "", target: session.id.uuidString),
                                     interactive: interactive) {
                    toolIcon("xmark.circle", label: "Remove Session")
                }
                settingsLink
            }
        }
    }

    private func sessionHeader(_ session: Snapshot.Session) -> some View {
        HStack(spacing: 9) {
            if state.scene == nil { NotchiIslandMascot(mascot: session.sprite, size: 43) }
            VStack(alignment: .leading, spacing: 3) {
                sessionName(session, size: 15)
                Text(session.phase.title)
                    .foregroundStyle(session.phase.tint)
                    .fontWeight(.medium)
                HStack(spacing: 5) {
                    Text(session.provider)
                    if let project = sessionProjectSubtitle(session) {
                        Text(project).privacySensitive()
                        Text(verbatim: "\u{00B7}").accessibilityHidden(true)
                    }
                    Text(session.startedAt, style: .timer)
                        .monospacedDigit().fixedSize()
                }
                .foregroundStyle(.secondary)
                if let mode = session.mode {
                    Label(mode, systemImage: "lock.shield")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                if session.branch != nil || session.pullRequest != nil || session.contextPercent != nil {
                    HStack(spacing: 5) {
                        if let branch = session.branch {
                            Label(branch, systemImage: "arrow.triangle.branch")
                                .foregroundStyle(TerminalColors.gitBranch)
                        }
                        if let number = session.pullRequest {
                            navigation(.openPullRequest(session.id)) {
                                Text("#\(number)").foregroundStyle(TerminalColors.pullRequest)
                            }
                        }
                        if let context = session.contextPercent {
                            Text("\(Double(context) / 100, format: .percent)")
                                .accessibilityLabel("Context used: \(context)%")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 10))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 39)
    }

    private func sessionProjectSubtitle(_ session: Snapshot.Session) -> String? {
        guard session.name != nil, !session.project.isEmpty, session.name != session.project else { return nil }
        return session.project
    }

    private func sessionName(_ session: Snapshot.Session, size: CGFloat) -> some View {
        HStack(spacing: 3) {
            Text(session.displayName).truncationMode(.middle)
            if let number = session.number {
                Text("#\(number)").monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
        }
        .font(.system(size: size, weight: .semibold))
        .privacySensitive()
    }

    private func activityFeed(_ feed: Snapshot.ActivityPage, session: Snapshot.Session) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if feed.rows.isEmpty {
                Label("No recent activity", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(feed.rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(row.time, style: .time)
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    if let tool = row.tool {
                        VStack(alignment: .leading, spacing: 1) {
                            Label {
                                Text(tool.name)
                            } icon: {
                                Image(systemName: tool.status.symbol).foregroundStyle(tool.status.tint)
                            }
                            .accessibilityLabel("\(tool.name), \(String(localized: tool.status.title))")
                            if let fileName = tool.fileName {
                                Text(fileName)
                                    .foregroundStyle(.secondary)
                                    .privacySensitive()
                            }
                        }
                        .lineLimit(1)
                    } else if let text = row.text {
                        Label {
                            Text(text).lineLimit(2)
                        } icon: {
                            Image(systemName: row.role == .user ? "person.crop.circle" : "bubble.left.fill")
                                .foregroundStyle(row.role == .user ? .secondary : Color.mint)
                        }
                        .privacySensitive()
                        .accessibilityLabel(row.role == .user ? "You: \(text)" : "\(session.provider): \(text)")
                    }
                }
            }
            if feed.count > 1 {
                HStack {
                    if feed.index > 0 {
                        navigation(.session(session.id, fromPage: state.page, activityPage: feed.index - 1)) {
                            toolIcon("chevron.left", label: "Newer Activity")
                        }
                    }
                    Text("\(feed.index + 1)/\(feed.count)").monospacedDigit().foregroundStyle(.secondary)
                    if feed.index + 1 < feed.count {
                        navigation(.session(session.id, fromPage: state.page, activityPage: feed.index + 1)) {
                            toolIcon("chevron.right", label: "Older Activity")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func activityPreview(for session: Snapshot.Session) -> some View {
        if state.conversation != nil || state.latestTool != nil {
            VStack(alignment: .leading, spacing: 5) {
                Divider().overlay(.white.opacity(0.12))
                if let prompt = state.conversation?.prompt {
                    previewLine(prompt, icon: "person.crop.circle", label: "You", tint: .white.opacity(0.60))
                }
                if let reply = state.conversation?.reply {
                    previewLine(reply, icon: "bubble.left.fill", label: session.provider, tint: .mint)
                }
                if let tool = state.latestTool {
                    Label(tool.name, systemImage: tool.status.symbol)
                        .lineLimit(1)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tool.status == .failed ? Color.yellow : .white.opacity(0.65))
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func previewLine(_ text: String, icon: String, label: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(text)")
    }

    private func openSession(_ session: Snapshot.Session) -> some View {
        navigation(.openAgent(session.id)) {
            toolIcon("arrow.up.forward.app", label: session.phase.needsAttention ? "Review in Agent" : "Open Agent Session")
        }
    }

    @ViewBuilder
    private func appearancePanel(_ appearance: Snapshot.Appearance) -> some View {
        if let side = state.editingSide {
            Text(side == .left ? "Notch Left" : "Notch Right")
                .font(.system(size: 13, weight: .semibold))
            let selected = side == .left ? appearance.left : appearance.right
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 3) {
                GridRow {
                    slotOption(.ring, side: side, selected: selected)
                    slotOption(.latest, side: side, selected: selected)
                }
                GridRow {
                    slotOption(.claude, side: side, selected: selected)
                    slotOption(.codex, side: side, selected: selected)
                }
                GridRow {
                    slotOption(.devin, side: side, selected: selected)
                    slotOption(.nothing, side: side, selected: selected)
                }
            }
            toolbar {
                navigation(.appearance) { toolIcon("chevron.left", label: "Appearance") }
                Spacer()
            }
        } else {
            Text("Appearance").font(.system(size: 13, weight: .semibold))
            appearanceRow("Notch Left", slot: appearance.left, side: .left)
            appearanceRow("Notch Right", slot: appearance.right, side: .right)
            appearanceLink("Island Background", symbol: "photo", page: .terrain)
            appearanceLink("Panel Size", symbol: "arrow.up.left.and.arrow.down.right", page: .panelSize)
            appearanceLink("Display Options", symbol: "switch.2", page: .displayOptions)
            appearanceLink("Main Usage Bar", symbol: "calendar", page: .usagePeriod)
            toolbar {
                navigation(.settings()) { toolIcon("chevron.left", label: "Settings") }
                Spacer()
            }
        }
    }

    private func appearanceLink(
        _ title: LocalizedStringResource, symbol: String, page: NotchiIslandSettings.Page
    ) -> some View {
        navigation(.settings(page)) {
            HStack(spacing: 5) {
                Label { Text(title) } icon: { Image(systemName: symbol) }
                    .lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 21)
            .contentShape(Rectangle())
        }
    }

    private func appearanceRow(_ label: LocalizedStringResource, slot: NotchSlotContent, side: Snapshot.Side) -> some View {
        navigation(.slots(side)) {
            HStack(spacing: 5) {
                Text(label)
                    .fixedSize()
                Spacer(minLength: 2)
                Text(slot.islandName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 21)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func slotOption(_ slot: NotchSlotContent, side: Snapshot.Side, selected: NotchSlotContent) -> some View {
        let label = Label(slot.islandName, systemImage: slot == selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.80)
            .frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityAddTraits(slot == selected ? .isSelected : [])
        IslandSettingControl(change: .init(setting: .notchSlot, value: slot.rawValue, target: side.rawValue),
                             interactive: interactive) {
            label
        }
    }

    private func quotaTable(_ quotas: [Snapshot.Quota]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if quotas.isEmpty {
                Label("No usage data", systemImage: "chart.bar.xaxis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 7, verticalSpacing: 4) {
                    GridRow {
                        Text("Quota Used").fontWeight(.semibold)
                        Text("Current")
                        Text("Week")
                    }
                    .foregroundStyle(.secondary)
                    ForEach(quotas) { quota in
                        GridRow {
                            HStack(spacing: 3) {
                                Text(quota.provider)
                                    .fontWeight(.semibold)
                                if quota.stale {
                                    Image(systemName: "clock")
                                        .foregroundStyle(.yellow)
                                        .accessibilityLabel("Stale")
                                }
                            }
                            if quota.unlimited == true {
                                Image(systemName: "infinity")
                                    .accessibilityLabel("No spending cap")
                            } else {
                                percent(quota.current)
                            }
                            percent(quota.weekly)
                        }
                    }
                }
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .center)
    }

    private func percent(_ amount: Int?) -> some View {
        Text(amount.map { Double($0) / 100 }.map { $0.formatted(.percent) } ?? "\u{2013}")
            .monospacedDigit()
            .foregroundStyle(amount.map { $0 >= 90 ? Color.yellow : .white } ?? .secondary)
    }

    private var settingsLink: some View {
        navigation(.settings()) {
            toolIcon("gearshape", label: "Settings")
        }
    }

    @ViewBuilder
    private func pageButton(offset: Int, symbol: String, label: LocalizedStringResource) -> some View {
        let page = state.page + offset
        if (0..<state.pageCount).contains(page) {
            navigation(.sessions(page: page)) {
                toolIcon(symbol, label: label)
            }
        } else {
            Image(systemName: symbol)
                .frame(width: 27, height: 26)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    private func toolIcon(_ symbol: String, label: LocalizedStringResource) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .frame(width: 27, height: 26)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(label))
            .help(Text(label))
    }

    private func toolbar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 4, content: content)
            .padding(.horizontal, 5)
            .padding(.bottom, 4)
    }

    private func navigation<Label: View>(
        _ route: NotchiIslandRoute,
        @ViewBuilder label: @escaping () -> Label
    ) -> some View {
        IslandLink(route: route, interactive: interactive, label: label)
    }
}

private extension NotchSlotContent {
    var islandName: LocalizedStringResource {
        switch self {
        case .latest: "Latest Session"
        case .ring: "Usage Ring"
        case .claude: "Claude"
        case .codex: "Codex"
        case .devin: "Devin"
        case .nothing: "Nothing"
        }
    }
}

private extension NotchiIslandSnapshot.ToolActivity.Status {
    var symbol: String {
        switch self {
        case .running: "ellipsis.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .running: "Running"
        case .completed: "Completed"
        case .failed: "Failed"
        }
    }

    var tint: Color {
        switch self {
        case .running: TerminalColors.amber
        case .completed: TerminalColors.green
        case .failed: TerminalColors.red
        }
    }
}

private extension NotchiIslandSnapshot.Phase {
    var title: LocalizedStringResource {
        switch self {
        case .permission: "Permission Request"
        case .question: "Question"
        case .waiting: "Needs Attention"
        case .compacting: "Compacting"
        case .working: "Working"
        case .idle: "Idle"
        case .sleeping: "Sleeping"
        }
    }

    var shortTitle: LocalizedStringResource {
        self == .permission ? "Needs Approval" : title
    }

    var tint: Color {
        switch self {
        case .permission, .question, .waiting: .yellow
        case .compacting, .working: .mint
        case .idle, .sleeping: Color(white: 0.72)
        }
    }
}
#endif
