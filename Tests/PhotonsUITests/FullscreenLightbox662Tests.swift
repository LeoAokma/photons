import XCTest
import AppKit
import PhotonsCatalog
@testable import PhotonsUI

/// 662 — fullscreen lightbox: chrome-free canvas from the same resolver, root visibility, ⌃⌘L.
@MainActor
final class FullscreenLightbox662Tests: XCTestCase {

    private var editor: EditorWindowController!

    override func setUpWithError() throws {
        _ = NSApplication.shared
    }

    override func tearDownWithError() throws {
        editor?.window?.orderOut(nil)
        editor = nil
    }

    // MARK: - A. resolver

    func testResolveLightboxFillsWindow() {
        let size = CGSize(width: 1600, height: 1000)
        let lightbox = WorkspaceLayout.resolve(window: size, mode: .filmstrip, lightbox: true)
        XCTAssertEqual(lightbox.window, size)
        XCTAssertEqual(lightbox.canvas, CGRect(x: 0, y: 0, width: 1600, height: 1000))
        XCTAssertEqual(lightbox.topBar, .zero)
        XCTAssertEqual(lightbox.browser, .zero)
        XCTAssertEqual(lightbox.browserDivider, .zero)
        XCTAssertEqual(lightbox.inspector, .zero)
        XCTAssertEqual(lightbox.inspectorDivider, .zero)
        XCTAssertNil(lightbox.filmstrip)
        XCTAssertEqual(lightbox.toolContentLeading,
                       WorkspaceLayout.resolve(window: size).toolContentLeading)
        XCTAssertEqual(lightbox.safeCanvas, WorkspaceLayout.minimumSafeCanvas)

        let explicitFalse = WorkspaceLayout.resolve(window: size, mode: .filmstrip, lightbox: false)
        let legacy = WorkspaceLayout.resolve(window: size, mode: .filmstrip)
        XCTAssertEqual(explicitFalse, legacy, "默认 lightbox: false 必须与旧调用逐字一致")
    }

    // MARK: - B. root view

    func testRootViewTogglesChromeAndRestores() {
        let session = CatalogSession()
        let root = WorkspaceRootView(session: session)
        root.frame = NSRect(x: 0, y: 0, width: 1400, height: 900)
        root.layoutSubtreeIfNeeded()
        let normalCanvas = root.geometry.canvas
        XCTAssertFalse(root.isLightboxEnabled)

        root.toggleLightbox()
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(root.isLightboxEnabled)
        XCTAssertEqual(root.geometry.canvas, root.bounds)
        XCTAssertTrue(root.topBar.isHidden)
        XCTAssertTrue(root.headerGlass.isHidden)
        XCTAssertTrue(root.inspectorHost.isHidden)
        XCTAssertTrue(root.inspectorBackdrop.isHidden)
        XCTAssertTrue(root.inspectorDivider.isHidden)
        XCTAssertTrue(root.browserPane.view.isHidden)
        XCTAssertTrue(root.browserDivider.isHidden)
        XCTAssertTrue(root.filmstripController.view.isHidden)

        root.toggleLightbox()
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(root.isLightboxEnabled)
        XCTAssertEqual(root.geometry.canvas, normalCanvas)
        XCTAssertFalse(root.topBar.isHidden)
        XCTAssertFalse(root.headerGlass.isHidden)
        XCTAssertFalse(root.inspectorHost.isHidden)
        XCTAssertFalse(root.inspectorDivider.isHidden)
        XCTAssertFalse(root.inspectorBackdrop.isHidden)
        XCTAssertFalse(root.browserPane.view.isHidden)
        XCTAssertFalse(root.browserDivider.isHidden)
    }

    func testSetSameValueIsNoOp() {
        let root = WorkspaceRootView(session: CatalogSession())
        root.setLightboxEnabled(true)
        root.setLightboxEnabled(true)
        XCTAssertTrue(root.isLightboxEnabled)
        root.setLightboxEnabled(true)
        XCTAssertTrue(root.isLightboxEnabled)
        root.setLightboxEnabled(false)
        XCTAssertFalse(root.isLightboxEnabled)
    }

    // MARK: - C. controller shortcut + menu validation

    private func keyEvent(_ characters: String,
                          _ modifiers: NSEvent.ModifierFlags = [.control, .command]) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                                       modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: editor.window?.windowNumber ?? 0,
                                       context: nil,
                                       characters: characters,
                                       charactersIgnoringModifiers: characters,
                                       isARepeat: false, keyCode: 0))
    }

    func testShortcutMonitorConsumesControlCommandL() throws {
        editor = EditorWindowController(size: NSSize(width: 1400, height: 900))
        TestWindows.show(editor.window, key: true)
        XCTAssertFalse(editor.rootView.isLightboxEnabled)

        XCTAssertTrue(editor.handleBrowserMenuShortcut(try keyEvent("l")))
        XCTAssertTrue(editor.rootView.isLightboxEnabled, "⌃⌘L ⇒ 进入灯箱")

        XCTAssertTrue(editor.handleBrowserMenuShortcut(try keyEvent("l")))
        XCTAssertFalse(editor.rootView.isLightboxEnabled, "再按 ⌃⌘L ⇒ 退出灯箱")

        let item = NSMenuItem(title: "全屏灯箱",
                              action: #selector(EditorWindowController.toggleLightboxAction(_:)),
                              keyEquivalent: "l")
        XCTAssertTrue(editor.validateMenuItem(item))
        XCTAssertEqual(item.state, .off)
        editor.toggleLightbox()
        XCTAssertTrue(editor.rootView.isLightboxEnabled, "controller → root")
        XCTAssertTrue(editor.validateMenuItem(item))
        XCTAssertEqual(item.state, .on)
        editor.toggleLightbox()
        XCTAssertFalse(editor.rootView.isLightboxEnabled)
    }
}
