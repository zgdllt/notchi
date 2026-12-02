import AppKit
import Foundation

extension NotchiIslandSnapshot.Appearance {
    @MainActor
    static var current: Self {
        Self(
            left: AppSettings.notchLeftContent,
            right: AppSettings.notchRightContent,
            showsUsage: AppSettings.showsIslandUsage,
            showsConversation: AppSettings.showsIslandConversation,
            terrain: AppSettings.islandBackground.rawValue,
            showsScene: UserDefaults.standard.bool(forKey: AppSettings.showGrassIslandKey),
            showsIdleSprite: AppSettings.showSpriteWhenIdle(in: .standard),
            showsGit: UserDefaults.standard.bool(forKey: AppSettings.showGitBranchAndPullRequestKey),
            usagePeriod: AppSettings.mainUsageBarPeriod.rawValue,
            panelSize: AppSettings.expandedPanelScale.rawValue,
            usageTrackingEnabled: AppSettings.isUsageEnabled
        )
    }
}

extension SessionStore {
    var islandSnapshot: NotchiIslandSnapshot { islandSnapshot(selection: .overview(page: 0)) }

    func islandSnapshot(
        selection: NotchiIslandSnapshot.Selection,
        preferences: NotchiIslandSnapshot.Appearance = .current,
        sceneOnly: Bool = false
    ) -> NotchiIslandSnapshot {
        let ordered = sessions.values.map { (session: $0, phase: islandPhase(for: $0)) }.sorted {
            if $0.phase.priority != $1.phase.priority { return $0.phase.priority < $1.phase.priority }
            if $0.session.lastActivity == $1.session.lastActivity { return $0.session.id < $1.session.id }
            return $0.session.lastActivity > $1.session.lastActivity
        }
        let leftSession = session(forNotchSlot: preferences.left, excluding: preferences.right.spriteProvider)
        let rightSession = session(forNotchSlot: preferences.right, excluding: preferences.left.spriteProvider)
        let currentSession = effectiveSession
        let ringSession = leftSession ?? rightSession ?? currentSession
        let ring = preferences.showsUsage && (preferences.left == .ring || preferences.right == .ring)
            ? islandRing(for: ringSession, usageTrackingEnabled: preferences.usageTrackingEnabled == true) : nil
        func slot(_ content: NotchSlotContent, session: SessionData?) -> NotchiIslandSnapshot.CompactSlot? {
            if content == .ring { return ring }
            if preferences.showsIdleSprite == false, let session,
               [.idle, .sleeping].contains(islandPhase(for: session)) { return nil }
            return islandSprite(for: session)
        }

        // When the last session ends, the ring is still useful on its own.
        let selection: NotchiIslandSnapshot.Selection = switch selection {
        case .overview, .session:
            if ordered.isEmpty, case .ring(let provider, _, _, let account) = ring {
                .usage(fromPage: 0, provider: provider, account: account)
            } else {
                selection
            }
        default: selection
        }

        let labels: [UUID: IslandSessionLabel] = switch selection {
        case .overview, .session: islandSessionLabels(for: ordered.map(\.session), preferences: preferences)
        default: [:]
        }
        let pageCount = max(1, (ordered.count + NotchiIslandSnapshot.pageSize - 1) / NotchiIslandSnapshot.pageSize)
        var requestedPage = 0
        var quotas: [NotchiIslandSnapshot.Quota]?
        var detail: NotchiIslandSnapshot.Session?
        var previewSession = ordered.count == 1 ? ordered.first?.session : nil
        var appearance: NotchiIslandSnapshot.Appearance?
        var editingSide: NotchiIslandSnapshot.Side?
        var usage: NotchiIslandUsage?
        var feed: NotchiIslandSnapshot.ActivityPage?
        var showsList = false
        switch selection {
        case .overview(let page):
            requestedPage = page
            showsList = true
        case .session(let id, let page, let activityPage):
            requestedPage = page
            if let selected = ordered.first(where: { $0.session.islandID == id }) {
                detail = islandSummary(for: selected.session, phase: selected.phase, label: labels[id],
                                       withMetadata: true, preferences: preferences)
                previewSession = selected.session
                if let activityPage {
                    feed = selected.session.islandActivityPage(activityPage, showsConversation: preferences.showsConversation)
                }
            } else {
                showsList = true
            }
        case .usage(let page, let provider, let account, let day, let accountPage):
            requestedPage = page
            if preferences.showsUsage {
                usage = islandUsage(for: currentSession, provider: provider, account: account, day: day, accountPage: accountPage)
                quotas = islandQuotas(for: currentSession, filter: provider)
            } else {
                quotas = []
            }
            previewSession = nil
        case .appearance:
            appearance = preferences
            previewSession = nil
        case .slots(let side):
            appearance = preferences
            editingSide = side
            previewSession = nil
        case .settings:
            previewSession = nil
        }

        let page = min(max(0, requestedPage), pageCount - 1)
        let pageSize = NotchiIslandSnapshot.pageSize
        // Only serialize the visible page or detail, not the full session list.
        let summaries = showsList ? ordered.dropFirst(page * pageSize).prefix(pageSize).map {
            islandSummary(for: $0.session, phase: $0.phase, label: labels[$0.session.islandID],
                          withMetadata: ordered.count == 1, preferences: preferences)
        } : []
        let scene: NotchiIslandSnapshot.Scene?
        if showsList, !ordered.isEmpty, preferences.showsScene != false {
            let terrain = IslandBackground.resolve(preferences.terrain)
            let resolved = terrain == .automatic ? IslandBackgroundRotation.shared.cycle.background(at: .now) : terrain
            scene = .init(terrain: resolved.assetName, characters: islandSessions
                .sorted { $0.spriteYOffset < $1.spriteYOffset }.map {
                    .init(id: $0.islandID, sprite: $0.islandMascot(phase: islandPhase(for: $0)),
                          x: Int($0.spriteXPosition * 100), depth: Int($0.spriteYOffset))
                })
        } else {
            scene = nil
        }
        let panelSize = preferences.panelSize.flatMap(ExpandedPanelScale.init(rawValue:)) ?? .automatic
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
        let largeContent = panelSize.resolved(visibleScreenHeight: screen?.visibleFrame.height ?? 0) == .large
        return NotchiIslandSnapshot(
            page: page,
            pageCount: pageCount,
            sessions: summaries,
            sessionCount: ordered.count,
            pendingCount: ordered.count(where: { $0.phase.needsAttention }),
            phase: ordered.first?.phase ?? .idle,
            detail: detail,
            quotas: quotas,
            leading: slot(preferences.left, session: leftSession),
            trailing: slot(preferences.right, session: rightSession),
            conversation: preferences.showsConversation && feed == nil ? previewSession?.islandConversation : nil,
            latestTool: feed == nil ? previewSession?.islandLatestTool : nil,
            appearance: appearance,
            editingSide: editingSide,
            scene: scene,
            activity: feed,
            usage: usage,
            mainUsage: showsList && preferences.showsUsage
                ? islandMainPeriod(for: currentSession, requested: preferences.usagePeriod) : nil,
            showsUsageLink: preferences.showsUsage ? nil : false,
            usageProvider: currentSession?.provider ?? AppSettings.lastUsedAgentProvider,
            largeContent: largeContent ? true : nil,
            sceneOnly: sceneOnly && scene != nil ? true : nil
        )
    }

    func session(islandID: UUID) -> SessionData? {
        sessions.values.first { $0.islandID == islandID }
    }

    func session(forNotchSlot content: NotchSlotContent, excluding provider: AgentProvider?) -> SessionData? {
        switch content {
        case .claude, .codex, .devin: content.spriteProvider.flatMap(latestSession(for:))
        case .latest: latestSession(excluding: provider)
        case .ring, .nothing: nil
        }
    }

    private struct IslandSessionLabel {
        let project: String
        let name: String?
        let number: Int?
    }

    private func islandSessionLabels(
        for sessions: [SessionData], preferences: NotchiIslandSnapshot.Appearance
    ) -> [UUID: IslandSessionLabel] {
        let labeled = sessions.map { session in
            // Scratch directory names can contain raw prompt text. Provider display names are separate.
            let project = SessionData.projectName(forDirectory: session.cwd, includeScratchPrompt: preferences.showsConversation)
            return (
                session: session,
                project: NotchiIslandSnapshot.Conversation.snippet(project, limit: 40) ?? "",
                name: NotchiIslandSnapshot.Conversation.snippet(session.codexSessionName ?? session.claudeSessionName, limit: 48)
            )
        }
        let groups = Dictionary(grouping: labeled) {
            $0.name ?? ($0.project.isEmpty ? $0.session.provider.displayName : $0.project)
        }
        var labels: [UUID: IslandSessionLabel] = [:]
        for group in groups.values {
            let ordered = group.sorted {
                if $0.session.sessionStartTime != $1.session.sessionStartTime {
                    return $0.session.sessionStartTime < $1.session.sessionStartTime
                }
                return $0.session.id < $1.session.id
            }
            for (index, entry) in ordered.enumerated() {
                labels[entry.session.islandID] = .init(project: entry.project, name: entry.name,
                                                     number: group.count > 1 ? index + 1 : nil)
            }
        }
        return labels
    }

    private func islandSummary(
        for session: SessionData, phase: NotchiIslandSnapshot.Phase, label: IslandSessionLabel?, withMetadata: Bool,
        preferences: NotchiIslandSnapshot.Appearance
    ) -> NotchiIslandSnapshot.Session {
        return .init(
            id: session.islandID,
            provider: session.provider.displayName,
            project: label?.project ?? "",
            phase: phase,
            sprite: session.islandMascot(phase: phase),
            startedAt: session.sessionStartTime,
            branch: withMetadata && preferences.showsGit != false ? session.gitBranch.map { String($0.unicodeScalars.prefix(36)) } : nil,
            pullRequest: withMetadata && preferences.showsGit != false ? session.gitPullRequest?.number : nil,
            contextPercent: withMetadata && session.contextWindowTokens > 0 ? session.contextTokens.map {
                Int(min(100, max(0, Double($0) / Double(session.contextWindowTokens) * 100)).rounded())
            } : nil,
            mode: withMetadata ? session.currentModeDisplay : nil,
            number: label?.number,
            topic: !withMetadata && preferences.showsConversation && label?.name == nil
                ? NotchiIslandSnapshot.Conversation.snippet(session.codexTitle ?? session.lastUserPrompt, limit: 48)
                : nil,
            name: label?.name
        )
    }

    private func islandSprite(for session: SessionData?) -> NotchiIslandSnapshot.CompactSlot? {
        guard let session else { return nil }
        let phase = islandPhase(for: session)
        return .mascot(
            sessionID: session.islandID,
            provider: session.provider.displayName,
            phase: phase,
            sprite: session.islandMascot(phase: phase)
        )
    }

    private func islandRing(for session: SessionData?, usageTrackingEnabled: Bool) -> NotchiIslandSnapshot.CompactSlot? {
        let provider = session?.provider ?? AppSettings.lastUsedAgentProvider
        let account = provider == .claude ? islandClaudeAccount(for: session) : nil
        let claude = account.map {
            ClaudeUsageServices.shared.service(for: ClaudeAccountStore.shared.usageAccount(for: $0))
        } ?? ClaudeUsageService.shared
        let codex = CodexUsageService.shared
        let devin = DevinUsageService.shared
        guard let content = NotchContentView.collapsedRingContent(
            isUsageEnabled: usageTrackingEnabled,
            provider: provider,
            claudeUsage: claude.currentUsage,
            codexSessionUsage: codex.currentUsage,
            codexWeeklyUsage: codex.currentWeeklyUsage,
            codexHasUnlimitedCredits: codex.hasUnlimitedCredits,
            devinDailyUsage: devin.currentUsage,
            devinWeeklyUsage: devin.currentWeeklyUsage,
            devinHasNoQuota: devin.hasNoQuota
        ) else { return nil }

        let stale: Bool
        switch provider {
        case .claude: stale = claude.isUsageStale
        case .codex: stale = codex.isUsageStale
        case .devin: stale = devin.isUsageStale
        }
        let percent: Int?
        switch content {
        case .percentage(let value): percent = min(max(value, 0), 100)
        case .unlimited: percent = nil
        }
        return .ring(provider: provider, percent: percent, stale: stale, account: account?.nativeIslandID)
    }

    private func islandQuotas(for session: SessionData?, filter: AgentProvider?) -> [NotchiIslandSnapshot.Quota] {
        let claude = islandClaudeUsage(for: session)
        let codex = CodexUsageService.shared
        let devin = DevinUsageService.shared
        func percent(_ period: QuotaPeriod?) -> Int? {
            guard let value = period?.utilization, value.isFinite else { return nil }
            return Int(min(100, max(0, value)).rounded())
        }
        func quota(
            _ provider: AgentProvider, _ current: QuotaPeriod?, _ weekly: QuotaPeriod?,
            stale: Bool, unlimited: Bool = false
        ) -> NotchiIslandSnapshot.Quota? {
            guard filter == nil || filter == provider else { return nil }
            let current = percent(current)
            let weekly = percent(weekly)
            guard current != nil || weekly != nil || unlimited else { return nil }
            return .init(
                provider: provider.displayName, current: current, weekly: weekly,
                stale: stale, unlimited: unlimited && current == nil && weekly == nil ? true : nil
            )
        }
        return [
            quota(.claude, claude.currentUsage, claude.currentWeeklyUsage,
                  stale: claude.isUsageStale || claude.isWeeklyUsageHeldOver),
            quota(.codex, codex.currentUsage, codex.currentWeeklyUsage,
                  stale: codex.isUsageStale, unlimited: codex.hasUnlimitedCredits),
            quota(.devin, devin.currentUsage, devin.currentWeeklyUsage,
                  stale: devin.isUsageStale, unlimited: devin.hasNoQuota),
        ].compactMap { $0 }
    }

    private func islandMainPeriod(for session: SessionData?, requested: String?) -> NotchiIslandUsage.Period? {
        let provider = session?.provider ?? AppSettings.lastUsedAgentProvider
        let period = AppSettings.mainUsageBarPeriod(fromRaw: requested)
        let values: (current: QuotaPeriod?, weekly: QuotaPeriod?, stale: Bool, staleWeekly: Bool)
        switch provider {
        case .claude:
            let service = islandClaudeUsage(for: session)
            values = (service.currentUsage, service.currentWeeklyUsage, service.isUsageStale, service.isWeeklyUsageHeldOver)
        case .codex:
            let service = CodexUsageService.shared
            values = (service.currentUsage, service.currentWeeklyUsage, service.isUsageStale, service.isUsageStale)
        case .devin:
            let service = DevinUsageService.shared
            values = (service.currentUsage, service.currentWeeklyUsage, service.isUsageStale, service.isUsageStale)
        }
        let effective = ExpandedPanelView.effectiveMainUsagePeriod(
            for: period, sessionUsage: values.current, weeklyUsage: values.weekly
        )
        return islandPeriod(effective.rawValue, effective.displayName(for: provider),
                            effective == .weekly ? values.weekly : values.current,
                            stale: effective == .weekly ? values.staleWeekly : values.stale)
    }

    private func islandPhase(for session: SessionData) -> NotchiIslandSnapshot.Phase {
        if let prompt = session.pendingQuestions.first {
            return prompt.isPermissionRequest ? .permission : .question
        }

        switch session.task {
        case .waiting: return .waiting
        case .compacting: return .compacting
        case .working: return .working
        case .sleeping: return .sleeping
        case .idle, .waving: return .idle
        }
    }
}

extension SessionData {
    fileprivate var islandConversation: NotchiIslandSnapshot.Conversation? {
        NotchiIslandSnapshot.Conversation(prompt: lastUserPrompt, reply: recentAssistantMessages.last?.text)
    }

    fileprivate var islandLatestTool: NotchiIslandSnapshot.ToolActivity? {
        recentEvents.last(where: { $0.tool != nil }).flatMap { Self.islandTool($0) }
    }

    private static func islandTool(
        _ event: SessionEvent, includesFileName: Bool = false
    ) -> NotchiIslandSnapshot.ToolActivity? {
        guard let tool = event.tool else { return nil }
        let status: NotchiIslandSnapshot.ToolActivity.Status = switch event.status {
        case .running: .running
        case .success: .completed
        case .error: .failed
        }
        return .init(
            name: String(tool.unicodeScalars.prefix(24)), status: status,
            fileName: includesFileName ? NotchiIslandSnapshot.Conversation.snippet(event.fileName, limit: 64) : nil
        )
    }

    fileprivate func islandActivityPage(_ requested: Int, showsConversation: Bool) -> NotchiIslandSnapshot.ActivityPage {
        typealias Item = NotchiIslandSnapshot.ActivityPage.Item
        var items = recentEvents.compactMap { event -> Item? in
            guard let tool = Self.islandTool(event, includesFileName: showsConversation) else { return nil }
            return Item(time: event.timestamp, tool: tool, text: nil)
        }
        if showsConversation {
            items += recentAssistantMessages.compactMap {
                guard let reply = NotchiIslandSnapshot.Conversation(prompt: nil, reply: $0.text)?.reply else { return nil }
                return Item(time: $0.timestamp, tool: nil, text: reply, role: .assistant)
            }
            if let prompt = islandConversation?.prompt, let promptSubmitTime {
                items.append(Item(time: promptSubmitTime, tool: nil, text: prompt, role: .user))
            }
        }
        let pageSize = 3
        let count = max(1, (items.count + pageSize - 1) / pageSize)
        let page = min(max(0, requested), count - 1)
        let rows = items.sorted { $0.time > $1.time }.dropFirst(page * pageSize).prefix(pageSize)
        return .init(index: page, count: count, rows: Array(rows))
    }

    func islandMascot(phase: NotchiIslandSnapshot.Phase? = nil) -> NotchiIslandSnapshot.Mascot {
        let task: NotchiTask = phase?.needsAttention == true ? .waiting : self.task
        let mascotState = NotchiState(task: task, emotion: state.emotion, spriteFamily: provider.spriteFamily)
        var mirroring = SpriteMirroring()
        mirroring.update(seed: id, state: mascotState)
        let presentation = mirroring.spriteSheetPresentation(state: mascotState, seed: id, at: lastActivity)
        let anchor = SpriteAnimationPhase.variedLoopAnchor(for: id, spriteSheet: mascotState.spriteSheetName)
        let frame = Int(max(0, lastActivity.timeIntervalSince(anchor)) * mascotState.animationFPS) % mascotState.frameCount
        return .init(sheet: presentation.spriteSheetName, frame: frame, mirrored: presentation.renderMirrored ? true : nil)
    }
}
