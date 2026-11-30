import AppKit
import XCTest
import PhotonsWorkspaceUI
@testable import PhotonsUI

@MainActor
final class WorkspaceGuideTests: XCTestCase {
    func testHelpMenuReplaysFromSettingsAndRestartsExistingTour() throws {
        let editor = EditorWindowController()
        editor.showWindow(nil)
        let settings = SettingsWindowController.shared
        defer { settings.close(); editor.close() }
        let menu = MainMenu.build()
        let action = #selector(SettingsWindowController.replayWorkspaceGuide(_:))
        let replay = try XCTUnwrap(menu.items.compactMap(\.submenu).flatMap(\.items).first { $0.action == action })
        settings.openSettings(nil)
        XCTAssertTrue(NSApp.sendAction(action, to: replay.target, from: replay))
        XCTAssertFalse(settings.window?.isVisible ?? true)
        let guide = try XCTUnwrap(editor.rootView.workspaceGuide)
        guide.advance()
        XCTAssertEqual(guide.index, 1)
        XCTAssertTrue(NSApp.sendAction(action, to: replay.target, from: replay))
        XCTAssertTrue(editor.rootView.workspaceGuide === guide)
        XCTAssertEqual(guide.index, 0)
    }

    func testToolTutorialHistoryIsPerStageAndSurvivesReopening() throws {
        let suite="tool-tour-"+UUID().uuidString
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer {defaults.removePersistentDomain(forName:suite)}
        let history=ToolTutorialHistory(defaults:defaults)
        history.markSeen(.panoramaMode)
        let reopened=ToolTutorialHistory(defaults:try XCTUnwrap(UserDefaults(suiteName:suite)))
        XCTAssertTrue(reopened.hasSeen(.panoramaMode))
        for stage in ToolTutorial.allCases where stage != .panoramaMode { XCTAssertFalse(reopened.hasSeen(stage)) }
        history.markSeen(.lccFlat)
        XCTAssertTrue(reopened.hasSeen(.lccFlat))
        XCTAssertFalse(reopened.hasSeen(.lccProfile))
        XCTAssertEqual(ToolTutorial.lccFlat.steps.map(\.id), ["flat.reference", "flat.pair", "flat.save"])
        XCTAssertEqual(ToolTutorial.lccProfile.steps.map(\.id), ["profile.setup", "profile.solve", "profile.manual", "profile.export"])
    }

    func testTargetsNavigationAndPerBuildCompletion() throws {
        let name = "photons.guide.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let history = WorkspaceGuideHistory(defaults: defaults, build: "A")
        let editor = EditorWindowController()
        editor.showWindow(nil)
        defer { editor.close() }
        let root = try XCTUnwrap(editor.rootView)
        root.showGuide(history: history)
        let guide = try XCTUnwrap(root.workspaceGuide)
        XCTAssertFalse(history.hasSeen)
        guide.retreat()
        XCTAssertEqual(guide.index, 0)
        guide.advance()
        guide.retreat()
        for (i, step) in WorkspaceGuideStep.allCases.enumerated() {
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(guide.index, i)
            let target = root.guideTarget(for: step)
            XCTAssertTrue(guide.focusRect.intersects(guide.convert(target.bounds, from: target)))
            guide.advance()
        }
        XCTAssertNil(guide.superview)
        let settings=SettingsWindowController.shared
        defer { settings.close() }
        XCTAssertTrue(settings.window?.isVisible == true)
        XCTAssertEqual(settings.tour.steps.map(\.id),["entry","general","cameraBodies","lenses","workspace","hdr","performance","libraries","cache","help"].map { "settings.mac."+$0 })
        settings.close()
        XCTAssertTrue(history.hasSeen)
        XCTAssertFalse(WorkspaceGuideHistory(defaults: defaults, build: "B").hasSeen)
        root.showGuide(history: history)
        let replay = try XCTUnwrap(root.workspaceGuide)
        XCTAssertEqual(replay.index, 0)
        replay.finish()
        XCTAssertNil(replay.superview)
        XCTAssertFalse(settings.window?.isVisible ?? true)
    }
}
