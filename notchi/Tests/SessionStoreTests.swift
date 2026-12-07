import XCTest
@testable import notchi

@MainActor
final class SessionStoreTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders.
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        SessionStore.shared.setClaudeSessionNameBySessionIdResolverForTesting { _, _ in nil }
        // Keep the real last-used mascot preference out of tests.
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
    }

    override func tearDown() async throws {
        let sessionKeys = Array(SessionStore.shared.sessions.keys)
        sessionKeys.forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        try await super.tearDown()
    }

    func testNativeIslandPrioritizesPendingSessionsAndLimitsThePayload() throws {
        let store = SessionStore.shared
        let permission = store.process(makeEvent(
            sessionId: "island-permission",
            cwd: "/tmp/Review",
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: ["command": AnyCodable("private-command")]
        ))
        for index in 0..<16 {
            _ = store.process(makeEvent(
                sessionId: "island-idle-\(index)",
                event: .stop,
                status: "waiting_for_input"
            ))
        }
        let scratch = store.process(makeEvent(
            sessionId: "island-scratch",
            provider: .codex,
            cwd: "/tmp/scratch/2026-11-30-private-prompt-a1b2c3d4",
            event: .userPromptSubmitted,
            status: "processing"
        ))
        let snapshot = store.islandSnapshot
        XCTAssertEqual(snapshot.sessionCount, 18)
        XCTAssertEqual(snapshot.pendingCount, 1)
        XCTAssertEqual(snapshot.sessions.count, NotchiIslandSnapshot.pageSize)
        XCTAssertEqual(snapshot.sessions.first?.id, permission.islandID)
        XCTAssertEqual(snapshot.phase, .permission)
        XCTAssertEqual(snapshot.sessions.first?.project, "Review")
        XCTAssertEqual(scratch.projectName, "private prompt")
        let scratchSummary = try XCTUnwrap(snapshot.sessions.first(where: { $0.id == scratch.islandID }))
        XCTAssertEqual(scratchSummary.project, "")
        XCTAssertTrue(scratchSummary.sprite.sheet.hasPrefix("codex_"))
        XCTAssertTrue(snapshot.sessions.first?.sprite.sheet.hasPrefix("claude_") == true)
        let payload = try JSONEncoder().encode(snapshot)
        XCTAssertLessThan(payload.count, 4096)
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("private-command"))
    }

    func testNativeIslandCanBrowseAllSessionsAndFallsBackWhenADetailCloses() {
        let store = SessionStore.shared
        let sessions = (0..<17).map { index in
            store.process(makeEvent(sessionId: "island-\(index)", event: .userPromptSubmitted, status: "processing"))
        }
        let pages = (0..<6).map { store.islandSnapshot(selection: .overview(page: $0)) }
        XCTAssertEqual(pages.map(\.page), Array(0..<6))
        XCTAssertEqual(pages.map { $0.sessions.count }, [3, 3, 3, 3, 3, 2])
        XCTAssertEqual(Set(pages.flatMap(\.sessions).map(\.id)), Set(sessions.map(\.islandID)))

        let selected = sessions[0]
        let detail = store.islandSnapshot(selection: .session(selected.islandID, fromPage: 5))
        XCTAssertEqual(detail.detail?.id, selected.islandID)
        XCTAssertEqual(detail.page, 5)
        XCTAssertTrue(detail.sessions.isEmpty)
        store.dismissSession(selected.sessionKey)
        let afterDismissal = store.islandSnapshot(selection: .session(selected.islandID, fromPage: 5))
        XCTAssertNil(afterDismissal.detail)
        XCTAssertEqual(afterDismissal.page, 5)
        XCTAssertEqual(afterDismissal.sessions.count, 1)
        XCTAssertEqual(store.islandSnapshot(selection: .overview(page: 99)).page, 5)
    }

    func testNativeIslandSceneOnlyKeepsTheSessionPageAndRequiresVisibleTerrain() {
        let store = SessionStore.shared
        for index in 0..<4 {
            _ = store.process(makeEvent(sessionId: "scene-\(index)", event: .userPromptSubmitted, status: "processing"))
        }
        var preferences = NotchiIslandSnapshot.Appearance(
            left: .ring, right: .latest, showsUsage: true, showsConversation: false, showsScene: true
        )
        let overview = NotchiIslandSnapshot.Selection.overview(page: 1)
        let focused = store.islandSnapshot(selection: overview, preferences: preferences, sceneOnly: true)
        XCTAssertEqual(focused.page, 1)
        XCTAssertEqual(focused.sceneOnly, true)
        XCTAssertEqual(focused.scene?.characters.count, 4)
        let restored = store.islandSnapshot(selection: overview, preferences: preferences)
        XCTAssertEqual(restored.sessions, focused.sessions)
        XCTAssertNil(restored.sceneOnly)

        preferences.showsScene = false
        let noTerrain = store.islandSnapshot(selection: overview, preferences: preferences, sceneOnly: true)
        XCTAssertNil(noTerrain.scene)
        XCTAssertNil(noTerrain.sceneOnly)
        XCTAssertEqual(noTerrain.sessions, restored.sessions)
    }

    func testNativeIslandLabelsSameProjectSessionsAndOnlyIncludesTopicsWithConsent() {
        let store = SessionStore.shared
        let directory = "/tmp/SharedProject"
        let older = store.process(makeEvent(
            sessionId: "island-older", provider: .codex, cwd: directory, event: .userPromptSubmitted,
            status: "processing", userPrompt: "private prompt"
        ), sessionStartTimeOverride: Date(timeIntervalSince1970: 1))
        older.updateCodexTitle("private title")
        let newer = store.process(makeEvent(
            sessionId: "island-newer", cwd: directory, event: .userPromptSubmitted,
            status: "processing", userPrompt: "private request"
        ), sessionStartTimeOverride: Date(timeIntervalSince1970: 2))
        let hide = NotchiIslandSnapshot.Appearance(left: .ring, right: .latest, showsUsage: true, showsConversation: false)
        let show = NotchiIslandSnapshot.Appearance(left: .ring, right: .latest, showsUsage: true, showsConversation: true)

        let privateSnapshot = store.islandSnapshot(selection: .overview(page: 0), preferences: hide)
        XCTAssertEqual(privateSnapshot.sessions.first(where: { $0.id == older.islandID })?.title, "SharedProject #1")
        XCTAssertEqual(privateSnapshot.sessions.first(where: { $0.id == newer.islandID })?.title, "SharedProject #2")
        XCTAssertTrue(privateSnapshot.sessions.allSatisfy { $0.topic == nil })
        let selected = store.islandSnapshot(selection: .session(older.islandID, fromPage: 0), preferences: hide)
        XCTAssertEqual(selected.detail?.title, "SharedProject #1")

        let optedIn = store.islandSnapshot(selection: .overview(page: 0), preferences: show)
        XCTAssertEqual(optedIn.sessions.first(where: { $0.id == older.islandID })?.topic, "private title")
        XCTAssertEqual(optedIn.sessions.first(where: { $0.id == newer.islandID })?.topic, "private request")

        older.updateCodexThreadMetadata(transcriptPath: "/tmp/codex.jsonl",
                                        metadata: .init(title: "private title", archived: false, name: "Codex session"))
        newer.updateClaudeSessionName("Claude session")
        for preferences in [hide, show] {
            let snapshot = store.islandSnapshot(selection: .overview(page: 0), preferences: preferences)
            for (session, title) in [(older, "Codex session"), (newer, "Claude session")] {
                let entry = snapshot.sessions.first { $0.id == session.islandID }
                let detail = store.islandSnapshot(selection: .session(session.islandID, fromPage: 0), preferences: preferences)
                XCTAssertEqual(entry?.title, title)
                XCTAssertEqual(detail.detail?.title, title)
                XCTAssertEqual(detail.detail?.project, "SharedProject")
                XCTAssertNil(entry?.topic)
                XCTAssertNil(entry?.number)
            }
        }

        older.updateCodexThreadMetadata(transcriptPath: "/tmp/codex.jsonl",
                                        metadata: .init(title: "private title", archived: false))
        let unnamed = store.islandSnapshot(selection: .session(older.islandID, fromPage: 0), preferences: hide)
        XCTAssertEqual(unnamed.detail?.title, "SharedProject")
        XCTAssertNil(unnamed.conversation)
    }

    func testNativeIslandActivityOnlyIncludesBoundedToolFileNamesWithConsent() throws {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "island-tool", event: .preToolUse, status: "processing",
            tool: "Bash", toolInput: ["command": AnyCodable("private command")]
        ))
        let file = String(repeating: "\u{0001}", count: 200)
        _ = store.process(makeEvent(
            sessionId: session.rawSessionId, event: .preToolUse, status: "processing",
            tool: "Read", toolInput: ["file_path": AnyCodable("/private/path/\(file)")]
        ))
        let selection = NotchiIslandSnapshot.Selection.session(session.islandID, fromPage: 0, activityPage: 0)
        let show = NotchiIslandSnapshot.Appearance(left: .ring, right: .latest, showsUsage: true, showsConversation: true)
        let hide = NotchiIslandSnapshot.Appearance(left: .ring, right: .latest, showsUsage: true, showsConversation: false)
        let optedIn = store.islandSnapshot(selection: selection, preferences: show)
        let redacted = store.islandSnapshot(selection: selection, preferences: hide)
        XCTAssertEqual(Set(redacted.activity?.rows.compactMap { $0.tool?.name } ?? []), Set(["Bash", "Read"]))
        XCTAssertTrue(redacted.activity?.rows.allSatisfy { $0.tool?.fileName == nil } == true)
        XCTAssertEqual(optedIn.activity?.rows.first(where: { $0.tool?.name == "Read" })?.tool?.fileName,
                       String(file.prefix(64)) + "\u{2026}")
        XCTAssertNil(store.islandSnapshot(selection: .overview(page: 0), preferences: show).latestTool?.fileName)
        let json = String(decoding: try JSONEncoder().encode(optedIn), as: UTF8.self)
        XCTAssertFalse(json.contains("private command"))
        XCTAssertFalse(json.contains("private/path"))
    }

    func testNativeIslandOnlyIncludesOptedInConversationOnTheSessionPage() throws {
        let store = SessionStore.shared
        // Exercise UTF-8 and JSON escaping, including a control scalar with a six-byte escape.
        let longText = String(repeating: "\u{0001}\u{1F680}\"\\\t", count: 300)
        let session = store.process(makeEvent(
            sessionId: "island-preview",
            cwd: "/tmp/\(String(repeating: "\u{1F680}\"\\", count: 300))",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: longText
        ))
        store.recordAssistantMessages([.init(id: "reply", text: longText, timestamp: Date())], for: session.sessionKey)
        _ = store.process(makeEvent(
            sessionId: session.rawSessionId,
            cwd: session.cwd,
            event: .preToolUse,
            status: "processing",
            tool: "Read"
        ))
        let selection = NotchiIslandSnapshot.Selection.session(session.islandID, fromPage: 0)
        let show = NotchiIslandSnapshot.Appearance(left: .ring, right: .latest, showsUsage: true, showsConversation: true)
        let hide = NotchiIslandSnapshot.Appearance(left: .ring, right: .latest, showsUsage: true, showsConversation: false)
        let snapshot = store.islandSnapshot(selection: selection, preferences: show)
        XCTAssertNotNil(snapshot.conversation?.prompt)
        XCTAssertNotNil(snapshot.conversation?.reply)
        XCTAssertEqual(snapshot.latestTool?.name, "Read")
        XCTAssertLessThan(try JSONEncoder().encode(snapshot).count, 4096)
        XCTAssertNil(store.islandSnapshot(selection: selection, preferences: hide).conversation)
        XCTAssertNil(store.islandSnapshot(selection: .appearance, preferences: show).conversation)
        XCTAssertNil(store.islandSnapshot(selection: .usage(fromPage: 0), preferences: show).conversation)

        store.recordAssistantMessages((0..<3).map {
            .init(id: "history-\($0)", text: String(repeating: "\u{0001}", count: 200),
                  timestamp: .now.addingTimeInterval(Double($0)))
        }, for: session.sessionKey)
        let history = NotchiIslandSnapshot.Selection.session(session.islandID, fromPage: 0, activityPage: 0)
        let historySnapshot = store.islandSnapshot(selection: history, preferences: show)
        XCTAssertEqual(historySnapshot.activity?.rows.count, 3)
        XCTAssertLessThan(try JSONEncoder().encode(historySnapshot).count, 4096)
        XCTAssertTrue(store.islandSnapshot(selection: history, preferences: hide).activity?.rows.allSatisfy { $0.text == nil } == true)
    }

    func testNativeIslandKeepsOnlyTheMatchingRingAfterTheLastSessionEnds() {
        let store = SessionStore.shared
        let codex = CodexUsageService.shared
        let previousUsage = codex.currentUsage
        let previousProvider = AppSettings.lastUsedAgentProvider
        defer {
            codex.currentUsage = previousUsage
            AppSettings.lastUsedAgentProvider = previousProvider
        }
        AppSettings.lastUsedAgentProvider = .codex
        codex.currentUsage = QuotaPeriod(utilization: 42, resetDate: nil)
        var preferences = NotchiIslandSnapshot.Appearance(
            left: .ring, right: .latest, showsUsage: true, showsConversation: false, usageTrackingEnabled: true
        )
        let session = store.process(makeEvent(
            sessionId: "ring-mascot", provider: .codex, event: .userPromptSubmitted, status: "processing"
        ))
        let active = store.islandSnapshot(selection: .overview(page: 0), preferences: preferences)
        XCTAssertEqual(active.leading, .ring(provider: .codex, percent: 42, stale: codex.isUsageStale))
        XCTAssertEqual(active.trailing?.route, .session(session.islandID))
        XCTAssertEqual(active.compactRoute, .sessions())

        store.dismissSession(session.sessionKey)
        let ringOnly = store.islandSnapshot(selection: .overview(page: 0), preferences: preferences)
        XCTAssertEqual(ringOnly.sessionCount, 0)
        XCTAssertNil(ringOnly.trailing)
        XCTAssertTrue(ringOnly.canPresent)
        XCTAssertEqual(ringOnly.compactRoute, .usage(provider: .codex))
        XCTAssertEqual(ringOnly.quotas?.map(\.provider), ["Codex"])
        XCTAssertEqual(ringOnly.quotas?.first?.current, 42)
        preferences.usageTrackingEnabled = false
        XCTAssertFalse(store.islandSnapshot(selection: .overview(page: 0), preferences: preferences).canPresent)
        let dashboard = store.islandSnapshot(selection: .usage(fromPage: 0, provider: .codex), preferences: preferences)
        XCTAssertTrue(dashboard.keepsActivity)
        XCTAssertEqual(dashboard.usage?.periods.first?.percent, 42)

        let hidden = NotchiIslandSnapshot.Appearance(left: .ring, right: .latest, showsUsage: false, showsConversation: false)
        XCTAssertFalse(store.islandSnapshot(selection: .overview(page: 0), preferences: hidden).keepsActivity)
        let appearance = store.islandSnapshot(selection: .appearance, preferences: hidden)
        XCTAssertFalse(appearance.canPresent)
        XCTAssertTrue(appearance.keepsActivity)
    }

    func testNativeIslandCanShowASeparateMascotForEachSelectedProvider() {
        let store = SessionStore.shared
        let claude = store.process(makeEvent(
            sessionId: "left-mascot", provider: .claude, event: .userPromptSubmitted, status: "processing"
        ))
        let codex = store.process(makeEvent(
            sessionId: "right-mascot", provider: .codex, event: .sessionStarted, status: "waiting_for_input"
        ))
        let slots = NotchiIslandSnapshot.Appearance(left: .claude, right: .codex, showsUsage: true, showsConversation: false)
        let snapshot = store.islandSnapshot(selection: .overview(page: 0), preferences: slots)
        XCTAssertEqual(snapshot.leading?.route, .session(claude.islandID))
        XCTAssertEqual(snapshot.trailing?.route, .session(codex.islandID))
        XCTAssertEqual(snapshot.minimal, snapshot.trailing)
    }

    func testNativeIslandUsageDefaultsToSelectedSessionRatherThanThePinnedSlot() {
        let store = SessionStore.shared
        let claude = store.process(makeEvent(
            sessionId: "pinned-claude", provider: .claude, event: .userPromptSubmitted, status: "processing"
        ))
        let codex = store.process(makeEvent(
            sessionId: "selected-codex", provider: .codex, event: .sessionStarted, status: "waiting_for_input"
        ))
        store.selectSession(codex.sessionKey)
        let slots = NotchiIslandSnapshot.Appearance(left: .claude, right: .ring, showsUsage: true, showsConversation: false)
        let snapshot = store.islandSnapshot(selection: .overview(page: 0), preferences: slots)
        XCTAssertEqual(snapshot.leading?.route, .session(claude.islandID))
        XCTAssertEqual(snapshot.usageProvider, .codex)
    }

    func testNativeIslandClaudeRingLinksToTheAccountItDisplays() {
        let slot = NotchiIslandSnapshot.CompactSlot.ring(
            provider: .claude, percent: 42, stale: false, account: "123abc"
        )
        let route = NotchiIslandRoute.usage(provider: .claude, account: "123abc")
        XCTAssertEqual(slot.route, route)
        XCTAssertEqual(NotchiIslandRoute(url: slot.route.url), route)
    }

    func testNativeIslandRouteDoesNotTargetARevivedSessionWithTheSameProviderID() {
        let store = SessionStore.shared
        let event = makeEvent(sessionId: "island-route", event: .userPromptSubmitted, status: "processing")
        let session = store.process(event)
        let route = NotchiIslandRoute.session(session.islandID)
        XCTAssertEqual(NotchiIslandRoute(url: route.url), route)
        for destination: NotchiIslandRoute in [
            .sessions(), .sessions(page: 9), .usage(), .usage(fromPage: 3, provider: .codex),
            .appearance, .slots(.left), .slots(.right), .openAgent(session.islandID),
            .session(session.islandID, fromPage: 5, activityPage: 2),
            .usage(fromPage: 3, provider: .claude, account: "01234abcd", day: 1_795_996_800),
            .usage(account: NotchiIslandUsage.splitClaudeAccountsID, day: 1_795_996_800, accountPage: 2),
            .usageFromSettings, .showActivity(false), .showActivity(true),
            .settings(.accountColors, target: "01234abcd"), .settings(.soundDetails, target: session.islandID.uuidString), .close,
        ] {
            XCTAssertEqual(NotchiIslandRoute(url: destination.url), destination)
        }
        XCTAssertNil(NotchiIslandRoute(url: URL(string: "notchi-island://session/not-a-uuid")!))
        XCTAssertTrue(store.session(islandID: session.islandID) === session)

        store.dismissSession(session.sessionKey)
        let revived = store.process(event)
        XCTAssertNil(store.session(islandID: session.islandID))
        XCTAssertNotEqual(revived.islandID, session.islandID)
    }

    func testNativeIslandLocalActionsRequireCurrentTokenAndVisibleControl() throws {
        let store = SessionStore.shared
        let token = UUID()
        let change = NotchiIslandSettings.Change(setting: .mute, value: "true")
        let link = NotchiIslandActionLink(token: token, change: change)
        let decoded = try XCTUnwrap(NotchiIslandActionLink(url: link.url))
        XCTAssertEqual(decoded.change, change)
        XCTAssertFalse(decoded.requiresAuthentication)
        XCTAssertNil(NotchiIslandRoute(url: link.url))
        XCTAssertNil(NotchiIslandActionLink(url: try XCTUnwrap(URL(string: link.url.absoluteString + "&value=false"))))

        var snapshot = store.islandSnapshot
        XCTAssertFalse(decoded.isAllowed(token: token, in: snapshot))
        snapshot.settings = .init(page: .general, index: 0, pageCount: 1,
                                  rows: [.init(id: "mute", title: "Mute", change: change)])
        XCTAssertTrue(decoded.isAllowed(token: token, in: snapshot))
        XCTAssertFalse(decoded.isAllowed(token: UUID(), in: snapshot))
        XCTAssertFalse(decoded.isAllowed(token: nil, in: snapshot))
        XCTAssertFalse(NotchiIslandActionLink(token: token, change: .init(setting: .mute, value: "false"))
            .isAllowed(token: token, in: snapshot))

        let slot = NotchiIslandActionLink(token: token, change: .init(setting: .notchSlot, value: "codex", target: "left"))
        XCTAssertEqual(NotchiIslandActionLink(url: slot.url)?.change, slot.change)
        XCTAssertTrue(slot.isAllowed(token: token, in: store.islandSnapshot(selection: .slots(.left))))
        XCTAssertFalse(slot.isAllowed(token: token, in: store.islandSnapshot(selection: .slots(.right))))

        let session = store.process(makeEvent(sessionId: "island-action", event: .userPromptSubmitted, status: "processing"))
        let selection = NotchiIslandSnapshot.Selection.session(session.islandID, fromPage: 0)
        let remove = NotchiIslandActionLink(token: token, change: .init(setting: .dismissSession, value: "",
                                                                      target: session.islandID.uuidString))
        XCTAssertTrue(remove.requiresAuthentication)
        XCTAssertTrue(remove.isAllowed(token: token, in: store.islandSnapshot(selection: selection)))
        XCTAssertFalse(remove.isAllowed(token: token, in: store.islandSnapshot))
        store.dismissSession(session.sessionKey)
        XCTAssertFalse(remove.isAllowed(token: token, in: store.islandSnapshot(selection: selection)))

        for setting: NotchiIslandSettings.Setting in [.showConversation, .provider, .account, .deleteSound, .terminate] {
            XCTAssertTrue(NotchiIslandActionLink(token: token, change: .init(setting: setting, value: ""))
                .requiresAuthentication)
        }
    }

    func testNativeIslandClaudeSelectionNeverFallsBackToADisabledAccount() {
        func account(_ name: String, isDefault: Bool = false) -> ClaudeAccount {
            let directory = URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true)
            return .init(key: directory.path, directory: directory, isDefault: isDefault, name: name,
                         color: .orange, isNotchiEnabled: !isDefault)
        }
        let disabledDefault = account("default", isDefault: true)
        let personal = account("personal")
        let work = account("work")
        XCTAssertEqual(SessionStore.islandClaudeAccount(in: [work], requestedID: "all", sessionAccountID: nil), work)
        XCTAssertEqual(SessionStore.islandClaudeAccount(in: [work], requestedID: disabledDefault.nativeIslandID, sessionAccountID: nil), work)
        XCTAssertEqual(SessionStore.islandClaudeAccount(in: [personal, work], requestedID: nil, sessionAccountID: work.nativeIslandID), work)
        XCTAssertNil(SessionStore.islandClaudeAccount(in: [personal, work], requestedID: "all", sessionAccountID: work.nativeIslandID))
    }

    func testNativeIslandUsagePreservesSelectedDateAndPartialCombinedTotals() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let first = Date(timeIntervalSince1970: 1_795_996_800)
        let second = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: first))
        let third = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: second))
        let claudeDay = DailyCostReport.dayKey(first, calendar: calendar)
        let codexDay = DailyCostReport.dayKey(second, calendar: calendar)
        let claudeAccounts: [DayModelBuckets] = [
            [claudeDay: ["claude-one": .init(input: 20, costNanos: 2_000_000_000, requestCount: 1, pricedCount: 1)]],
            [claudeDay: ["claude-unknown": .init(input: 100, requestCount: 1)]],
        ]
        let sources: [(CostProvider, DayModelBuckets)] = [
            (.claude, DailyCostReport.merged(claudeAccounts)),
            (.codex, [codexDay: ["codex-one": .init(input: 30, costNanos: 3_000_000_000, requestCount: 1, pricedCount: 1)]]),
        ]
        let report = DailyCostReport.combinedAcrossProviders(sources, windowStart: first, today: second, calendar: calendar)
        let selection = NotchiIslandUsage.Cost.dayID(second)
        let series = Dictionary(uniqueKeysWithValues: CostProvider.allCases.enumerated().map { ($0.element.rawValue, $0.offset) })
        let value = NotchiIslandUsage.Cost(report: report, day: selection, series: series)
        XCTAssertEqual(value.windowUSD, 5)
        XCTAssertEqual(value.windowTokens, 150)
        XCTAssertEqual(value.dayID(at: 1, calendar: calendar), selection)
        XCTAssertEqual(value.selectedDay?.index, 1)
        XCTAssertEqual(value.selectedDay?.costUSD, 3)
        XCTAssertEqual(value.selectedDay?.partial, false)
        XCTAssertTrue(value.partial)
        XCTAssertEqual(value.bars, [[67, 0, 0], [0, 100, 0]])

        let rolled = DailyCostReport.combinedAcrossProviders(sources, windowStart: second, today: third, calendar: calendar)
        let next = NotchiIslandUsage.Cost(report: rolled, day: selection)
        XCTAssertEqual(next.selectedDay?.index, 0)
        XCTAssertEqual(next.selectedDay?.date, second)
    }

    func testNativeIslandClaudeExtraUsageKeepsTheAmountsAndClampsTheMeter() {
        let service = ClaudeUsageService.shared
        let previous = service.currentExtraUsage
        defer { service.currentExtraUsage = previous }
        service.currentExtraUsage = ExtraUsage(isEnabled: true, monthlyLimit: 2_000, usedCredits: 2_400, utilization: nil)
        let usage = SessionStore.shared.islandUsage(for: nil, provider: .claude, account: nil, day: nil)
        XCTAssertEqual(usage.extraUsedUSD, 24)
        XCTAssertEqual(usage.extraLimitUSD, 20)
        XCTAssertEqual(usage.extraPercent, 100)
    }

    func testNativeIslandKeepsClaudeConnectionPageWhenOnlyCodexHasQuota() {
        let stored = CodexUsageService.shared.currentUsage
        let usageEnabled = AppSettings.isUsageEnabled
        defer {
            CodexUsageService.shared.currentUsage = stored
            AppSettings.isUsageEnabled = usageEnabled
        }
        CodexUsageService.shared.currentUsage = .init(utilization: 42, resetDate: nil)
        AppSettings.isUsageEnabled = true
        let store = SessionStore.shared

        let codex = store.islandUsage(for: nil, provider: .codex, account: nil, day: nil)
        XCTAssertTrue(codex.providers.contains(.claude))
        XCTAssertEqual(codex.periods.first?.percent, 42)
        let claude = store.islandUsage(for: nil, provider: .claude, account: nil, day: nil)
        XCTAssertEqual(claude.provider, .claude)
        XCTAssertEqual(claude.claudeConnection?.action?.setting, .connectUsage)
        let devin = SessionData(sessionId: "devin-without-usage", provider: .devin, cwd: "/tmp")
        let generic = store.islandUsage(for: devin, provider: nil, account: nil, day: nil)
        XCTAssertEqual(generic.provider, .codex)
    }

    func testNativeIslandClaudeConnectionUsesTheSelectedAccountAndHidesActionsWhileLoading() {
        let service = ClaudeUsageService(dependencies: .live)
        let accountID = "test-claude-account"
        service.error = "Claude authentication needs attention."
        service.recoveryAction = .reconnect
        let reconnect = SessionStore.islandClaudeConnection(service, accountID: accountID)
        XCTAssertEqual(reconnect?.message, service.error)
        XCTAssertEqual(reconnect?.action, .init(setting: .connectUsage, value: "", target: accountID))

        service.error = nil
        service.statusMessage = "Stale usage"
        service.recoveryAction = .retry
        let retry = SessionStore.islandClaudeConnection(service, accountID: accountID)
        XCTAssertEqual(retry?.message, service.statusMessage)
        XCTAssertEqual(retry?.action, .init(setting: .retryUsage, value: "", target: accountID))

        service.recoveryAction = .waitForClaudeCode
        let wait = SessionStore.islandClaudeConnection(service, accountID: accountID)
        XCTAssertEqual(wait?.message, service.statusMessage)
        XCTAssertNil(wait?.action)

        service.isLoading = true
        let loading = SessionStore.islandClaudeConnection(service, accountID: accountID)
        XCTAssertNotNil(loading?.message)
        XCTAssertNil(loading?.action)
    }

    #if canImport(ActivityKit, _version: 313.3.7)
    @available(macOS 27.3, *)
    func testNativeIslandUsageKeepsTheChartAndBreakdownWhenSubtitlesExceedTheBudget() throws {
        let model = String(repeating: "\u{0001}", count: 32)
        let providers = AgentProvider.allCases
        let colors = ClaudeAccountColor.allCases.map(\.rawValue)
        let palette = colors + [AgentProvider.codex.rawValue, AgentProvider.devin.rawValue]
        let balances = providers.map {
            NotchiIslandUsage.ProviderTotal(id: $0, costUSD: 12_345.67, tokens: 1_234_567, topModel: model)
        }
        let totals = (0..<3).map {
            NotchiIslandUsage.AccountBreakdown.Total(
                id: String(repeating: "\($0 + 1)", count: 64), title: String(repeating: "\u{1F680}", count: 28),
                tint: colors[$0], costUSD: 67_890.12, tokens: 7_654_321, topModel: model
            )
        }
        let date = Date(timeIntervalSince1970: 1_795_996_800)
        let cost = NotchiIslandUsage.Cost(
            todayUSD: 110.29, todayTokens: 1_234_567, windowUSD: 12_345.67, windowTokens: 7_654_321,
            topModel: model, partial: true, firstDay: date,
            bars: Array(repeating: Array(repeating: 12, count: palette.count), count: 30),
            selectedDay: .init(index: 0, date: date, costUSD: 78.12, tokens: 648_128, topModel: model, partial: true)
        )
        let store = SessionStore.shared
        for provider in [AgentProvider.claude, .codex] {
            _ = store.process(makeEvent(sessionId: "island-\(provider.rawValue)", provider: provider,
                                        event: .userPromptSubmitted, status: "processing"))
        }
        let prefs = NotchiIslandSnapshot.Appearance(left: .claude, right: .codex, showsUsage: true, showsConversation: false)
        var snapshot = store.islandSnapshot(selection: .usage(fromPage: 0), preferences: prefs)
        snapshot.usageReturnsToSettings = true
        snapshot.usage = .init(
            provider: nil, providers: providers, hasCombined: true, account: nil, cost: cost,
            isScanning: false, periods: [], extraUsedUSD: nil, extraLimitUSD: nil, extraRemainingUSD: nil,
            noSpendingCap: false, stalePlan: false, planName: nil, providerTotals: balances, chartPalette: palette,
            canSplitClaudeAccounts: true, accountBreakdown: .init(page: 1, pageCount: 2, totals: totals)
        )
        let attributes = NotchiActivityAttributes(supportsActions: true)
        var normal = snapshot
        normal.usage?.accountBreakdown = nil
        XCTAssertTrue(attributes.fitsContentBudget(normal))
        XCTAssertEqual(attributes.fittingContent(normal), normal)
        XCTAssertFalse(attributes.fitsContentBudget(snapshot))
        let fitted = try XCTUnwrap(attributes.fittingContent(snapshot))
        XCTAssertTrue(attributes.fitsContentBudget(fitted))
        XCTAssertEqual(fitted.leading, snapshot.leading)
        XCTAssertEqual(fitted.trailing, snapshot.trailing)
        XCTAssertEqual(fitted.usageReturnsToSettings, true)
        XCTAssertEqual(fitted.usage?.cost, cost)
        XCTAssertEqual(fitted.usage?.chartPalette, palette)
        XCTAssertEqual(fitted.usage?.routeAccount, NotchiIslandUsage.splitClaudeAccountsID)
        XCTAssertEqual(fitted.usage?.accountBreakdown?.page, 1)
        XCTAssertEqual(fitted.usage?.accountBreakdown?.totals.map(\.id), totals.map(\.id))
        XCTAssertEqual(fitted.usage?.accountBreakdown?.totals.map(\.costUSD), totals.map(\.costUSD))
        XCTAssertTrue(fitted.usage?.accountBreakdown?.totals.allSatisfy { $0.topModel == nil } == true)
        XCTAssertEqual(fitted.usage?.providerTotals?.map(\.costUSD), balances.map(\.costUSD))
        XCTAssertTrue(fitted.usage?.providerTotals?.allSatisfy { $0.topModel == nil } == true)
        XCTAssertEqual(attributes.fittingContent(fitted), fitted)
    }
    #endif

    func testNativeIslandCanRouteSettingsWithoutAVisibleSessionOrQuota() {
        let prefs = NotchiIslandSnapshot.Appearance(left: .nothing, right: .nothing, showsUsage: false, showsConversation: false)
        let store = SessionStore.shared
        var snapshot = store.islandSnapshot(selection: .settings(.root, index: 0), preferences: prefs)
        snapshot.settings = NotchiIslandPreferences().snapshot(page: .root, index: 0, appearance: prefs)
        XCTAssertFalse(snapshot.canPresent)
        XCTAssertTrue(snapshot.keepsActivity)
        XCTAssertEqual(snapshot.compactRoute, .settings())
        XCTAssertEqual(snapshot.settings?.rows.count, 5)
        XCTAssertNil(snapshot.conversation)

        let slots = store.islandSnapshot(selection: .slots(.left), preferences: prefs)
        XCTAssertFalse(slots.canPresent)
        XCTAssertTrue(slots.keepsActivity)
        XCTAssertEqual(slots.compactRoute, .slots(.left))
    }

    func testNativeIslandManualEmptyStartIsTransientAndEndsAfterRealContentDisappears() {
        let store = SessionStore.shared
        let prefs = NotchiIslandSnapshot.Appearance(left: .nothing, right: .nothing, showsUsage: false, showsConversation: false)
        let empty = store.islandSnapshot(selection: .overview(page: 0), preferences: prefs)
        XCTAssertFalse(empty.canPresent)
        XCTAssertFalse(empty.keepsActivity)
        var preview = IslandActivityLifetime(startingWith: empty)
        XCTAssertTrue(preview.isTransient)
        XCTAssertTrue(preview.keepsActivity(for: empty))

        let session = store.process(makeEvent(sessionId: "manual-empty", event: .userPromptSubmitted, status: "processing"))
        let populated = store.islandSnapshot(selection: .overview(page: 0), preferences: prefs)
        var standard = IslandActivityLifetime(startingWith: populated)
        XCTAssertFalse(standard.isTransient)
        XCTAssertTrue(preview.keepsActivity(for: populated))
        XCTAssertTrue(standard.keepsActivity(for: populated))

        store.dismissSession(session.sessionKey)
        let cleared = store.islandSnapshot(selection: .overview(page: 0), preferences: prefs)
        XCTAssertFalse(preview.keepsActivity(for: cleared))
        XCTAssertFalse(standard.keepsActivity(for: cleared))
    }

    func testNativeIslandDisplayOptionsReflectPreferencesAndLinkToTheDashboard() {
        let preferences = NotchiIslandSnapshot.Appearance(
            left: .ring, right: .latest, showsUsage: true, showsConversation: false,
            showsScene: false, showsIdleSprite: true, showsGit: true, usagePeriod: "weekly", panelSize: "large"
        )
        let settings = NotchiIslandPreferences()
        let display = settings.snapshot(page: .displayOptions, index: 0, appearance: preferences)
        XCTAssertEqual(display.rows.compactMap(\.change?.setting), [.showTerrain, .showIdleSprite, .showGit, .showConversation, .showUsage])
        XCTAssertEqual(display.rows.compactMap(\.selected), [false, true, true, false, true])
        let usagePeriod = settings.snapshot(page: .usagePeriod, index: 0, appearance: preferences)
        XCTAssertEqual(usagePeriod.rows.first(where: { $0.selected == true })?.change?.value, "weekly")
        let root = settings.snapshot(page: .root, index: 0, appearance: preferences)
        XCTAssertTrue(root.rows.contains { $0.link == NotchiIslandRoute.usageFromSettings.url })
        let sizes = settings.snapshot(page: .panelSize, index: 0, appearance: preferences)
        XCTAssertEqual(sizes.rows.first(where: { $0.selected == true })?.change?.value, ExpandedPanelScale.large.rawValue)
        XCTAssertEqual(SessionStore.shared.islandSnapshot(selection: .appearance, preferences: preferences).largeContent, true)
    }

    func testNativeIslandCountsIdleSessionsUntilTheyEndOrAreDismissed() {
        let store = SessionStore.shared
        XCTAssertEqual(store.islandSnapshot.sessionCount, 0)
        _ = store.process(makeEvent(sessionId: "first", event: .userPromptSubmitted, status: "processing"))
        XCTAssertEqual(store.islandSnapshot.sessionCount, 1)
        let second = store.process(makeEvent(
            sessionId: "second",
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing"
        ))
        XCTAssertEqual(store.islandSnapshot.sessionCount, 2)

        _ = store.process(makeEvent(sessionId: "first", event: .stop, status: "waiting_for_input"))
        XCTAssertEqual(store.islandSnapshot.sessionCount, 2)
        store.dismissSession(second.sessionKey)
        XCTAssertEqual(store.islandSnapshot.sessionCount, 1)
        XCTAssertEqual(store.islandSnapshot.phase, .idle)

        _ = store.process(makeEvent(sessionId: "first", event: .sessionEnded, status: "ended"))
        XCTAssertEqual(store.islandSnapshot.sessionCount, 0)
    }

    func testProcessingACodexEventRecordsCodexAsTheLastUsedProvider() {
        let expectedProviders: [AgentProvider] = [.codex]
        var recordedProviders: [AgentProvider] = []
        SessionStore.shared.setLastUsedProviderRecorderForTesting { recordedProviders.append($0) }

        _ = SessionStore.shared.process(
            makeEvent(sessionId: "last-used-codex", provider: .codex, event: .sessionStarted, status: "waiting_for_input")
        )

        XCTAssertEqual(recordedProviders, expectedProviders)
    }

    func testCodexPermissionModeComesFromRolloutNotHookPayload() async throws {
        let rollout = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStoreCodexMode-\(UUID().uuidString).jsonl")
        try #"{"type":"turn_context","payload":{"approval_policy":"on-request","sandbox_policy":{"type":"read-only"}}}"#
            .appending("\n")
            .write(to: rollout, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: rollout) }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "codex-mode-\(UUID().uuidString)",
            provider: .codex,
            transcriptPath: rollout.path,
            event: .userPromptSubmitted,
            status: "processing",
            permissionMode: "default"
        ))

        XCTAssertEqual(session.permissionMode, "default", "hook payload mode must not be applied for Codex")

        for _ in 0..<100 where session.permissionMode == "default" {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.permissionMode, CodexPermissionMode.readOnly)
        XCTAssertEqual(session.currentModeDisplay, "Read Only")
    }

    func testStaleCodexPermissionModeScanDoesNotOverwriteNewerResult() async throws {
        let store = SessionStore.shared
        store.setCodexPermissionModeResolverForTesting { transcriptPath in
            if transcriptPath.hasSuffix("slow.jsonl") {
                Thread.sleep(forTimeInterval: 0.3)
                return CodexPermissionMode.readOnly
            }
            return CodexPermissionMode.fullAccess
        }
        let sessionId = "codex-stale-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/\(sessionId)/slow.jsonl",
            event: .userPromptSubmitted,
            status: "processing"
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/\(sessionId)/fast.jsonl",
            event: .stop,
            status: "waiting_for_input"
        ))

        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(session.permissionMode, CodexPermissionMode.fullAccess)
    }

    func testSwitchingBranchClearsPullRequestWhileLookupIsPending() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePRSwitch-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/a\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let prForA = GitPullRequest(number: 7, url: "https://github.com/sk-ruban/notchi/pull/7")
        SessionStore.shared.setGitPullRequestResolverForTesting { branch, _ in
            branch == "feat/a" ? .resolved(prForA) : .pending
        }

        let sessionId = "pr-switch-\(UUID().uuidString)"
        let session = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))
        for _ in 0..<100 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, prForA)

        try "ref: refs/heads/feat/b\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .stop,
            status: "waiting_for_input"
        ))
        for _ in 0..<100 where session.gitBranch != "feat/b" {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitBranch, "feat/b")
        XCTAssertNil(session.gitPullRequest, "old branch's PR must not stay paired with the new branch")
    }

    func testSlowLookupStillPublishesWhenALaterEventArrivesFirst() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePRRace-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/race\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let pr = GitPullRequest(number: 9, url: "https://github.com/sk-ruban/notchi/pull/9")
        let firstLookup = FirstCallGate()
        SessionStore.shared.setGitPullRequestResolverForTesting { _, _ in
            if firstLookup.claim() {
                Thread.sleep(forTimeInterval: 0.2)
                return .resolved(pr)
            }
            return .pending
        }

        let sessionId = "pr-race-\(UUID().uuidString)"
        let session = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))
        for _ in 0..<100 where !firstLookup.hasClaimed {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(firstLookup.hasClaimed, "the first event's lookup must be in flight before the second event fires")
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .stop,
            status: "waiting_for_input"
        ))

        for _ in 0..<100 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, pr, "slow lookup must publish even after a later event bumped the generation")
    }

    func testPushLikeToolCommandsInvalidateThePullRequestCache() {
        let invalidated = InvalidationRecorder()
        SessionStore.shared.setGitPullRequestCacheInvalidatorForTesting { cwd in
            invalidated.record(cwd)
        }
        let sessionId = "pr-invalidate-\(UUID().uuidString)"

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolInput: ["command": AnyCodable("git push -u origin feat/x && gh pr create")]
        ))
        XCTAssertEqual(invalidated.values, ["/repo"])

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolInput: ["command": AnyCodable("git status")]
        ))
        XCTAssertEqual(invalidated.values, ["/repo"], "a read-only command must not invalidate")
    }

    func testCodexStylePushInvalidatesViaPreToolUseCommandAndPostToolUseCompletion() {
        let invalidated = InvalidationRecorder()
        SessionStore.shared.setGitPullRequestCacheInvalidatorForTesting { cwd in
            invalidated.record(cwd)
        }
        let sessionId = "pr-armed-\(UUID().uuidString)"

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .preToolUse,
            status: "processing",
            tool: "shell",
            toolInput: ["command": AnyCodable("git push origin feat/x")]
        ))
        XCTAssertEqual(invalidated.values, [], "invalidation must wait until the command finished")

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell"
        ))
        XCTAssertEqual(invalidated.values, ["/repo"])

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell"
        ))
        XCTAssertEqual(invalidated.values, ["/repo"], "the armed invalidation must fire only once")
    }

    func testUnrelatedOverlappingCompletionDoesNotConsumeThePushInvalidation() {
        let invalidated = InvalidationRecorder()
        SessionStore.shared.setGitPullRequestCacheInvalidatorForTesting { cwd in
            invalidated.record(cwd)
        }
        let sessionId = "pr-overlap-\(UUID().uuidString)"

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .preToolUse,
            status: "processing",
            tool: "shell",
            toolUseId: "push-call",
            toolInput: ["command": AnyCodable("git push origin feat/x")]
        ))
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell",
            toolUseId: "unrelated-call"
        ))
        XCTAssertEqual(invalidated.values, [], "an unrelated completion must not consume the push arm")

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell",
            toolUseId: "push-call"
        ))
        XCTAssertEqual(invalidated.values, ["/repo"], "the push completion itself must invalidate")
    }

    func testCommandLikelyChangedPullRequestsMatchesPushAndGhPrOnly() {
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git push origin main"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git   push"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git -C /repo push"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git --no-pager push --force-with-lease"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("cd /repo && git push"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("gh pr merge 118 --rebase"))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("git pull --rebase"))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("gh project list"))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("echo \"git push\""))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("echo pushed"))
    }

    func testPeriodicSweepPicksUpANewPullRequestWithoutFurtherEvents() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePRSweep-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/sweep\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let pr = GitPullRequest(number: 118, url: "https://github.com/sk-ruban/notchi/pull/118")
        let lookupCount = Counter()
        SessionStore.shared.setGitRefreshIntervalForTesting(.milliseconds(50))
        SessionStore.shared.setGitPullRequestResolverForTesting { _, _ in
            lookupCount.increment()
            return .resolved(lookupCount.value >= 2 ? pr : nil)
        }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "pr-sweep-\(UUID().uuidString)",
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))

        for _ in 0..<200 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, pr, "the periodic sweep must publish a PR that appears after the last event")
        XCTAssertGreaterThanOrEqual(lookupCount.value, 2)
    }

    func testGitPullRequestIsResolvedForTheSessionBranch() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePR-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/pr-label\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let expected = GitPullRequest(number: 116, url: "https://github.com/sk-ruban/notchi/pull/116")
        SessionStore.shared.setGitPullRequestResolverForTesting { branch, _ in
            .resolved(branch == "feat/pr-label" ? expected : nil)
        }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "pr-label-\(UUID().uuidString)",
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))

        for _ in 0..<100 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, expected)
        XCTAssertEqual(session.gitBranch, "feat/pr-label")
    }

    func testGitBranchIsResolvedOffMainActorAfterProcessingEvent() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStoreGitBranch-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/async-branch\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "git-branch-\(UUID().uuidString)",
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))

        XCTAssertNil(session.gitBranch, "branch must not be read synchronously on the main actor")

        for _ in 0..<100 where session.gitBranch == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitBranch, "feat/async-branch")
    }

    func testUserPromptSubmitClearsPreviousTurnToolEventsAndAssistantMessages() {
        let sessionId = "turn-reset-\(UUID().uuidString)"
        let store = SessionStore.shared

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "first"
        ))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "processing",
            tool: "Read",
            toolUseId: "tool-1"
        ))
        session.recordAssistantMessages([
            AssistantMessage(id: UUID().uuidString, text: "Old reply", timestamp: Date())
        ])

        XCTAssertEqual(session.recentEvents.count, 1)
        XCTAssertEqual(session.recentAssistantMessages.count, 1)

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second"
        ))

        XCTAssertTrue(session.recentEvents.isEmpty)
        XCTAssertTrue(session.recentAssistantMessages.isEmpty)
        XCTAssertEqual(session.lastUserPrompt, "second")
        XCTAssertFalse(session.lastUserPromptHasAttachments)
    }

    func testSubagentStopLeavesTheWorkingParentWorkingAndProcessing() {
        let sessionId = "subagent-stop-working-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "explore the codebase"
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "Agent",
            toolUseId: "agent-1"
        ))

        _ = store.process(makeEvent(sessionId: sessionId, event: .subagentStop, status: "waiting_for_input"))

        XCTAssertEqual(session.task, .working)
        XCTAssertTrue(session.isProcessing)
    }

    func testSubagentStopKeepsTheParentsPendingPermissionRequest() async {
        let sessionId = "subagent-stop-permission-\(UUID().uuidString)"
        let store = SessionStore.shared
        let broker = HookInteractionResponseBroker.shared
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("rm -rf build")],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            broker.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        // A parallel subagent finishing must not dismiss another agent's permission card.
        _ = store.process(makeEvent(sessionId: sessionId, event: .subagentStop, status: "waiting_for_input"))
        let stillWaiting = broker.isWaitingForResponse(requestId: requestId)
        broker.abandonWait(requestId: requestId)
        _ = await responseTask.value

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, 1)
        XCTAssertTrue(stillWaiting)
    }

    func testTaskNotificationPromptKeepsTheActivityFeedAndARunningSubagentsCard() {
        let sessionId = "task-notification-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedFeedCount = 1
        let expectedQuestionCount = 1
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "Read",
            toolUseId: "tool-read"
        ))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        // Claude wakes the parent with this injected prompt when another background subagent finishes.
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: Self.taskNotificationPrompt
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.recentEvents.count, expectedFeedCount)
        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
    }

    func testTaskNotificationPromptKeepsARunningSubagentsHookWaiting() async {
        let sessionId = "task-notification-wait-\(UUID().uuidString)"
        let store = SessionStore.shared
        let broker = HookInteractionResponseBroker.shared
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("touch marker.txt")],
            interactionRequestId: requestId,
            agentId: "agent-1",
            agentType: "Explore"
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            broker.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: Self.taskNotificationPrompt
        ))
        let stillWaiting = broker.isWaitingForResponse(requestId: requestId)
        broker.abandonWait(requestId: requestId)
        _ = await responseTask.value

        XCTAssertTrue(stillWaiting)
    }

    func testTaskNotificationPromptClearsTheParentsOwnLeftoverCard() {
        let sessionId = "task-notification-own-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: ["command": AnyCodable("rm -rf build")]
        ))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: Self.taskNotificationPrompt
        ))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    private static let taskNotificationPrompt = "<task-notification>\n<task-id>a925e7f0f08007ab6</task-id>\n</task-notification>"

    // MARK: - Subagents

    func testSubagentToolUseLeavesAnIdleParentIdleAndLandsInItsOwnActivity() {
        let sessionId = "subagent-idle-parent-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedTools: [String?] = ["Bash"]
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .preToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertEqual(session.task, .idle)
        XCTAssertFalse(session.isProcessing)
        XCTAssertTrue(session.recentEvents.isEmpty)
        XCTAssertEqual(session.subagents["agent-1"]?.events.map(\.tool), expectedTools)
    }

    func testSubagentStartTakesTheDescriptionOfTheOldestAgentCallOfItsType() {
        let sessionId = "subagent-fifo-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedExploreDescription = "Count txt files"
        let expectedGeneralDescription = "Make marker file"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-3", type: "general-purpose", description: "Make marker file"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-gp", agentType: "general-purpose"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-gp"]?.description, expectedGeneralDescription)
        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedExploreDescription)
    }

    func testAgentResultCorrectsADescriptionMatchedByOrder() {
        let sessionId = "subagent-relabel-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count md files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        // The second call's subagent starts first, so matching by order gives it the first call's description.
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        _ = store.process(agentCall(sessionId: sessionId, event: .postToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files", spawnedAgentId: "agent-2"))

        XCTAssertEqual(session.subagents["agent-2"]?.description, expectedDescription)
    }

    func testAgentResultArrivingBeforeItsStartEventLabelsTheSubagent() {
        let sessionId = "subagent-early-result-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count md files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .postToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files", spawnedAgentId: "agent-2"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        XCTAssertEqual(session.subagents["agent-2"]?.description, expectedDescription)
    }

    func testSubagentPermissionRequestPutsTheAgentLabelOnTheCard() {
        let sessionId = "subagent-permission-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedHeader = "Explore · Find auth handlers"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Find auth handlers"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.subagents["agent-1"]?.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.first?.header, expectedHeader)
    }

    func testAnsweredSubagentPermissionReturnsAWorkingParentToWorking() {
        let sessionId = "subagent-answered-working-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testAnsweredBackgroundSubagentPermissionReturnsAnIdleParentToIdle() {
        let sessionId = "subagent-answered-idle-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .idle)
    }

    func testParentToolUseKeepsASubagentsPermissionCardAndKeepsWaiting() {
        let sessionId = "subagent-card-parent-tool-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedQuestionCount = 1
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(makeEvent(sessionId: sessionId, event: .preToolUse, status: "running_tool", tool: "Read", toolUseId: "parent-read"))

        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
        XCTAssertEqual(session.task, .waiting)
    }

    func testHandoffKeepsPermissionCardWithItsSubagent() {
        let sessionId = "subagent-permission-handoff-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            interactionRequestId: "permission-request",
            agentId: "agent-1"
        ))
        XCTAssertNotNil(session.pendingQuestionResponseContext)

        store.handoffPendingPromptsToClient()
        _ = store.process(makeEvent(sessionId: sessionId, event: .preToolUse, status: "running_tool", tool: "Read"))

        XCTAssertNil(session.pendingQuestionResponseContext)
        XCTAssertTrue(session.isPendingQuestion(ownedBy: "agent-1"))
    }

    func testStopKeepsTheCardOfABackgroundSubagentThatIsStillRunning() {
        let sessionId = "subagent-card-stop-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedQuestionCount = 1
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .stop,
            status: "waiting_for_input",
            runningSubagents: [RunningSubagent(id: "agent-1", agentType: "Explore", description: nil)]
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
    }

    func testStopKeepsOnlyTheReportedSubagentsAndAddsOnesNeverSeenStarting() {
        let sessionId = "subagent-reconcile-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedIds: Set<String> = ["agent-2", "agent-3"]
        let expectedLateDescription = "Started before notchi"
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .stop,
            status: "waiting_for_input",
            runningSubagents: [
                RunningSubagent(id: "agent-2", agentType: "Explore", description: nil),
                RunningSubagent(id: "agent-3", agentType: "general-purpose", description: "Started before notchi"),
            ]
        ))

        XCTAssertEqual(Set(session.subagents.keys), expectedIds)
        XCTAssertEqual(session.subagents["agent-3"]?.description, expectedLateDescription)
    }

    func testSubagentStopRemovesTheSubagentAndTheCardItWasWaitingOn() {
        let sessionId = "subagent-stop-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        XCTAssertEqual(session.task, .working)
        XCTAssertTrue(session.subagents.isEmpty)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testLateToolEventAfterSubagentStopDoesNotBringTheSubagentBack() {
        let sessionId = "subagent-late-event-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .preToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testParentToolUseSettlesACardWhoseSubagentWasCleared() {
        let sessionId = "subagent-orphan-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))
        // An interrupt or a long sleep drops subagents without their SubagentStop.
        session.clearSubagents()

        _ = store.process(makeEvent(sessionId: sessionId, event: .preToolUse, status: "running_tool", tool: "Read", toolUseId: "parent-read"))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testDenyingABackgroundSubagentsCardInNotchiLeavesTheIdleParentIdle() async {
        let sessionId = "subagent-notchi-deny-\(UUID().uuidString)"
        let store = SessionStore.shared
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("touch marker.txt")],
            interactionRequestId: requestId,
            agentId: "agent-1",
            agentType: "Explore"
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        store.cancelPendingQuestion(in: session.sessionKey)
        _ = await responseTask.value

        XCTAssertEqual(session.task, .idle)
    }

    func testSubagentEventLeavesTheParentsPermissionModeAlone() {
        let sessionId = "subagent-permission-mode-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedMode = "plan"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "go",
            permissionMode: "plan"
        ))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .subagentStarted,
            status: "running_tool",
            permissionMode: "default",
            agentId: "agent-1",
            agentType: "Explore"
        ))

        XCTAssertEqual(session.permissionMode, expectedMode)
    }

    func testSubagentStopLeavesAnotherSubagentsCard() {
        let sessionId = "subagent-stop-other-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedQuestionCount = 1
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-2", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
    }

    func testSubagentContinuedUnderAFinishedIdIsTrackedAgainOnItsStart() {
        let sessionId = "subagent-resumed-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedType = "Explore"
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-1"]?.type, expectedType)
    }

    func testStopStillListingAJustStoppedSubagentDoesNotBringItBack() {
        let sessionId = "subagent-stale-stop-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .stop,
            status: "waiting_for_input",
            runningSubagents: [RunningSubagent(id: "agent-1", agentType: "Explore", description: nil)]
        ))

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testAgentCallWithoutATypeLabelsTheSubagentThatStartsWithTheDefaultType() {
        let sessionId = "subagent-untyped-spawn-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Make marker file"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "Agent",
            toolUseId: "tu-1",
            toolInput: ["description": AnyCodable("Make marker file"), "prompt": AnyCodable("Do it")]
        ))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1", agentType: "general-purpose"))

        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedDescription)
    }

    func testLateToolEventFromAFinishedSubagentLandsInItsOwnActivity() {
        let sessionId = "subagent-late-activity-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedTools: [String?] = ["Bash"]
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .preToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t9"))

        XCTAssertEqual(session.feedSubagent(id: "agent-1")?.events.map(\.tool), expectedTools)
    }

    func testSubagentDroppedByStopStaysGoneAfterALateToolEvent() {
        let sessionId = "subagent-dropped-late-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input", runningSubagents: []))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testCorrectedDescriptionRelabelsTheSubagentsPermissionCard() {
        let sessionId = "subagent-relabel-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedHeader = "Explore · Count md files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-2", tool: "Bash"))

        _ = store.process(agentCall(sessionId: sessionId, event: .postToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files", spawnedAgentId: "agent-2"))

        XCTAssertEqual(session.pendingQuestions.first?.header, expectedHeader)
        XCTAssertEqual(session.pendingQuestions.first?.isPermissionRequest, true)
    }

    func testFinishedSubagentLeavesTheFeedOnTheNextPrompt() {
        let sessionId = "subagent-feed-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedIdsBeforePrompt = ["agent-1"]
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        XCTAssertEqual(session.feedSubagents.map(\.id), expectedIdsBeforePrompt)

        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))

        XCTAssertTrue(session.feedSubagents.isEmpty)
    }

    func testLateToolEventAfterTheNextPromptDoesNotBringAFinishedSubagentBack() {
        let sessionId = "subagent-late-after-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.feedSubagents.isEmpty)
    }

    func testLateToolEventFromASubagentFirstSeenStoppingDoesNotShowItRunning() {
        let sessionId = "subagent-first-seen-stopping-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.feedSubagents.isEmpty)
    }

    func testContinuedSubagentLeavesAPendingAgentCallToTheSubagentItStarts() {
        let sessionId = "subagent-continued-pending-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count md files"
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        XCTAssertEqual(session.subagents["agent-2"]?.description, expectedDescription)
    }

    func testSubagentContinuedAfterANewPromptKeepsItsDescription() {
        let sessionId = "subagent-continued-after-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count txt files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))
        // Another call is pending, which the continued subagent must not take its name from.
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedDescription)
    }

    func testRepeatedStopKeepsTheNameOfASubagentContinuedAfterANewPrompt() {
        let sessionId = "subagent-repeated-stop-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count txt files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedDescription)
    }

    func testSubagentToolUseWakesItsSleepingParentToWorkingDuringItsTurn() {
        let sessionId = "subagent-wakes-parent-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        session.updateTask(.sleeping)

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertEqual(session.task, .working)
    }

    func testSubagentToolUseWakesASleepingParentWithAnOpenQuestionToWaiting() {
        let sessionId = "subagent-wakes-waiting-parent-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: ["command": AnyCodable("rm -rf build")]
        ))
        session.updateTask(.sleeping)

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertEqual(session.task, .waiting)
    }

    func testSubagentSeenOnlyThroughItsToolUseStillAppears() {
        let sessionId = "subagent-mid-run-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedType = "general-purpose"

        let session = store.process(subagentEvent(
            sessionId: sessionId,
            event: .preToolUse,
            agentId: "agent-1",
            agentType: "general-purpose",
            tool: "Bash",
            toolUseId: "t1"
        ))

        XCTAssertEqual(session.subagents["agent-1"]?.type, expectedType)
    }

    func testSubagentStopWakesASleepingParentToIdle() {
        let sessionId = "subagent-stop-sleeping-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        session.updateTask(.sleeping)

        _ = store.process(makeEvent(sessionId: sessionId, event: .subagentStop, status: "waiting_for_input"))

        XCTAssertEqual(session.task, .idle)
    }

    func testHarnessInjectedPromptsKeepThePreviousUserPrompt() {
        let store = SessionStore.shared
        let sessionId = "injected-prompt-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "fix the panel please"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "<task-notification>\n<task-id>abc</task-id>\n</task-notification>"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "[SYSTEM NOTIFICATION - NOT USER INPUT] something finished"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "<agent-message from=\"a8e08302535266089\">\n[Subagent hand-back] report\n</agent-message>"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")
    }

    func testIsHarnessInjectedPromptMatchesMarkersOnlyAtTheStart() {
        XCTAssertTrue(SessionData.isHarnessInjectedPrompt("<task-notification>\nstuff"))
        XCTAssertTrue(SessionData.isHarnessInjectedPrompt("  <system-reminder>\nstuff"))
        XCTAssertTrue(SessionData.isHarnessInjectedPrompt("<agent-message from=\"a8e08302535266089\">\nstuff"))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt("tell me about <task-notification> blocks"))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt("why does it say <agent-message from=\"x\"> here?"))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt(nil))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt("normal prompt"))
    }

    func testLongPromptsAreStoredInFullButTruncatedInTheDisplayTitle() {
        let store = SessionStore.shared
        let longPrompt = String(repeating: "a", count: 500)
        let session = store.process(makeEvent(
            sessionId: "long-prompt-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: longPrompt
        ))

        XCTAssertEqual(session.lastUserPrompt, longPrompt)
        let title = store.displayTitle(for: session)
        XCTAssertTrue(title.hasSuffix("..."))
        XCTAssertLessThan(title.count, 130)
    }

    func testUserPromptSubmitTracksAttachmentStateSeparatelyFromPromptText() {
        let sessionId = "attached-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "testing",
            userPromptHasAttachments: true
        ))

        XCTAssertEqual(session.lastUserPrompt, "testing")
        XCTAssertTrue(session.lastUserPromptHasAttachments)

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "plain",
            userPromptHasAttachments: false
        ))

        XCTAssertEqual(session.lastUserPrompt, "plain")
        XCTAssertFalse(session.lastUserPromptHasAttachments)
    }

    func testAttachmentOnlyUserPromptStillRecordsPromptSubmission() {
        let store = SessionStore.shared

        let session = store.process(makeEvent(
            sessionId: "attachment-only-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: nil,
            userPromptHasAttachments: true
        ))

        XCTAssertNil(session.lastUserPrompt)
        XCTAssertTrue(session.lastUserPromptHasAttachments)
        XCTAssertNotNil(session.promptSubmitTime)
    }

    func testProcessResolvesHostBundleIdentifierOnceForNewProcessId() {
        let store = SessionStore.shared
        var resolvedProcessIds: [pid_t] = []
        store.setHostBundleIdentifierResolverForTesting { processId in
            resolvedProcessIds.append(processId)
            return "com.t3tools.t3code"
        }
        defer { store.resetHostBundleIdentifierResolverForTesting() }
        let sessionId = "host-resolution-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .sessionStarted,
            status: "waiting_for_input",
            codexProcessId: 42
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .stop,
            status: "waiting_for_input",
            codexProcessId: 42
        ))

        XCTAssertEqual(session.hostBundleIdentifier, "com.t3tools.t3code")
        XCTAssertEqual(resolvedProcessIds, [42])
    }

    func testClaudeSessionNameReplacesProjectLabel() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { processId, _, _ in
            processId == 4242 ? "tally-domain-audit" : nil
        }

        let session = store.process(makeEvent(
            sessionId: "claude-name-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "check the audit",
            claudeProcessId: 4242
        ))

        let named = await waitUntil(timeout: 1) { session.claudeSessionName != nil }
        XCTAssertTrue(named)
        XCTAssertEqual(store.displaySessionLabel(for: session), "tally-domain-audit")
        XCTAssertEqual(store.displayTitle(for: session), "tally-domain-audit - check the audit")
    }

    // A session already running when Notchi launches reports its process id only on its next prompt.
    func testClaudeSessionNameIsFoundBySessionIdBeforeTheProcessIdIsKnown() async {
        let store = SessionStore.shared
        let sessionId = "claude-running-\(UUID().uuidString)"
        store.setClaudeSessionNameBySessionIdResolverForTesting { id, _ in
            id == sessionId ? "billing-fix" : nil
        }

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool"
        ))

        let named = await waitUntil(timeout: 1) { session.claudeSessionName != nil }
        XCTAssertTrue(named)
        XCTAssertEqual(store.displaySessionLabel(for: session), "billing-fix")
    }

    func testSessionIdLookupRunsOnceForASession() async {
        let store = SessionStore.shared
        let lookups = Counter()
        store.setClaudeSessionNameBySessionIdResolverForTesting { _, _ in
            lookups.increment()
            return nil
        }
        let sessionId = "claude-unnamed-\(UUID().uuidString)"

        _ = store.process(makeEvent(sessionId: sessionId, event: .preToolUse, status: "running_tool"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .postToolUse, status: "processing"))
        _ = await waitUntil(timeout: 1) { lookups.value >= 1 }
        _ = await waitUntil(timeout: 0.3) { lookups.value > 1 }

        XCTAssertEqual(lookups.value, 1)
    }

    func testClaudeSessionNameIsReadFromTheSessionsOwnAccountDirectory() async {
        let personalAccount = "/Users/someone/.claude-personal"
        let store = SessionStore.shared
        let readDirectories = InvalidationRecorder()
        store.setClaudeSessionNameResolverForTesting { _, _, directory in
            readDirectories.record(directory?.path ?? "<default>")
            return "personal-review"
        }

        let session = store.process(makeEvent(
            sessionId: "claude-account-name-\(UUID().uuidString)",
            transcriptPath: "\(personalAccount)/projects/-tmp/1b2c.jsonl",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4244,
            claudeConfigDir: personalAccount
        ))

        _ = await waitUntil(timeout: 1) { session.claudeSessionName != nil }
        XCTAssertEqual(readDirectories.values, [personalAccount])
    }

    // T3 Code names the thread shortly after the reply ends; the re-check must wait for that.
    private static let threadNamedAfterReplyEnd: Duration = .milliseconds(100)
    private static let testNameRecheckDelay: Duration = .milliseconds(300)

    func testClaudeSessionNameSetShortlyAfterAReplyShowsOnceTheRecheckRuns() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameRecheckDelayForTesting(Self.testNameRecheckDelay)
        let threadNamed = Counter()
        store.setClaudeSessionNameResolverForTesting { _, _, _ in
            threadNamed.value > 0 ? "Test Thread" : nil
        }
        let sessionId = "claude-late-name-\(UUID().uuidString)"
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hey test",
            claudeProcessId: 4245
        ))

        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        try? await Task.sleep(for: Self.threadNamedAfterReplyEnd)
        threadNamed.increment()

        _ = await waitUntil(timeout: 2) { session.claudeSessionName != nil }
        XCTAssertEqual(session.claudeSessionName, "Test Thread")
    }

    func testNamingASessionRenumbersTheRestOfItsProject() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { processId, _, _ in
            processId == 4243 ? "review" : nil
        }

        let named = store.process(makeEvent(
            sessionId: "claude-renumber-1-\(UUID().uuidString)",
            cwd: "/tmp/notchi",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4243
        ))
        let unnamed = store.process(makeEvent(
            sessionId: "claude-renumber-2-\(UUID().uuidString)",
            cwd: "/tmp/notchi",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4244
        ))
        XCTAssertEqual(store.displaySessionLabel(for: unnamed), "notchi #2")

        let didName = await waitUntil(timeout: 1) { named.claudeSessionName != nil }
        XCTAssertTrue(didName)
        XCTAssertEqual(store.displaySessionLabel(for: named), "review")
        XCTAssertEqual(store.displaySessionLabel(for: unnamed), "notchi #1")
    }

    func testClaudeSessionNameClearsWhenLookupStopsReturningIt() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { _, _, _ in "review" }
        let sessionId = "claude-clear-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4245
        ))
        let named = await waitUntil(timeout: 1) { session.claudeSessionName == "review" }
        XCTAssertTrue(named)

        store.setClaudeSessionNameResolverForTesting { _, _, _ in nil }
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "next",
            claudeProcessId: 4245
        ))
        let cleared = await waitUntil(timeout: 1) { session.claudeSessionName == nil }
        XCTAssertTrue(cleared)
    }

    func testDuplicateClaudeSessionNamesKeepNumbers() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { _, _, _ in "review" }

        let first = store.process(makeEvent(
            sessionId: "claude-dup-1-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4246
        ))
        let second = store.process(makeEvent(
            sessionId: "claude-dup-2-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4247
        ))

        let bothNamed = await waitUntil(timeout: 1) {
            first.claudeSessionName != nil && second.claudeSessionName != nil
        }
        XCTAssertTrue(bothNamed)
        XCTAssertEqual(store.displaySessionLabel(for: first), "review #1")
        XCTAssertEqual(store.displaySessionLabel(for: second), "review #2")
    }

    func testStaleClaudeSessionNameLookupDoesNotOverwriteNewerResult() async throws {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { processId, _, _ in
            if processId == 4248 {
                Thread.sleep(forTimeInterval: 0.3)
                return "old-name"
            }
            return "new-name"
        }
        let sessionId = "claude-stale-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4248
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "next",
            claudeProcessId: 4249
        ))

        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(session.claudeSessionName, "new-name")
    }

    func testProcessRejectsProcessIdsThatDoNotFitInPid() {
        let store = SessionStore.shared
        var resolvedProcessIds: [pid_t] = []
        store.setHostBundleIdentifierResolverForTesting { processId in
            resolvedProcessIds.append(processId)
            return "com.t3tools.t3code"
        }
        defer { store.resetHostBundleIdentifierResolverForTesting() }
        let outOfRangeProcessId = Int(Int32.max) + 1

        let codexSession = store.process(makeEvent(
            sessionId: "oversized-codex-pid-\(UUID().uuidString)",
            provider: .codex,
            event: .sessionStarted,
            status: "waiting_for_input",
            codexProcessId: outOfRangeProcessId
        ))
        let claudeSession = store.process(makeEvent(
            sessionId: "oversized-claude-pid-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: outOfRangeProcessId
        ))

        XCTAssertNil(codexSession.codexProcessId)
        XCTAssertNil(claudeSession.claudeProcessId)
        XCTAssertNil(codexSession.hostBundleIdentifier)
        XCTAssertNil(claudeSession.hostBundleIdentifier)
        XCTAssertTrue(resolvedProcessIds.isEmpty)
    }

    func testProcessClearsHostBundleIdentifierWhenNewProcessHasNoSupportedHost() {
        let store = SessionStore.shared
        store.setHostBundleIdentifierResolverForTesting { processId in
            processId == 42 ? "com.t3tools.t3code" : nil
        }
        defer { store.resetHostBundleIdentifierResolverForTesting() }
        let sessionId = "host-migration-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .sessionStarted,
            status: "waiting_for_input",
            codexProcessId: 42
        ))
        XCTAssertEqual(session.hostBundleIdentifier, "com.t3tools.t3code")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .stop,
            status: "waiting_for_input",
            codexProcessId: 43
        ))

        XCTAssertNil(session.hostBundleIdentifier)
    }

    func testUserPromptStoresImageAttachments() {
        let store = SessionStore.shared
        let attachment = UserPromptImageAttachment(
            displayName: "screenshot.png",
            path: "/tmp/screenshot.png"
        )

        let session = store.process(makeEvent(
            sessionId: "image-attachment-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "look at this",
            userPromptHasAttachments: true,
            userPromptImageAttachments: [attachment]
        ))

        XCTAssertEqual(session.lastUserPrompt, "look at this")
        XCTAssertEqual(session.lastUserPromptImageAttachments, [attachment])
    }

    func testPermissionRequestForAskUserQuestionUsesProvidedOptions() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-permission-\(UUID().uuidString)",
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "What do you mean by \"toll permissions prompt\"?",
                        "header": "Intent",
                        "options": [
                            [
                                "label": "Trigger a tool permission prompt",
                                "description": "Run a command that requires your approval",
                            ],
                            [
                                "label": "Configure tool permissions",
                                "description": "Edit Claude settings",
                            ],
                            [
                                "label": "Chat about this",
                            ],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, 1)
        XCTAssertEqual(session.pendingQuestions[0].header, "Intent")
        XCTAssertEqual(
            session.pendingQuestions[0].question,
            "What do you mean by \"toll permissions prompt\"?"
        )
        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            [
                "Trigger a tool permission prompt",
                "Configure tool permissions",
                "Chat about this",
                "Type something",
            ]
        )
        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.description),
            [
                "Run a command that requires your approval",
                "Edit Claude settings",
                nil,
                nil,
            ]
        )
    }

    func testPreToolUseForAskUserQuestionUsesProvidedOptionsAndFreeTextChoice() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-pretool-\(UUID().uuidString)",
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "header": "Path",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, 1)
        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            ["Fast", "Careful", PendingQuestion.freeTextOptionLabel]
        )
    }

    func testAskUserQuestionDoesNotDuplicateProvidedFreeTextOption() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-free-text-dedupe-\(UUID().uuidString)",
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Type something"],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            ["Fast", "Type something"]
        )
    }

    func testAskUserQuestionNormalizesProvidedFreeTextOptionLabel() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-free-text-normalize-\(UUID().uuidString)",
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Type something."],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            ["Fast", PendingQuestion.freeTextOptionLabel]
        )
    }

    func testAgentMovingOnReleasesTheUnansweredPermissionWait() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-answered-in-terminal-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        let releaseDeadline: TimeInterval = 1
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("ls")],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        // The user answered in the terminal, so Claude ran the tool without notchi's reply.
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolUseId: "tool-bash"
        ))
        let released = await waitUntil(timeout: releaseDeadline) {
            !HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        _ = await responseTask.value

        XCTAssertTrue(released)
    }

    func testAbandoningARegisteredRequestBeforeItsWaitStartsEndsTheWaitPromptly() async {
        let broker = HookInteractionResponseBroker.shared
        let requestId = "abandon-before-wait-\(UUID().uuidString)"
        let hookWaitTimeout: TimeInterval = 5
        let releaseDeadline: TimeInterval = 1

        broker.registerRequest(requestId)
        broker.abandonWait(requestId: requestId)
        let waitStartedAt = Date()
        _ = await Task.detached {
            broker.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }.value
        let waitDuration = Date().timeIntervalSince(waitStartedAt)

        XCTAssertLessThan(waitDuration, releaseDeadline)
    }

    func testSubmittingAfterARequestWasAbandonedIsRefused() async {
        let broker = HookInteractionResponseBroker.shared
        let requestId = "submit-after-abandon-\(UUID().uuidString)"
        // Registered but not yet waited on, so only the abandon can make the submit fail.
        broker.registerRequest(requestId)

        broker.abandonWait(requestId: requestId)
        let accepted = broker.submitResponse(Data("{}".utf8), for: requestId)
        _ = await Task.detached { broker.waitForResponse(requestId: requestId, timeout: 1) }.value

        XCTAssertFalse(accepted)
    }

    func testAbandoningAWaitAfterItWasAnsweredStillDeliversTheAnswer() async {
        let broker = HookInteractionResponseBroker.shared
        let requestId = "abandon-after-answer-\(UUID().uuidString)"
        let answer = Data(#"{"decision":"allow"}"#.utf8)
        let responseTask = Task.detached {
            broker.waitForResponse(requestId: requestId, timeout: 1)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            broker.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        broker.submitResponse(answer, for: requestId)
        broker.abandonWait(requestId: requestId)
        let delivered = await responseTask.value

        XCTAssertEqual(delivered, answer)
    }

    func testAnswerPendingQuestionSubmitsClaudePreToolUseResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-answer-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let updatedInput = try XCTUnwrap(hookOutput["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])
        let questions = try XCTUnwrap(updatedInput["questions"] as? [[String: Any]])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(hookOutput["permissionDecision"] as? String, "allow")
        XCTAssertEqual(answers, ["Which path?": "Careful"])
        XCTAssertEqual(questions.first?["question"] as? String, "Which path?")
        XCTAssertEqual((questions.first?["options"] as? [[String: Any]])?.count, 2)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testAnswerPendingQuestionsSubmitsAllAnswersTogether() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-multi-answer-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                    [
                        "question": "Which target?",
                        "options": [
                            ["label": "Production"],
                            ["label": "Staging"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))
        XCTAssertFalse(session.pendingQuestions.isEmpty)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1, 1: 0]
        ))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let updatedInput = try XCTUnwrap(hookOutput["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])
        let questions = try XCTUnwrap(updatedInput["questions"] as? [[String: Any]])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(hookOutput["permissionDecision"] as? String, "allow")
        XCTAssertEqual(answers, [
            "Which path?": "Careful",
            "Which target?": "Production",
        ])
        XCTAssertEqual(questions.count, 2)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testAnswerPendingQuestionsSubmitsCustomTextAnswers() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-custom-answer-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                    [
                        "question": "Which target?",
                        "options": [
                            ["label": "Production"],
                            ["label": "Staging"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1],
            customAnswersByQuestion: [1: "  Local sandbox  "]
        ))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let updatedInput = try XCTUnwrap(hookOutput["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])

        XCTAssertEqual(answers, [
            "Which path?": "Careful",
            "Which target?": "Local sandbox",
        ])
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testCancelPendingQuestionSubmitsClaudePreToolUseDenyResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-cancel-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.cancelPendingQuestion(in: session.sessionKey))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(hookOutput["permissionDecision"] as? String, "deny")
        XCTAssertEqual(hookOutput["permissionDecisionReason"] as? String, "Question canceled by user.")
        XCTAssertNil(hookOutput["updatedInput"])
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testCancelPendingQuestionWithoutResponseContextClearsLocalQuestion() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "permission-question-cancel-\(UUID().uuidString)",
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("sysctl -n hw.ncpu"),
                "description": AnyCodable("Print CPU core count"),
            ]
        ))

        XCTAssertFalse(session.pendingQuestions.isEmpty)
        XCTAssertTrue(store.cancelPendingQuestion(in: session.sessionKey))
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .idle)
    }

    func testCodexPermissionRequestUsesJustificationAsQuestionText() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "codex-permission-question-\(UUID().uuidString)",
            provider: .codex,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("psd"),
                "justification": AnyCodable("Do you want to allow a permission-request test command for `psd` in the current workspace?"),
            ]
        ))

        XCTAssertEqual(
            session.pendingQuestions.first?.question,
            "Do you want to allow a permission-request test command for `psd` in the current workspace?"
        )
        XCTAssertEqual(session.pendingQuestions.first?.options.map(\.label), ["Yes", "No"])
        XCTAssertNil(session.pendingQuestionResponseContext)
    }

    func testAnswerPermissionRequestSubmitsAllowResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-allow-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("npm test"),
                "description": AnyCodable("Run tests"),
            ],
            interactionRequestId: requestId
        ))
        XCTAssertEqual(session.pendingQuestions.first?.options.map(\.label), ["Yes", "No"])

        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 0]
        ))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])
        let updatedInput = try XCTUnwrap(decision["updatedInput"] as? [String: Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PermissionRequest")
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        XCTAssertEqual(updatedInput["command"] as? String, "npm test")
        XCTAssertNil(decision["updatedPermissions"])
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testStalePermissionControlCannotAnswerReplacementRequest() {
        let store = SessionStore.shared
        let broker = HookInteractionResponseBroker.shared
        let oldID = UUID().uuidString
        let newID = UUID().uuidString
        let sessionId = "replaced-permission-\(UUID().uuidString)"

        func permission(_ id: String) -> HookEvent {
            makeEvent(
                sessionId: sessionId,
                event: .permissionRequest,
                status: "waiting_for_input",
                tool: "Bash",
                toolInput: ["command": AnyCodable("true")],
                interactionRequestId: id
            )
        }

        let session = store.process(permission(oldID))
        broker.registerRequest(newID)
        defer { _ = broker.waitForResponse(requestId: newID, timeout: 0) }
        _ = store.process(permission(newID))

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 0],
            matchingRequestID: oldID
        ))
        XCTAssertEqual(session.pendingQuestionResponseContext?.requestId, newID)
        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1],
            matchingRequestID: newID
        ))
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testAnswerPermissionRequestCanSubmitRememberedAllowResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-remember-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("npm test"),
            ],
            permissionSuggestions: [
                AnyCodable([
                    "type": "addRules",
                    "rules": [["toolName": "Bash", "ruleContent": "npm test"]],
                    "behavior": "allow",
                    "destination": "localSettings",
                ]),
            ],
            interactionRequestId: requestId
        ))
        XCTAssertEqual(
            session.pendingQuestions.first?.options.map(\.label),
            ["Yes", "Yes, and don't ask again", "No"]
        )

        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])
        let updatedPermissions = try XCTUnwrap(decision["updatedPermissions"] as? [[String: Any]])
        let permissionUpdate = try XCTUnwrap(updatedPermissions.first)
        let rules = try XCTUnwrap(permissionUpdate["rules"] as? [[String: Any]])

        XCTAssertEqual(decision["behavior"] as? String, "allow")
        XCTAssertEqual(permissionUpdate["destination"] as? String, "localSettings")
        XCTAssertEqual(rules.first?["toolName"] as? String, "Bash")
        XCTAssertEqual(rules.first?["ruleContent"] as? String, "npm test")
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testAnswerPermissionRequestSubmitsDenyResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-deny-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("rm -rf node_modules"),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])

        XCTAssertEqual(decision["behavior"] as? String, "deny")
        XCTAssertEqual(decision["message"] as? String, "User denied this action.")
        XCTAssertEqual(decision["interrupt"] as? Bool, false)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testCancelPendingPermissionRequestSubmitsDenyResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-cancel-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("npm test"),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.cancelPendingQuestion(in: session.sessionKey))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])

        XCTAssertEqual(decision["behavior"] as? String, "deny")
        XCTAssertEqual(decision["message"] as? String, "User denied this action.")
        XCTAssertEqual(decision["interrupt"] as? Bool, false)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testRememberedPermissionResponseRequiresPermissionSuggestion() {
        XCTAssertNil(HookInteractionResponse.makePermissionRequestResponse(
            decision: .allowAndRemember,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolInput: nil,
            permissionSuggestions: nil
        ))
    }

    func testAskUserQuestionPermissionRequestResponseUsesDecisionShapeAndPreservesNulls() throws {
        let responseData = try XCTUnwrap(HookInteractionResponse.makeAskUserQuestionResponse(
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolInput: [
                "metadata": AnyCodable([
                    "nullValue": NSNull(),
                    "list": [NSNull(), "kept"],
                ]),
            ],
            answers: ["Which path?": "Careful"]
        ))
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])
        let updatedInput = try XCTUnwrap(decision["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])
        let metadata = try XCTUnwrap(updatedInput["metadata"] as? [String: Any])
        let list = try XCTUnwrap(metadata["list"] as? [Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PermissionRequest")
        XCTAssertNil(hookOutput["permissionDecision"])
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        XCTAssertEqual(answers, ["Which path?": "Careful"])
        XCTAssertTrue(metadata["nullValue"] is NSNull)
        XCTAssertTrue(list.first is NSNull)
        XCTAssertEqual(list.last as? String, "kept")
    }

    func testAskUserQuestionPermissionRequestCancellationUsesDecisionDenyShape() throws {
        let responseData = try XCTUnwrap(HookInteractionResponse.makeAskUserQuestionCancellationResponse(
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue
        ))
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PermissionRequest")
        XCTAssertNil(hookOutput["permissionDecision"])
        XCTAssertEqual(decision["behavior"] as? String, "deny")
        XCTAssertEqual(decision["message"] as? String, "Question canceled by user.")
        XCTAssertEqual(decision["interrupt"] as? Bool, false)
    }

    func testAnswerPendingQuestionClearsStaleQuestionWhenBrokerAlreadyTimedOut() {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-stale-\(UUID().uuidString)"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: HookInteractionRequest.id(
                provider: .claude,
                rawSessionId: sessionId,
                hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
                toolUseId: "tool-ask"
            )
        ))

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 0]
        ))
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .idle)
    }

    func testFreeTextPendingQuestionOptionDoesNotSubmitResponse() {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-free-text-no-submit-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))
        XCTAssertFalse(session.pendingQuestions.isEmpty)
    }

    func testPreToolUseAskUserQuestionDoesNotProduceInteractionId() throws {
        func envelope(toolUseId: String?) throws -> AgentHookEnvelope {
            var payload: [String: Any] = [
                "provider": "claude",
                "session_id": "ask-user-question-tui-first",
                "cwd": "/tmp",
                "event": "PreToolUse",
                "status": "running_tool",
                "tool": "AskUserQuestion",
                "tool_input": [
                    "questions": [
                        [
                            "question": "Which path?",
                            "options": [["label": "Fast"]],
                        ],
                    ],
                ],
            ]
            if let toolUseId {
                payload["tool_use_id"] = toolUseId
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(AgentHookEnvelope.self, from: data)
        }

        XCTAssertNil(HookInteractionRequest.id(for: try envelope(toolUseId: nil)))
        XCTAssertNil(HookInteractionRequest.id(for: try envelope(toolUseId: "toolu_present")))
    }

    func testPermissionRequestInteractionIdDoesNotRequireToolUseId() throws {
        let payload: [String: Any] = [
            "provider": "claude",
            "session_id": "permission-request-id",
            "cwd": "/tmp",
            "event": "PermissionRequest",
            "status": "waiting_for_input",
            "tool": "Bash",
            "tool_input": [
                "command": "npm test",
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let envelope = try JSONDecoder().decode(AgentHookEnvelope.self, from: data)

        let requestId = try XCTUnwrap(HookInteractionRequest.id(for: envelope))

        XCTAssertTrue(requestId.hasPrefix("claude:permission-request-id:PermissionRequest:"))
    }

    func testDisplaySessionNumbersRenumberAfterDismissal() {
        let store = SessionStore.shared
        let cwd = "/tmp/notchi"

        let first = store.process(makeEvent(
            sessionId: "renumber-1-\(UUID().uuidString)",
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "one"
        ))
        let second = store.process(makeEvent(
            sessionId: "renumber-2-\(UUID().uuidString)",
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "two"
        ))
        let third = store.process(makeEvent(
            sessionId: "renumber-3-\(UUID().uuidString)",
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "three"
        ))

        XCTAssertEqual(store.displaySessionNumber(for: first), 1)
        XCTAssertEqual(store.displaySessionNumber(for: second), 2)
        XCTAssertEqual(store.displaySessionNumber(for: third), 3)

        store.dismissSession(first.sessionKey)
        store.dismissSession(second.sessionKey)

        XCTAssertEqual(store.displaySessionNumber(for: third), 1)
        XCTAssertEqual(store.displaySessionLabel(for: third), "notchi #1")
        XCTAssertEqual(store.displayTitle(for: third), "notchi #1 - three")
    }

    func testMixedProvidersShareProjectNumberingAndAvoidIdentityCollisions() {
        let store = SessionStore.shared
        let cwd = "/tmp/notchi"

        let claude = store.process(makeEvent(
            sessionId: "shared-session",
            provider: .claude,
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "claude"
        ))
        let codex = store.process(makeEvent(
            sessionId: "shared-session",
            provider: .codex,
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "codex"
        ))

        XCTAssertNotEqual(claude.id, codex.id)
        XCTAssertEqual(store.displaySessionNumber(for: claude), 1)
        XCTAssertEqual(store.displaySessionNumber(for: codex), 2)
        XCTAssertEqual(store.displaySessionLabel(for: claude), "notchi #1")
        XCTAssertEqual(store.displaySessionLabel(for: codex), "notchi #2")
        XCTAssertNotNil(store.sessions[claude.sessionKey])
        XCTAssertNotNil(store.sessions[codex.sessionKey])
    }

    func testCodexDisplayTitlePrefersCodexThreadTitle() {
        let store = SessionStore.shared
        store.setCodexMetadataResolverForTesting { transcriptPath in
            transcriptPath == "/tmp/rollout.jsonl"
                ? CodexThreadMetadata(title: "Review uncommitted changes", archived: false)
                : nil
        }

        let session = store.process(makeEvent(
            sessionId: "codex-title-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: "/tmp/rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))

        XCTAssertEqual(session.codexTranscriptPath, "/tmp/rollout.jsonl")
        XCTAssertFalse(session.codexArchived)
        XCTAssertNil(session.codexTitle)

        _ = store.refreshCodexThreadMetadataForTesting()

        XCTAssertEqual(session.codexTitle, "Review uncommitted changes")
        XCTAssertEqual(store.displayTitle(for: session), "notchi #1 - Review uncommitted changes")
    }

    func testRefreshCodexThreadMetadataReturnsArchivedSessionsAndUpdatesTitle() {
        let store = SessionStore.shared
        let transcriptPath = "/tmp/archived-rollout.jsonl"
        store.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Initial title", archived: false)
        }

        let session = store.process(makeEvent(
            sessionId: "codex-archived-title-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))

        store.setCodexMetadataResolverForTesting { path in
            path == transcriptPath
                ? CodexThreadMetadata(title: "Archived title", archived: true)
                : nil
        }

        let archivedSessions = store.refreshCodexThreadMetadataForTesting()

        XCTAssertEqual(archivedSessions.map(\.sessionKey), [session.sessionKey])
        XCTAssertEqual(session.codexTitle, "Archived title")
        XCTAssertTrue(session.codexArchived)
    }

    func testRefreshCodexThreadMetadataReturnsDeletedSessionsOnceThreadAndTranscriptAreGone() {
        let store = SessionStore.shared
        let transcriptPath = "/tmp/deleted-rollout.jsonl"
        store.setCodexTranscriptExistsForTesting { _ in true }
        store.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Deleted chat", archived: false)
        }

        let session = store.process(makeEvent(
            sessionId: "codex-deleted-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))
        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [])

        store.setCodexMetadataResolverForTesting { _ in nil }
        store.setCodexTranscriptExistsForTesting { _ in false }

        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [session.sessionKey])
    }

    func testRefreshCodexThreadMetadataKeepsSessionWhenThreadRowMissingButTranscriptExists() {
        let store = SessionStore.shared
        store.setCodexTranscriptExistsForTesting { _ in true }
        store.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Live chat", archived: false)
        }

        _ = store.process(makeEvent(
            sessionId: "codex-row-missing-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: "/tmp/row-missing-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))
        _ = store.refreshCodexThreadMetadataForTesting()

        store.setCodexMetadataResolverForTesting { _ in nil }

        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [])
    }

    func testRefreshCodexThreadMetadataKeepsUnresolvedNewSessionWithoutTranscript() {
        let store = SessionStore.shared
        store.setCodexTranscriptExistsForTesting { _ in false }
        store.setCodexMetadataResolverForTesting { _ in nil }

        _ = store.process(makeEvent(
            sessionId: "codex-new-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: "/tmp/new-rollout.jsonl",
            event: .sessionStarted,
            status: "waiting_for_input"
        ))

        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [])
    }

    func testCodexThreadMetadataResolverMatchesLiteralRolloutPathFromSQLiteOutput() {
        let separator = "\u{1F}"
        let transcriptPath = "/tmp/notchi'; DROP TABLE threads; --/rollout.jsonl"
        let output = [
            ["other", "/tmp/other.jsonl", "4F74686572", "0"].joined(separator: separator),
            ["thread-1", transcriptPath, "526576696577", "0"].joined(separator: separator),
        ].joined(separator: "\n")

        let metadata = CodexThreadMetadataResolver.metadata(
            fromSQLiteOutput: output,
            matchingTranscriptPath: transcriptPath
        )

        XCTAssertEqual(metadata, CodexThreadMetadata(title: "Review", archived: false))
    }

    func testCodexThreadMetadataResolverFallsBackToThreadIdFromTranscriptFilename() {
        let separator = "\u{1F}"
        let threadId = "123e4567-e89b-12d3-a456-426614174000"
        let transcriptPath = "/tmp/rollout-\(threadId).jsonl"
        let output = [
            threadId,
            "/tmp/renamed-rollout.jsonl",
            "4172636869766564",
            "1",
        ].joined(separator: separator)

        let metadata = CodexThreadMetadataResolver.metadata(
            fromSQLiteOutput: output,
            matchingTranscriptPath: transcriptPath
        )

        XCTAssertEqual(metadata, CodexThreadMetadata(title: "Archived", archived: true))
    }

    func testCodexThreadMetadataResolverQueryFiltersByEscapedRolloutPathAndThreadId() {
        let threadId = "123e4567-e89b-12d3-a456-426614174000"
        let transcriptPath = "/tmp/it's-rollout-\(threadId).jsonl"

        let query = CodexThreadMetadataResolver.threadsQuery(matchingTranscriptPaths: [transcriptPath])

        XCTAssertEqual(
            query,
            "SELECT id, rollout_path, hex(title), archived, hex(name) FROM threads " +
                "WHERE rollout_path IN ('/tmp/it''s-rollout-\(threadId).jsonl') OR id IN ('\(threadId)');"
        )
    }

    func testCodexThreadMetadataResolverQueryWithoutDerivableThreadIdFiltersByPathOnly() {
        let query = CodexThreadMetadataResolver.threadsQuery(matchingTranscriptPaths: ["/tmp/rollout.jsonl"])

        XCTAssertEqual(
            query,
            "SELECT id, rollout_path, hex(title), archived, hex(name) FROM threads " +
                "WHERE rollout_path IN ('/tmp/rollout.jsonl');"
        )
    }

    func testCodexThreadMetadataResolverQueryFiltersAllRequestedPathsInOneStatement() {
        let threadId = "123e4567-e89b-12d3-a456-426614174000"
        let withThreadId = "/tmp/rollout-\(threadId).jsonl"
        let withoutThreadId = "/tmp/plain-rollout.jsonl"

        let query = CodexThreadMetadataResolver.threadsQuery(
            matchingTranscriptPaths: [withThreadId, withoutThreadId]
        )

        XCTAssertEqual(
            query,
            "SELECT id, rollout_path, hex(title), archived, hex(name) FROM threads " +
                "WHERE rollout_path IN ('/tmp/rollout-\(threadId).jsonl', '/tmp/plain-rollout.jsonl') " +
                "OR id IN ('\(threadId)');"
        )
    }

    func testCodexThreadMetadataResolverMatchesMultiplePathsFromSingleSQLiteOutput() {
        let separator = "\u{1F}"
        let reviewPath = "/tmp/review-rollout.jsonl"
        let archivedPath = "/tmp/archived-rollout.jsonl"
        let unmatchedPath = "/tmp/missing-rollout.jsonl"
        let output = [
            ["thread-1", reviewPath, "526576696577", "0"].joined(separator: separator),
            ["thread-2", archivedPath, "4172636869766564", "1"].joined(separator: separator),
        ].joined(separator: "\n")

        let metadataByPath = CodexThreadMetadataResolver.metadata(
            fromSQLiteOutput: output,
            matchingTranscriptPaths: [reviewPath, archivedPath, unmatchedPath]
        )

        XCTAssertEqual(metadataByPath, [
            reviewPath: CodexThreadMetadata(title: "Review", archived: false),
            archivedPath: CodexThreadMetadata(title: "Archived", archived: true),
        ])
    }

    func testCodexThreadMetadataReadsDisplayNameAndSupportsTheOlderSchema() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("state.sqlite")
        let transcript = "/tmp/example-rollout.jsonl"
        let create = """
            CREATE TABLE threads (id TEXT, rollout_path TEXT, title TEXT, archived INTEGER);
            INSERT INTO threads VALUES ('test', '\(transcript)', 'First message', 0);
            SELECT id FROM threads;
            """
        XCTAssertEqual(CodexFileSystem.runSQLite(query: create, databasePath: database.path), "test")
        let old = CodexThreadMetadataResolver.metadata(forTranscriptPaths: [transcript], databaseURL: database)
        XCTAssertEqual(old[transcript], .init(title: "First message", archived: false))

        let name = "A name with 'quotes' \u{56DE}\u{8BDD}"
        let rename = """
            ALTER TABLE threads ADD COLUMN name TEXT;
            UPDATE threads SET name = ' A name with ''quotes'' \u{56DE}\u{8BDD} ';
            SELECT id FROM threads;
            """
        XCTAssertEqual(CodexFileSystem.runSQLite(query: rename, databasePath: database.path), "test")
        let named = CodexThreadMetadataResolver.metadata(forTranscriptPaths: [transcript], databaseURL: database)
        XCTAssertEqual(named[transcript], .init(title: "First message", archived: false, name: name))
    }

    func testRefreshCodexThreadMetadataResolvesAllSessionsInOneBatch() {
        final class BatchRecorder: @unchecked Sendable {
            var batches: [[String]] = []
        }

        let store = SessionStore.shared
        let firstPath = "/tmp/batch-first-rollout.jsonl"
        let secondPath = "/tmp/batch-second-rollout.jsonl"

        let firstSession = store.process(makeEvent(
            sessionId: "codex-batch-first-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: firstPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "first"
        ))
        let secondSession = store.process(makeEvent(
            sessionId: "codex-batch-second-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: secondPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second"
        ))

        let recorder = BatchRecorder()
        store.setCodexMetadataBatchResolverForTesting { transcriptPaths in
            recorder.batches.append(transcriptPaths)
            return [
                firstPath: CodexThreadMetadata(title: "First title", archived: false),
                secondPath: CodexThreadMetadata(title: "Second title", archived: false),
            ]
        }

        _ = store.refreshCodexThreadMetadataForTesting()

        XCTAssertEqual(recorder.batches.count, 1)
        XCTAssertEqual(Set(recorder.batches.first ?? []), [firstPath, secondPath])
        XCTAssertEqual(firstSession.codexTitle, "First title")
        XCTAssertEqual(secondSession.codexTitle, "Second title")
    }

    func testCodexCompactionSignalResolverParsesLatestTokenLimitLogRow() {
        let separator = "\u{1F}"
        let threadId = "11111111-1111-1111-1111-111111111111"
        let timestamp: TimeInterval = 1_775_000_000
        let nanoseconds = 250_000_000
        let body = """
        session_loop{thread_id=thread}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=256300 estimated_token_count=Some(177642) auto_compact_limit=244800 token_limit_reached=true model_needs_follow_up=true has_pending_input=false needs_follow_up=true
        """
        let output = "\(threadId)\(separator)\(Int(timestamp))\(separator)\(nanoseconds)\(separator)\(body)"

        let signal = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)[threadId]

        XCTAssertEqual(signal?.observedAt, Date(timeIntervalSince1970: timestamp + 0.25))
        XCTAssertEqual(signal?.totalUsageTokens, 256300)
        XCTAssertEqual(signal?.estimatedTokenCount, 177642)
        XCTAssertEqual(signal?.autoCompactLimit, 244800)
        XCTAssertEqual(signal?.tokenLimitReached, true)
    }

    func testCodexCompactionSignalResolverDoesNotMatchPrefixedFields() {
        let separator = "\u{1F}"
        let threadId = "11111111-1111-1111-1111-111111111111"
        let timestamp: TimeInterval = 1_775_000_000
        let body = """
        session_loop{thread_id=thread}:turn:run_turn: post sampling token usage turn_id=turn prefix_total_usage_tokens=1 total_usage_tokens=256300 prefix_auto_compact_limit=2 auto_compact_limit=244800 prefix_token_limit_reached=false token_limit_reached=true
        """
        let output = "\(threadId)\(separator)\(Int(timestamp))\(separator)0\(separator)\(body)"

        let signal = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)[threadId]

        XCTAssertEqual(signal?.totalUsageTokens, 256_300)
        XCTAssertEqual(signal?.autoCompactLimit, 244_800)
        XCTAssertEqual(signal?.tokenLimitReached, true)
    }

    func testCodexCompactionSignalResolverParsesBatchedThreadRows() {
        let separator = "\u{1F}"
        let firstThreadId = "11111111-1111-1111-1111-111111111111"
        let secondThreadId = "22222222-2222-2222-2222-222222222222"
        let firstBody = """
        session_loop{thread_id=\(firstThreadId)}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=256300 estimated_token_count=Some(177642) auto_compact_limit=244800 token_limit_reached=true
        """
        let secondBody = """
        session_loop{thread_id=\(secondThreadId)}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=20000 estimated_token_count=Some(18000) auto_compact_limit=244800 token_limit_reached=false
        """
        let output = [
            "\(firstThreadId)\(separator)1775000000\(separator)250000000\(separator)\(firstBody)",
            "\(secondThreadId)\(separator)1775000001\(separator)0\(separator)\(secondBody)",
        ].joined(separator: "\n")

        let signals = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)

        XCTAssertEqual(signals[firstThreadId]?.tokenLimitReached, true)
        XCTAssertEqual(signals[firstThreadId]?.totalUsageTokens, 256_300)
        XCTAssertEqual(signals[secondThreadId]?.tokenLimitReached, false)
        XCTAssertEqual(signals[secondThreadId]?.totalUsageTokens, 20_000)
    }

    func testCodexCompactionSignalResolverIgnoresMalformedThreadIdsFromSQLiteOutput() {
        let separator = "\u{1F}"
        let body = """
        session_loop{thread_id=not-a-uuid}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=256300 estimated_token_count=Some(177642) auto_compact_limit=244800 token_limit_reached=true
        """
        let output = "not-a-uuid\(separator)1775000000\(separator)0\(separator)\(body)"

        let signals = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)

        XCTAssertTrue(signals.isEmpty)
    }

    func testRefreshCodexCompactionSignalsMarksCurrentProcessingCodexSessionCompacting() {
        let store = SessionStore.shared
        let sessionId = "codex-compact-\(UUID().uuidString)"
        let transcriptPath = "/tmp/compact-rollout.jsonl"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        let observedAt = Date()
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            guard threadIds.contains(sessionId) else { return [:] }
            return [
                sessionId: CodexCompactionSignal(
                    observedAt: observedAt,
                    totalUsageTokens: 256_300,
                    estimatedTokenCount: 177_642,
                    autoCompactLimit: 244_800,
                    tokenLimitReached: true
                )
            ]
        }

        store.refreshCodexCompactionSignalsForTesting()

        XCTAssertEqual(session.codexCompactionSignal?.totalUsageTokens, 256_300)
        XCTAssertEqual(session.task, .compacting)
    }

    func testCodexCompactionSignalRequestsSkipIdleCodexSessions() {
        let store = SessionStore.shared
        let processingSessionId = "codex-compact-processing-\(UUID().uuidString)"
        let idleSessionId = "codex-compact-idle-\(UUID().uuidString)"
        let expectedSessionKeys = [ProviderSessionKey(provider: .codex, rawSessionId: processingSessionId)]
        _ = store.process(makeEvent(
            sessionId: processingSessionId,
            provider: .codex,
            transcriptPath: "/tmp/compact-processing-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        _ = store.process(makeEvent(
            sessionId: idleSessionId,
            provider: .codex,
            transcriptPath: "/tmp/compact-idle-rollout.jsonl",
            event: .stop,
            status: "waiting_for_input"
        ))

        XCTAssertEqual(store.codexCompactionSignalRequests().map(\.sessionKey), expectedSessionKeys)
    }

    func testActiveCodexCompactionSignalPreventsWorkingEventFlicker() {
        let store = SessionStore.shared
        let sessionId = "codex-compact-no-flicker-\(UUID().uuidString)"
        let transcriptPath = "/tmp/compact-no-flicker-rollout.jsonl"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        let compactingSignal = CodexCompactionSignal(
            observedAt: Date(),
            totalUsageTokens: 256_300,
            estimatedTokenCount: 177_642,
            autoCompactLimit: 244_800,
            tokenLimitReached: true
        )
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            threadIds.contains(sessionId) ? [sessionId: compactingSignal] : [:]
        }

        store.refreshCodexCompactionSignalsForTesting()
        XCTAssertEqual(session.task, .compacting)

        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolUseId: "tool-1"
        ))

        XCTAssertEqual(session.task, .compacting)
    }

    func testStaleCodexCompactionSignalDoesNotOverrideNewPrompt() {
        let store = SessionStore.shared
        let sessionId = "codex-stale-compact-\(UUID().uuidString)"
        let transcriptPath = "/tmp/stale-compact-rollout.jsonl"
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            guard threadIds.contains(sessionId) else { return [:] }
            return [
                sessionId: CodexCompactionSignal(
                    observedAt: Date(timeIntervalSince1970: 1),
                    totalUsageTokens: 256_300,
                    estimatedTokenCount: nil,
                    autoCompactLimit: 244_800,
                    tokenLimitReached: true
                )
            ]
        }

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "new prompt"
        ))

        store.refreshCodexCompactionSignalsForTesting()

        XCTAssertNil(session.codexCompactionSignal)
        XCTAssertEqual(session.task, .working)
    }

    func testNewerNonLimitCodexCompactionSignalReturnsCompactingSessionToWorking() {
        let store = SessionStore.shared
        let sessionId = "codex-compact-clears-\(UUID().uuidString)"
        let transcriptPath = "/tmp/compact-clears-rollout.jsonl"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        let compactingSignal = CodexCompactionSignal(
            observedAt: Date(),
            totalUsageTokens: 256_300,
            estimatedTokenCount: 177_642,
            autoCompactLimit: 244_800,
            tokenLimitReached: true
        )
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            threadIds.contains(sessionId) ? [sessionId: compactingSignal] : [:]
        }

        store.refreshCodexCompactionSignalsForTesting()
        XCTAssertEqual(session.task, .compacting)

        let workingSignal = CodexCompactionSignal(
            observedAt: Date(),
            totalUsageTokens: 20_000,
            estimatedTokenCount: 18_000,
            autoCompactLimit: 244_800,
            tokenLimitReached: false
        )
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            threadIds.contains(sessionId) ? [sessionId: workingSignal] : [:]
        }

        store.refreshCodexCompactionSignalsForTesting()

        XCTAssertEqual(session.task, .working)
    }

    func testPinnedSessionHoldsWhileOtherSessionsHaveNoNewerActivity() {
        let selected = SessionData(sessionId: "pinned-claude", provider: .claude, cwd: "/tmp/project")
        let selectedAt = Date(timeIntervalSince1970: 1_000)

        let pinned = SessionStore.pinnedSession(
            selected: selected,
            selectedAt: selectedAt,
            otherSessionActivities: [
                Date(timeIntervalSince1970: 900),
                Date(timeIntervalSince1970: 1_000),
            ]
        )

        XCTAssertEqual(pinned?.id, selected.id)
    }

    func testPinnedSessionReleasesWhenAnotherSessionActsAfterSelection() {
        let selected = SessionData(sessionId: "pinned-claude", provider: .claude, cwd: "/tmp/project")

        let pinned = SessionStore.pinnedSession(
            selected: selected,
            selectedAt: Date(timeIntervalSince1970: 1_000),
            otherSessionActivities: [Date(timeIntervalSince1970: 1_001)]
        )

        XCTAssertNil(pinned)
    }

    func testPinnedSessionRequiresBothSelectionAndTimestamp() {
        let session = SessionData(sessionId: "pinned-claude", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(
            SessionStore.pinnedSession(
                selected: nil,
                selectedAt: Date(timeIntervalSince1970: 1_000),
                otherSessionActivities: []
            )
        )
        XCTAssertNil(
            SessionStore.pinnedSession(
                selected: session,
                selectedAt: nil,
                otherSessionActivities: []
            )
        )
    }

    func testSelectionTimestampFollowsSelectAndClear() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "select-stamp-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        store.selectSession(session.sessionKey)
        XCTAssertNotNil(store.selectedAt)

        store.clearSelectedSession()
        XCTAssertNil(store.selectedAt)
    }

    func testLatestSessionHonorsSelectionPinUntilAnotherSessionActs() {
        let store = SessionStore.shared
        let first = store.process(makeEvent(
            sessionId: "pin-first-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "first"
        ))
        let secondSessionId = "pin-second-\(UUID().uuidString)"
        let second = store.process(makeEvent(
            sessionId: secondSessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second"
        ))

        XCTAssertEqual(store.latestSession(excluding: nil)?.id, second.id)

        store.selectSession(first.sessionKey)
        XCTAssertEqual(store.latestSession(excluding: nil)?.id, first.id)

        _ = store.process(makeEvent(
            sessionId: secondSessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second again"
        ))
        XCTAssertEqual(store.latestSession(excluding: nil)?.id, second.id)
    }

    private func makeEvent(
        sessionId: String,
        provider: AgentProvider = .claude,
        cwd: String = "/tmp",
        transcriptPath: String? = nil,
        event: NormalizedAgentEvent,
        status: String,
        userPrompt: String? = nil,
        userPromptHasAttachments: Bool = false,
        userPromptImageAttachments: [UserPromptImageAttachment] = [],
        tool: String? = nil,
        toolUseId: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        permissionSuggestions: [AnyCodable]? = nil,
        interactionRequestId: String? = nil,
        permissionMode: String? = nil,
        claudeProcessId: Int? = nil,
        claudeConfigDir: String? = nil,
        codexProcessId: Int? = nil,
        agentId: String? = nil,
        agentType: String? = nil,
        spawnedAgentId: String? = nil,
        runningSubagents: [RunningSubagent]? = nil
    ) -> HookEvent {
        HookEvent(
            provider: provider,
            rawSessionId: sessionId,
            transcriptPath: transcriptPath,
            cwd: cwd,
            event: event,
            status: status,
            tool: tool,
            toolInput: toolInput,
            toolUseId: toolUseId,
            userPrompt: userPrompt,
            userPromptHasAttachments: userPromptHasAttachments,
            userPromptImageAttachments: userPromptImageAttachments,
            permissionMode: permissionMode,
            permissionSuggestions: permissionSuggestions,
            interactive: true,
            claudeProcessId: claudeProcessId,
            claudeConfigDir: claudeConfigDir,
            codexProcessId: codexProcessId,
            interactionRequestId: interactionRequestId,
            agentId: agentId,
            agentType: agentType,
            spawnedAgentId: spawnedAgentId,
            runningSubagents: runningSubagents
        )
    }

    private func agentCall(
        sessionId: String,
        event: NormalizedAgentEvent,
        toolUseId: String,
        type: String,
        description: String,
        spawnedAgentId: String? = nil
    ) -> HookEvent {
        makeEvent(
            sessionId: sessionId,
            event: event,
            status: event == .preToolUse ? "running_tool" : "processing",
            tool: "Agent",
            toolUseId: toolUseId,
            toolInput: ["subagent_type": AnyCodable(type), "description": AnyCodable(description), "prompt": AnyCodable("Do it")],
            spawnedAgentId: spawnedAgentId
        )
    }

    private func subagentEvent(
        sessionId: String,
        event: NormalizedAgentEvent,
        agentId: String,
        agentType: String = "Explore",
        tool: String? = nil,
        toolUseId: String? = nil
    ) -> HookEvent {
        makeEvent(
            sessionId: sessionId,
            event: event,
            status: event == .permissionRequest || event == .subagentStop ? "waiting_for_input" : "running_tool",
            tool: tool,
            toolUseId: toolUseId,
            toolInput: tool == "Bash" ? ["command": AnyCodable("touch marker.txt")] : nil,
            agentId: agentId,
            agentType: agentType
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        pollIntervalNanoseconds: UInt64 = 10_000_000,
        condition: @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            if condition() {
                return true
            }

            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        return condition()
    }
}

private nonisolated final class FirstCallGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    var hasClaimed: Bool { lock.withLock { claimed } }

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

private nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private nonisolated final class InvalidationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var values: [String] { lock.withLock { recorded } }
    func record(_ value: String) { lock.withLock { recorded.append(value) } }
}
