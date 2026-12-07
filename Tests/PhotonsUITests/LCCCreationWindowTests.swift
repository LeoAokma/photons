import AppKit
import XCTest
@testable import PhotonsUI

@MainActor
final class LCCCreationWindowTests: XCTestCase {
    func testCreatorOpensANewGuideAfterSkippingAndClosing() async throws {
        func key(_ characters: String, code: UInt16, in window: NSWindow) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                context:nil, characters:characters, charactersIgnoringModifiers:characters, isARepeat:false, keyCode:code))
            XCTAssertTrue(window.performKeyEquivalent(with:event))
        }
        let first = LCCProfileCreatorWindowController { _ in }
        first.showWindow(nil)
        let parent = try XCTUnwrap(first.window)
        let guide = try XCTUnwrap(parent.attachedSheet)
        try await Task.sleep(for:.milliseconds(350))
        try key("\u{1b}", code:53, in:guide)
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertNil(parent.attachedSheet)
        XCTAssertTrue(parent.isVisible)
        first.close()

        let next = LCCProfileCreatorWindowController { _ in }
        defer { next.close() }
        next.showWindow(nil)
        let reopened = try XCTUnwrap(next.window)
        let restarted = try XCTUnwrap(reopened.attachedSheet)
        XCTAssertFalse(restarted === guide)
        for _ in 0..<6 {
            try await Task.sleep(for:.milliseconds(230))
            XCTAssertNotNil(reopened.attachedSheet)
            try key("\r", code:36, in:restarted)
        }
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertNil(reopened.attachedSheet)
        XCTAssertTrue(reopened.isVisible)
    }
}
