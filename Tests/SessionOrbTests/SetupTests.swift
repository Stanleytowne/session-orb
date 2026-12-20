import AppKit
import XCTest
@testable import SessionOrb

final class SetupTests: XCTestCase {
    @MainActor
    func testSetupWindowIsReusedClosedAndRecreatedWithoutExtraTitleBarSpace() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SESSION_ORB_LIVE_TESTS"] == "1")
        _ = NSApplication.shared
        let name = "SessionOrbSetup.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SessionStore(userDefaults: defaults)
        let controller = SetupWindowController(store: store)
        let initial = controller.prepareWindow()
        XCTAssertTrue(controller.prepareWindow() === initial)
        for choice in LanguageChoice.allCases {
            store.languageChoice = choice
            initial.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(initial.contentView?.fittingSize, SetupView.size)
        }
        initial.close()
        XCTAssertTrue(defaults.bool(forKey: "SessionOrb.didDismissSetup"))
        let reopened = controller.prepareWindow()
        XCTAssertFalse(reopened === initial)
        reopened.close()
    }

    func testFirstLaunchChecksPermissionAndSkipPersistsWithoutTurningOffFeatures() {
        let name = "SessionOrbSetup.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let first = SessionStore(userDefaults: defaults)
        first.refreshAccessibilityPermission { false }
        XCTAssertTrue(first.shouldShowSetupOnLaunch)
        first.dismissSetup()
        let second = SessionStore(userDefaults: defaults)
        second.refreshAccessibilityPermission { false }
        XCTAssertFalse(second.shouldShowSetupOnLaunch)
        XCTAssertTrue(second.useAccessibility)
        second.selectedFilter = .antigravity
        XCTAssertTrue(second.showPermissionHint)
        second.refreshAccessibilityPermission { true }
        XCTAssertTrue(second.canUseAccessibility)
        XCTAssertFalse(second.showPermissionHint)
    }

    func testAlreadyGrantedAndOptedOutLaunchQuietly() {
        let name = "SessionOrbSetup.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SessionStore(userDefaults: defaults)
        store.refreshAccessibilityPermission { true }
        XCTAssertFalse(store.shouldShowSetupOnLaunch)
        store.refreshAccessibilityPermission { false }
        XCTAssertFalse(store.canUseAccessibility)
        store.setAccessibilityEnabled(false)
        let restored = SessionStore(userDefaults: defaults)
        restored.refreshAccessibilityPermission { XCTFail("Should not query AX if disabled"); return true }
        XCTAssertFalse(restored.shouldShowSetupOnLaunch)
        XCTAssertFalse(restored.canUseAccessibility)
    }

    func testPromptDoesNotImplyGrantAndBothLanguagesCoverAllStates() {
        XCTAssertEqual(SetupStep(enabled: false, trusted: true, requested: false), .enable)
        XCTAssertEqual(SetupStep(enabled: true, trusted: false, requested: false), .request)
        XCTAssertEqual(SetupStep(enabled: true, trusted: false, requested: true), .settings)
        XCTAssertEqual(SetupStep(enabled: true, trusted: true, requested: true), .ready)
        for step in [SetupStep.enable, .request, .settings, .ready] {
            for text in [step.action, step.status] {
                XCTAssertFalse(text.chinese.isEmpty)
                XCTAssertFalse(text.english.isEmpty)
                XCTAssertNotEqual(text.chinese, text.english)
            }
        }
    }
}
