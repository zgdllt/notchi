import Foundation
import Observation

enum IslandActivityStatus: Equatable {
    case unavailable, disabled, ready, active, stopping, failed

    var canStart: Bool { self == .ready || self == .failed }
}

struct IslandActivityLifetime {
    let isTransient: Bool
    private var allowsEmptyOverview: Bool

    init(startingWith snapshot: NotchiIslandSnapshot) {
        isTransient = !snapshot.canPresent
        allowsEmptyOverview = !snapshot.keepsActivity
    }

    mutating func keepsActivity(for snapshot: NotchiIslandSnapshot) -> Bool {
        // Once real content has appeared, dismiss an empty overview as usual.
        if snapshot.canPresent { allowsEmptyOverview = false }
        return allowsEmptyOverview || snapshot.keepsActivity
    }
}

#if canImport(ActivityKit, _version: 313.3.7)
import ActivityKit
import os
import Security

@available(macOS 27.3, *)
@MainActor
@Observable
final class NativeIslandActivity {
    private typealias LiveActivity = Activity<NotchiActivityAttributes>

    enum StartAttempt {
        case completed
        case waitingForForeground
    }

    private let authorization = ActivityAuthorizationInfo()
    private let logger = Logger(subsystem: "com.ruban.notchi", category: "NativeIslandActivity")
    private let supportsActions: Bool
    private let shouldKeepActivity: @MainActor () -> Bool

    static func supportsIntents(in bundle: Bundle) -> Bool {
        guard let extensionURL = bundle.builtInPlugInsURL?.appendingPathComponent("NotchiIslandWidget.appex"),
              let widget = Bundle(url: extensionURL),
              [bundle, widget].allSatisfy({ $0.url(forResource: "Metadata", withExtension: "appintents") != nil }),
              let hostTeam = signingTeam(for: bundle.bundleURL) else { return false }
        return signingTeam(for: extensionURL) == hostTeam
    }

    private static func signingTeam(for url: URL) -> String? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return nil }
        return team
    }

    private(set) var status: IslandActivityStatus = .ready
    @ObservationIgnored private var activity: LiveActivity?
    @ObservationIgnored private var lifetime: IslandActivityLifetime?
    @ObservationIgnored private var requestedSnapshot: NotchiIslandSnapshot?
    @ObservationIgnored private var sentSnapshot: NotchiIslandSnapshot?
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    init(supportsActions: Bool, shouldKeepActivity: @escaping @MainActor () -> Bool) {
        self.supportsActions = supportsActions
        self.shouldKeepActivity = shouldKeepActivity
        status = authorization.areActivitiesEnabled ? .ready : .disabled
        if authorization.areActivitiesEnabled,
           let activity = LiveActivity.activities.first(where: { $0.activityState == .active || $0.activityState == .stale }) {
            observe(activity)
            if activity.attributes.supportsActions != supportsActions
                || (!supportsActions && activity.attributes.fallbackActionToken == nil) {
                // A surviving activity might still advertise controls the new build cannot run.
                Task { await stop() }
            }
        }
        authorizationTask = Task { [weak self, authorization] in
            for await enabled in authorization.activityEnablementUpdates {
                guard let self, !Task.isCancelled else { return }
                if !enabled {
                    await stop()
                } else if status == .disabled {
                    status = .ready
                }
            }
        }
    }

    isolated deinit {
        authorizationTask?.cancel()
        lifecycleTask?.cancel()
        updateTask?.cancel()
    }

    func startFromUserAction(with snapshot: NotchiIslandSnapshot, retryVisibility: Bool) -> StartAttempt {
        guard activity == nil, status.canStart else { return .completed }
        guard authorization.areActivitiesEnabled else {
            status = .disabled
            return .completed
        }
        do {
            let attributes = NotchiActivityAttributes(supportsActions: supportsActions,
                                                       fallbackActionToken: supportsActions ? nil : UUID())
            guard let content = fittingContent(snapshot, attributes: attributes) else {
                status = .failed
                return .completed
            }
            let lifetime = IslandActivityLifetime(startingWith: snapshot)
            let newActivity = try LiveActivity.request(
                attributes: attributes,
                content: ActivityContent(state: content, staleDate: nil),
                style: lifetime.isTransient ? .transient : .standard
            )
            self.lifetime = lifetime
            requestedSnapshot = snapshot
            sentSnapshot = snapshot
            observe(newActivity)
        } catch ActivityAuthorizationError.visibility where retryVisibility {
            return .waitingForForeground
        } catch {
            status = .failed
            logger.error("Could not start Live Activity: \(error.localizedDescription, privacy: .public)")
        }
        return .completed
    }

    func publish(_ snapshot: NotchiIslandSnapshot) {
        requestedSnapshot = snapshot
        guard status == .active, snapshot != sentSnapshot, updateTask == nil else { return }

        updateTask = Task { [weak self] in
            await self?.flushUpdates()
        }
    }

    func publishAndWait(_ snapshot: NotchiIslandSnapshot) async {
        publish(snapshot)
        await updateTask?.value
    }

    func isCurrent(_ id: String) -> Bool {
        status == .active && activity?.id == id
    }

    var fallbackActionToken: UUID? {
        guard status == .active else { return nil }
        return activity?.attributes.fallbackActionToken
    }

    private func fittingContent(
        _ snapshot: NotchiIslandSnapshot, attributes: NotchiActivityAttributes
    ) -> NotchiIslandSnapshot? {
        guard let content = attributes.fittingContent(snapshot) else {
            logger.error("Live Activity content exceeds its 4 KB encoding budget")
            return nil
        }
        return content
    }

    private func flushUpdates() async {
        defer { updateTask = nil }
        while !Task.isCancelled, status == .active, let activity,
              let snapshot = requestedSnapshot, snapshot != sentSnapshot {
            if !(lifetime?.keepsActivity(for: snapshot) ?? snapshot.keepsActivity) {
                // Navigation or store state can change before the next snapshot is published.
                guard !shouldKeepActivity() else { return }
                status = .stopping
                lifecycleTask?.cancel()
                await end(activity)
                return
            }
            guard let content = fittingContent(snapshot, attributes: activity.attributes) else { return }
            sentSnapshot = snapshot
            await activity.update(ActivityContent(state: content, staleDate: nil))
        }
    }

    func stop() async {
        if status == .stopping {
            await (stopTask ?? updateTask)?.value
            return
        }
        guard let activity else {
            clearActivity()
            return
        }

        status = .stopping
        lifecycleTask?.cancel()
        updateTask?.cancel()
        let task = Task {
            await updateTask?.value
            await end(activity)
            stopTask = nil
        }
        stopTask = task
        await task.value
    }

    private func end(_ activity: LiveActivity) async {
        await activity.end(nil, dismissalPolicy: .immediate)
        clearActivity()
    }

    private func observe(_ activity: LiveActivity) {
        self.activity = activity
        status = .active
        lifecycleTask?.cancel()
        lifecycleTask = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard let self, !Task.isCancelled, self.activity?.id == activity.id else { return }
                if state == .dismissed || state == .ended {
                    clearActivity()
                    return
                }
            }
        }
    }

    private func clearActivity() {
        activity = nil
        lifetime = nil
        sentSnapshot = nil
        status = authorization.areActivitiesEnabled ? .ready : .disabled
    }
}
#endif
