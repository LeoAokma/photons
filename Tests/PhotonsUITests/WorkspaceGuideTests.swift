import AppKit
import XCTest
@testable import PhotonsUI

@MainActor
final class WorkspaceGuideTests: XCTestCase {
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
        XCTAssertTrue(history.hasSeen)
        XCTAssertFalse(WorkspaceGuideHistory(defaults: defaults, build: "B").hasSeen)
        root.showGuide(history: history)
        let replay = try XCTUnwrap(root.workspaceGuide)
        XCTAssertEqual(replay.index, 0)
        replay.finish()
        XCTAssertNil(replay.superview)
    }
}
