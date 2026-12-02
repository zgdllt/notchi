import AppKit
import Observation
import SwiftUI

/// Tracks whether anyone can see the panel, so its looping animations can pause while the
/// display sleeps or the panel window is fully occluded.
@MainActor
@Observable
final class AnimationVisibility {
    static let shared = AnimationVisibility()

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    private(set) var isDisplayAsleep = false
    private(set) var isPanelOccluded = false

    var isPaused: Bool { isDisplayAsleep || isPanelOccluded }

    private var isWindowVisible: @MainActor (NSWindow) -> Bool = AnimationVisibility.isOnScreen
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func start(
        observing panel: NSWindow,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        notificationCenter: NotificationCenter = .default,
        isWindowVisible: @escaping @MainActor (NSWindow) -> Bool = AnimationVisibility.isOnScreen
    ) {
        stop()
        self.isWindowVisible = isWindowVisible
        updateOcclusion(of: panel)

        let sleep = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isDisplayAsleep = true }
        }
        let wake = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isDisplayAsleep = false }
        }
        let occlusion = notificationCenter.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel else { return }
                self?.updateOcclusion(of: panel)
            }
        }
        observers = [(workspaceNotificationCenter, sleep), (workspaceNotificationCenter, wake),
                     (notificationCenter, occlusion)]
    }

    func stop() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        isDisplayAsleep = false
        isPanelOccluded = true
    }

    private static func isOnScreen(_ window: NSWindow) -> Bool {
        window.occlusionState.contains(.visible)
    }

    private func updateOcclusion(of panel: NSWindow) {
        isPanelOccluded = !isWindowVisible(panel)
    }
}

private struct AnimationPausedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while looping animations should hold still because nobody can see them.
    var isAnimationPaused: Bool {
        get { self[AnimationPausedKey.self] }
        set { self[AnimationPausedKey.self] = newValue }
    }
}
