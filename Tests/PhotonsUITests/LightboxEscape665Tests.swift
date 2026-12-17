import XCTest
import AppKit
import PhotonsCatalog
@testable import PhotonsUI

/// 665 — Esc exits the fullscreen lightbox only while it is on; otherwise the event passes through.
@MainActor
final class LightboxEscape665Tests: XCTestCase {

    private var editor: EditorWindowController!

    override func setUpWithError() throws {
        _ = NSApplication.shared
    }

    override func tearDownWithError() throws {
        editor?.window?.orderOut(nil)
        editor = nil
    }

    private func escapeEvent(windowNumber: Int) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                                       modifierFlags: [],
                                       timestamp: 0,
                                       windowNumber: windowNumber,
                                       context: nil,
                                       characters: "\u{1b}",
                                       charactersIgnoringModifiers: "\u{1b}",
                                       isARepeat: false, keyCode: 53))
    }

    func testEscapeExitsLightboxOnlyWhenOn() throws {
        editor = EditorWindowController(size: NSSize(width: 1400, height: 900))
        TestWindows.show(editor.window, key: true)
        let windowNumber = try XCTUnwrap(editor.window?.windowNumber)
        let esc = try escapeEvent(windowNumber: windowNumber)

        // No lightbox: the menubar chord handler and the Esc handler both pass it through.
        XCTAssertFalse(editor.handleBrowserMenuShortcut(esc), "无灯箱时 ⌃⌘ 处理函数不拦截 Esc")
        XCTAssertFalse(editor.handleLightboxEscape(esc), "无灯箱时 Esc 必须透传")
        XCTAssertFalse(editor.rootView.isLightboxEnabled)

        // Lightbox on: the chord handler still ignores plain Esc; the Esc handler consumes it.
        editor.toggleLightbox()
        XCTAssertTrue(editor.rootView.isLightboxEnabled)
        XCTAssertFalse(editor.handleBrowserMenuShortcut(esc), "⌃⌘ 处理函数只管和弦，不接 Esc")
        XCTAssertTrue(editor.handleLightboxEscape(esc), "灯箱开启时 Esc 应被消费")
        XCTAssertFalse(editor.rootView.isLightboxEnabled, "Esc 应退出灯箱")

        // Lightbox already off: Esc does not change state and is not consumed.
        editor.toggleLightbox()
        XCTAssertTrue(editor.rootView.isLightboxEnabled)
        editor.toggleLightbox()
        XCTAssertFalse(editor.rootView.isLightboxEnabled)
        XCTAssertFalse(editor.handleLightboxEscape(esc))
        XCTAssertFalse(editor.rootView.isLightboxEnabled)

        // Lightbox on, but the event targets another window: pass through, keep lightbox on.
        editor.toggleLightbox()
        XCTAssertTrue(editor.rootView.isLightboxEnabled)
        let otherWindowEsc = try escapeEvent(windowNumber: 999999)
        XCTAssertFalse(editor.handleLightboxEscape(otherWindowEsc), "别的窗口的 Esc 不能关掉本窗口灯箱")
        XCTAssertTrue(editor.rootView.isLightboxEnabled)
    }
}
