import XCTest
@testable import notchi

final class NotchiDisplayModeTests: XCTestCase {
    func testAutomaticUsesNativeIslandOnlyOnKnownActiveBuiltInDisplays() {
        for model in ["Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13"] {
            let connected = NotchiDisplayMode.hasIslandDisplay(model: model, builtInDisplayIsOnline: true)
            XCTAssertEqual(NotchiDisplayMode.automatic.resolved(
                nativeAvailable: true, hasIslandDisplay: connected
            ), .nativeIsland)

            let disconnected = NotchiDisplayMode.hasIslandDisplay(model: model, builtInDisplayIsOnline: false)
            XCTAssertEqual(NotchiDisplayMode.automatic.resolved(
                nativeAvailable: true, hasIslandDisplay: disconnected
            ), .classicNotch)
        }

        for model in ["Mac17,2", "Mac16,6", "Mac99,1", nil] {
            let hasIsland = NotchiDisplayMode.hasIslandDisplay(model: model, builtInDisplayIsOnline: true)
            XCTAssertEqual(NotchiDisplayMode.automatic.resolved(
                nativeAvailable: true, hasIslandDisplay: hasIsland
            ), .classicNotch)
        }
    }

    func testManualChoiceOverridesHardwareButNotAPISupport() {
        XCTAssertEqual(NotchiDisplayMode.nativeIsland.resolved(
            nativeAvailable: true, hasIslandDisplay: false
        ), .nativeIsland)
        XCTAssertEqual(NotchiDisplayMode.classicNotch.resolved(
            nativeAvailable: true, hasIslandDisplay: true
        ), .classicNotch)
        for mode in NotchiDisplayMode.allCases {
            XCTAssertEqual(mode.resolved(nativeAvailable: false, hasIslandDisplay: true), .classicNotch)
        }
    }

    func testOnlyReadyAndFailedNativeActivitiesCanStart() {
        XCTAssertTrue(IslandActivityStatus.ready.canStart)
        XCTAssertTrue(IslandActivityStatus.failed.canStart)
        for status in [IslandActivityStatus.unavailable, .disabled, .active, .stopping] {
            XCTAssertFalse(status.canStart)
        }
    }
}
