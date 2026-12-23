import XCTest
import StoreKitTest

final class IPadUITests: XCTestCase {
    private func subscriptionSession() throws -> SKTestSession {
        let url = try XCTUnwrap(Bundle(for: IPadUITests.self).url(forResource: "Photons", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        session.disableDialogs = true
        session.clearTransactions()
        return session
    }

    #if PHOTONS_TEST_OPEN_EXPORTS
    @MainActor
    func testOpenBetaExportsWithoutStoreOrSubscriptionControls() throws {
        continueAfterFailure = false
        let store = try subscriptionSession()
        defer { store.clearTransactions() }
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.tap()
        app.buttons["settings-button"].tap()
        XCTAssertTrue(app.buttons["close-settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["settings-subscriptions"].exists)
        app.buttons["close-settings"].tap()
        app.buttons["export-photo"].tap()
        app.buttons["confirm-export"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Saved ")).firstMatch.waitForExistence(timeout: 60))
        XCTAssertFalse(app.buttons["subscription-close"].exists)
        XCTAssertTrue(store.allTransactions().isEmpty)
    }

    @MainActor
    func testSliceConfirmWritesGroupWithOpenBeta() throws {
        continueAfterFailure = false
        let store = try subscriptionSession()
        defer { store.clearTransactions() }
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.tap()
        app.buttons["tools-menu"].tap()
        let tool = app.buttons["slices-tool"]
        XCTAssertTrue(tool.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        tool.tap()

        let size = app.buttons["slices-size"]
        XCTAssertTrue(size.waitForExistence(timeout: 30))
        size.tap()
        app.buttons["1800 × 2400"].tap()
        let export = app.buttons["slices-export-selection"]
        export.tap()
        let range = app.segmentedControls["slices-range"]
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        range.buttons["SDR"].tap()
        app.buttons["export-format"].tap()
        app.buttons["PNG"].tap()

        let confirm = app.buttons["confirm-export"]
        let example = app.staticTexts["slices-example"]
        func confirmSampleGroup() {
            let summary = app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS 'Photos 1 ·' AND label CONTAINS '1800 × 2400'")).firstMatch
            XCTAssertTrue(summary.waitForExistence(timeout: 10))
            XCTAssertTrue(range.buttons["SDR"].isSelected)
            XCTAssertTrue(example.wait(for: \.label, toEqual: "slice_Sample-01/Sample-01_slice_001.png", timeout: 5))
            for _ in 0..<3 where !confirm.isHittable { app.swipeUp() }
            XCTAssertTrue(confirm.isHittable)
            confirm.tap()
        }
        confirmSampleGroup()
        // The demo library is reset between runs, but its sibling Exports folder can persist.
        let alert = app.alerts["Replace existing slices?"]
        if alert.waitForExistence(timeout: 5) { alert.buttons["Replace"].tap() }
        let completed = app.staticTexts["slices-completed"]
        XCTAssertTrue(completed.waitForExistence(timeout: 90))
        XCTAssertTrue(completed.label.contains("Exports"), completed.label)
        XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 10))
        export.tap()
        confirmSampleGroup()
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 10))
        app.buttons["slices-options-cancel"].tap()
        XCTAssertTrue(completed.waitForExistence(timeout: 10))
        app.buttons["slices-close"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["subscription-close"].exists)
        XCTAssertTrue(store.allTransactions().isEmpty)
    }
    #else
    @MainActor
    func testBasicPurchaseResumesOneStandardExport() async throws {
        continueAfterFailure = false
        let store = try subscriptionSession()
        defer { store.clearTransactions() }
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.tap()
        app.buttons["export-photo"].tap()
        app.buttons["confirm-export"].tap()
        XCTAssertTrue(app.buttons["subscription-restore"].waitForExistence(timeout: 15))
        _ = try await store.buyProduct(identifier: "com.leoaokma.photons.basic.monthly")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Saved ")).firstMatch.waitForExistence(timeout: 60))
        XCTAssertFalse(app.buttons["subscription-close"].exists)
    }


    @MainActor
    func testPreviewCanCancelOmniAndKeepTheStitchedSession() throws {
        let store = try subscriptionSession()
        defer { store.clearTransactions() }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.press(forDuration: 0.7)
        app.buttons["photo-Sample-02.tiff"].tap()
        app.buttons["panorama-tool"].tap()
        app.buttons["choose-panorama-shift"].tap()
        let export = app.buttons["panorama-export"]
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 90))
        export.tap()
        let confirm = app.buttons["confirm-export"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertTrue(confirm.label.contains("Omni"))
        confirm.tap()
        XCTAssertTrue(app.buttons["subscription-restore"].waitForExistence(timeout: 15))
        app.buttons["subscription-close"].tap()
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 10))
        app.buttons["close-panorama-export"].tap()
        XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(export.isEnabled)
        XCTAssertFalse(app.buttons["lcc.store.skip"].exists)
        app.buttons["close-panorama"].tap()
        app.buttons["Keep Editing"].tap()
        XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(export.isEnabled)
        app.buttons["close-panorama"].tap()
        app.buttons["Discard Panorama"].tap()
        XCTAssertTrue(app.scrollViews["photo-grid"].waitForExistence(timeout: 10))
    }
    #endif


    @MainActor
    func testLensCreationGuideReopensAfterSkipAndShowsAllFrames() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let photo = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(photo.waitForExistence(timeout: 60))
        photo.tap()
        func openCreator() {
            app.buttons["settings-button"].tap()
            app.buttons["Lens profiles"].firstMatch.tap()
            let start = app.buttons["profile-create-start"]
            for _ in 0..<5 where !start.isHittable { app.swipeUp() }
            XCTAssertTrue(start.isEnabled)
            start.tap()
            XCTAssertTrue(app.staticTexts["creation-guide-page-1"].waitForExistence(timeout: 10))
        }
        openCreator()
        let next = app.buttons["creation-guide-next"]
        next.tap()
        app.buttons["creation-guide-skip"].tap()
        XCTAssertFalse(next.exists)
        app.buttons["close-settings"].tap()
        openCreator()
        next.tap()
        let map = app.descendants(matching:.any)["creation-guide-map-falloff"].firstMatch
        for count in 0...3 {
            XCTAssertTrue(app.staticTexts["creation-guide-page-2"].exists)
            XCTAssertTrue(NSPredicate(format: "value == %@", "\(count) frames").evaluate(with: map))
            next.tap()
        }
        XCTAssertTrue(app.staticTexts["creation-guide-page-3"].exists)
        XCTAssertTrue(NSPredicate(format: "value == %@", "12 frames").evaluate(with: map))
        next.tap()
        XCTAssertFalse(next.exists)
        XCTAssertTrue(app.buttons["close-settings"].exists)
    }

    @MainActor
    func testExportedPanoramaLocksOnlyTheTwoShiftFields() async throws {
        let store = try subscriptionSession()
        defer { store.clearTransactions() }
        #if !PHOTONS_TEST_OPEN_EXPORTS
        _ = try await store.buyProduct(identifier: "com.leoaokma.photons.omni.yearly")
        #endif
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"]="en"
        app.launch(); XCUIDevice.shared.orientation = .landscapeLeft
        let first=app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout:60))
        first.tap()
        let x=app.textFields["captureAnnotation.shiftX"],y=app.textFields["captureAnnotation.shiftY"]
        if !x.waitForExistence(timeout:3) {app.buttons["toggle-inspector"].tap()}
        x.tap();x.typeText("0");y.tap();y.typeText("0")
        app.textFields["captureAnnotation.tilt"].tap()
        first.press(forDuration:0.7);app.buttons["photo-Sample-02.tiff"].tap()
        app.buttons["panorama-tool"].tap();app.buttons["choose-panorama-shift"].tap()
        let export=app.buttons["panorama-export"]
        XCTAssertTrue(export.wait(for:\.isEnabled,toEqual:true,timeout:90))
        #if PHOTONS_TEST_OPEN_EXPORTS
        XCTAssertFalse(export.label.contains("Omni"))
        #endif
        export.tap()
        #if PHOTONS_TEST_OPEN_EXPORTS
        XCTAssertFalse(app.buttons["confirm-export"].label.contains("Omni"))
        #endif
        app.buttons["confirm-export"].tap()
        let help=app.buttons["lcc.store.help"]
        XCTAssertTrue(help.waitForExistence(timeout:15));help.tap()
        app.buttons["lcc.store.skip"].tap()
        let panorama=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "photo-Sample-01_pano")).firstMatch
        XCTAssertTrue(panorama.waitForExistence(timeout:90))
        #if PHOTONS_TEST_OPEN_EXPORTS
        XCTAssertTrue(store.allTransactions().isEmpty)
        #endif
        if app.buttons["finish-selection"].exists {app.buttons["finish-selection"].tap()}
        panorama.doubleTap()
        XCTAssertTrue(app.staticTexts["captureAnnotation.panorama"].waitForExistence(timeout:15))
        XCTAssertFalse(x.isEnabled);XCTAssertFalse(y.isEnabled)
        XCTAssertTrue(app.buttons["captureAnnotation.body"].isEnabled)
        XCTAssertTrue(app.buttons["captureAnnotation.lens"].isEnabled)
        XCTAssertTrue(app.textFields["captureAnnotation.tilt"].isEnabled)
        XCTAssertTrue(app.textFields["captureAnnotation.swing"].isEnabled)
        app.buttons["grid-view"].tap()
        panorama.press(forDuration:0.7);first.tap()
        XCTAssertTrue(app.staticTexts["captureAnnotation.panorama"].wait(for:\.label,toEqual:"Camera shifts apply to 1 selected source photos.",timeout:10))
        XCTAssertTrue(x.isEnabled);XCTAssertEqual(Double(x.value as? String ?? ""),0)
    }

    @MainActor
    func testGridBatchCaptureReadingsWriteOnlyTheEditedAxis() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"]="en"
        app.launch();XCUIDevice.shared.orientation = .landscapeLeft
        let first=app.buttons["photo-Sample-01.tiff"],second=app.buttons["photo-Sample-02.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout:60))
        first.press(forDuration:0.7);second.tap()
        let field=app.textFields["captureAnnotation.shiftX"]
        if !field.waitForExistence(timeout:3) {app.buttons["toggle-inspector"].tap()}
        XCTAssertTrue(app.staticTexts["captureAnnotation.title"].wait(for:\.label,toEqual:"Capture annotations · 2 photos",timeout:10))
        field.tap();field.typeText("0")
        app.textFields["captureAnnotation.tilt"].tap()
        app.terminate()
        app.launchArguments=["--demo"];app.launch()
        XCTAssertTrue(first.waitForExistence(timeout:30))
        first.doubleTap()
        XCTAssertTrue(field.waitForExistence(timeout:10))
        XCTAssertEqual(Double(field.value as? String ?? ""),0)
        app.buttons["next-photo"].tap()
        XCTAssertTrue(app.staticTexts["current-photo-name"].wait(for:\.label,toEqual:"Sample-02.tiff",timeout:10))
        XCTAssertTrue(field.waitForExistence(timeout:10))
        XCTAssertEqual(Double(field.value as? String ?? ""),0)
        XCTAssertEqual(app.textFields["captureAnnotation.shiftY"].value as? String,app.textFields["captureAnnotation.shiftY"].placeholderValue)
    }

    @MainActor
    func testInlineCaptureAnnotationsFollowTheSelectedPhoto() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let photo = app.buttons["photo-Sample-02.tiff"]
        XCTAssertTrue(photo.waitForExistence(timeout: 60))
        photo.doubleTap()
        let shift = app.textFields["captureAnnotation.shiftX"]
        let tilt = app.textFields["captureAnnotation.tilt"]
        if !shift.waitForExistence(timeout: 5) { app.buttons["toggle-inspector"].tap() }
        XCTAssertTrue(shift.waitForExistence(timeout: 10))
        XCTAssertFalse(app.sheets.firstMatch.exists)
        func enter(_ text: String, in field: XCUIElement) {
            field.tap()
            if field.value as? String != field.placeholderValue {
                field.typeKey("a", modifierFlags: .command)
                field.typeText(XCUIKeyboardKey.delete.rawValue)
            }
            if !text.isEmpty { field.typeText(text) }
        }
        enter("0", in: shift)
        enter("-1.25", in: tilt)
        app.buttons["next-photo"].tap()
        XCTAssertTrue(tilt.waitForExistence(timeout: 10))
        XCTAssertEqual(tilt.value as? String, tilt.placeholderValue)
        app.buttons["previous-photo"].tap()
        XCTAssertTrue(shift.waitForExistence(timeout: 10))
        XCTAssertEqual(Double(shift.value as? String ?? ""), 0)
        XCTAssertEqual(Double(tilt.value as? String ?? ""), -1.25)

        // Clearing a previously confirmed zero must keep the other readings on this photo.
        enter("", in: shift)
        app.buttons["next-photo"].tap()
        XCTAssertTrue(app.staticTexts["current-photo-name"]
            .wait(for: \.label, toEqual: "Sample-03.tiff", timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        photo.doubleTap()
        XCTAssertTrue(tilt.waitForExistence(timeout: 10))
        XCTAssertEqual(shift.value as? String, shift.placeholderValue)
        XCTAssertEqual(Double(tilt.value as? String ?? ""), -1.25)
    }

    @MainActor
    func testStandaloneLCCTutorialsFollowTheSelectedMethod() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo", "--test-onboarding"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launchEnvironment["PHOTONS_GUIDE_TEST_BUILD"] = "lcc-" + UUID().uuidString
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let close = app.buttons["guide-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 20))
        close.tap()
        let photo = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(photo.waitForExistence(timeout: 60))
        photo.tap()
        app.buttons["tools-menu"].tap()
        app.buttons["LCC correction"].tap()
        let title = app.staticTexts["guide-step-title"]
        func check(_ expected: String) {
            XCTAssertTrue(title.wait(for: \.label, toEqual: expected, timeout: 10))
        }
        check("Choose a profile and sensor format")
        app.buttons["guide-next"].tap()
        check("Calculate a correction preview")
        app.buttons["guide-next"].tap()
        check("Refine the optical-field position")
        app.buttons["guide-next"].tap()
        check("Apply the reviewed correction")
        for _ in 0..<3 { app.buttons["guide-previous"].tap() }
        close.tap()
        let methods = app.segmentedControls["lcc.method"]
        methods.buttons["Matching LCC frame"].tap()
        check("Match the flat to the exposure")
        app.buttons["guide-next"].tap()
        check("Pick the matching flat file")
        app.buttons["guide-next"].tap()
        check("Run the flat correction")
        app.buttons["guide-previous"].tap()
        close.tap()
        methods.buttons["Lens profile"].tap()
        XCTAssertFalse(title.exists)
        app.buttons["tutorial.replay.lccProfile"].tap()
        check("Choose a profile and sensor format")
    }

    @MainActor
    func testAllGuidesSupportSwipingWithoutChangingPhotosOrPanorama() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo","--test-onboarding"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launchEnvironment["PHOTONS_GUIDE_TEST_BUILD"] = "swipe-" + UUID().uuidString
        app.launch(); XCUIDevice.shared.orientation = .landscapeLeft
        let title = app.staticTexts["guide-step-title"]
        func checkPages(_ first: String,_ second: String) {
            XCTAssertTrue(title.waitForExistence(timeout: 10)); XCTAssertEqual(title.label,first)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Swipe guide: \(first)"; shot.lifetime = .keepAlways; add(shot)
            func swipe(_ dx: CGFloat,_ dy: CGFloat = 0) {
                // Use actual screen coordinates: XCTest's ScrollView.swipe can incorrectly
                // clip a landscape callout in the right-hand inspector to portrait width.
                let frame = app.scrollViews["guide-step-detail"].frame
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(dx: frame.midX-dx/2,dy: frame.midY-dy/2))
                let end = origin.withOffset(CGVector(dx: frame.midX+dx/2,dy: frame.midY+dy/2))
                start.press(forDuration: 0.05,thenDragTo: end)
            }
            swipe(140); XCTAssertEqual(title.label,first,"First page must not wrap")
            swipe(-140); XCTAssertEqual(title.label,second)
            swipe(0,-80); XCTAssertEqual(title.label,second,"Vertical reading scroll must not turn the page")
            swipe(140); XCTAssertEqual(title.label,first)
            app.buttons["guide-next"].tap(); XCTAssertEqual(title.label,second,"Buttons remain available")
            app.buttons["guide-close"].tap()
        }
        checkPages("Welcome to Photons","Bring in your photos")
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        app.buttons["workspace-guide"].tap(); checkPages("Browse and select photos","Library and folders")
        XCTAssertEqual(first.value as? String,"Not selected")
        first.doubleTap(); XCTAssertTrue(app.otherElements["photo-canvas-container"].waitForExistence(timeout: 10))
        app.buttons["workspace-guide"].tap(); checkPages("View one photo","Choose a zoom level")
        XCTAssertEqual(app.staticTexts["current-photo-name"].label,"Sample-01.tiff","Guide swipes must not navigate the underlying photo")
        app.buttons["grid-view"].tap(); XCTAssertEqual(first.value as? String,"Selected")
        first.press(forDuration: 0.7); app.buttons["photo-Sample-02.tiff"].tap()
        app.buttons["panorama-tool"].tap()
        checkPages("Choose Shift for translated frames","Choose Perspective for camera rotation")
        app.buttons["choose-panorama-shift"].tap()
        checkPages("Panorama preview","Histogram")
        let export = app.buttons["panorama-export"]
        XCTAssertTrue(export.wait(for: \.isEnabled,toEqual:true,timeout:60))
        app.buttons["panorama-guide"].tap()
        XCTAssertEqual(title.label,"Panorama preview")
        app.buttons["guide-close"].tap()
        export.tap()
        checkPages("Choose the output format","Set the output size")
        XCTAssertTrue(app.buttons["confirm-export"].exists)
        app.buttons["close-panorama-export"].tap()
        export.tap()
        XCTAssertTrue(app.buttons["confirm-export"].waitForExistence(timeout:10))
        XCTAssertFalse(title.exists,"Reopening the export sheet should keep its tutorial dismissed")

    }
    @MainActor
    func testQuickStartAppearsOnceForEachBuildAndHelpCanReplay() throws {
        continueAfterFailure = false
        let token = UUID().uuidString
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo","--test-onboarding"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launchEnvironment["PHOTONS_GUIDE_TEST_BUILD"] = token + "-A"; app.launch()
        XCTAssertTrue(app.staticTexts["guide-step-title"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["guide-step-title"].label,"Welcome to Photons")
        for _ in 0..<4 { app.buttons["guide-next"].tap() }
        XCTAssertEqual(app.staticTexts["guide-step-title"].label,"Export and share")
        app.buttons["guide-next"].tap()
        XCTAssertEqual(app.staticTexts["guide-step-title"].label,"Help is always nearby")
        app.buttons["guide-next"].tap()
        XCTAssertEqual(app.staticTexts["guide-step-title"].label,"Find Settings")
        app.buttons["guide-next"].tap()
        for title in ["General","Library","Lens profiles"] {
            XCTAssertTrue(app.staticTexts["guide-step-title"].wait(for:\.label,toEqual:title,timeout:10))
            if title != "Lens profiles" {app.buttons["guide-next"].tap()}
        }
        app.buttons["guide-close"].tap()
        app.buttons["close-settings"].tap()
        XCTAssertTrue(app.buttons["photo-Sample-01.tiff"].waitForExistence(timeout: 60))
        app.terminate(); app.launchArguments = ["--demo","--test-onboarding"]; app.launch()
        XCTAssertTrue(app.buttons["photo-Sample-01.tiff"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["guide-close"].exists)
        app.buttons["workspace-guide"].tap(); XCTAssertTrue(app.buttons["guide-close"].exists)
        app.buttons["guide-close"].tap()
        app.buttons["settings-button"].tap()
        let replay = app.buttons["settings.help.replay"]
        XCTAssertTrue(replay.waitForExistence(timeout: 10))
        replay.tap()
        XCTAssertTrue(app.staticTexts["guide-step-title"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["guide-step-title"].label, "Welcome to Photons")
        app.buttons["guide-next"].tap()
        app.buttons["guide-close"].tap(); app.terminate()
        app.launchEnvironment["PHOTONS_GUIDE_TEST_BUILD"] = token + "-B"; app.launch()
        XCTAssertTrue(app.staticTexts["guide-step-title"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["guide-step-title"].label,"Welcome to Photons")
        app.buttons["guide-close"].tap()
    }
    @MainActor
    func testPanoramaPickerSelectsCameraFromCatalog() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"]="en"
        app.launch();XCUIDevice.shared.orientation = .landscapeLeft
        let first=app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout:60))
        first.press(forDuration:0.7);app.buttons["photo-Sample-02.tiff"].tap()
        app.buttons["panorama-tool"].tap();app.buttons["choose-panorama-shift"].tap()
        XCTAssertTrue(app.buttons["panorama-export"].wait(for:\.isEnabled,toEqual:true,timeout:90))
        let picker=app.buttons["cameraBody.picker"]
        XCTAssertTrue(picker.wait(for:\.isEnabled,toEqual:true,timeout:10))
        picker.tap()
        XCTAssertTrue(app.buttons["Alpa 12 XY"].waitForExistence(timeout:10))
        let target=ProcessInfo.processInfo.environment["PHOTONS_TEST_CAMERA_NAME"] ?? "Alpa 12 XY"
        let item=app.buttons[target]
        XCTAssertTrue(item.waitForExistence(timeout:10));item.tap()
        XCTAssertTrue(picker.label.contains(target) || picker.value as? String == target)
        print("Selected panorama camera",target)
    }

    @MainActor
    func testBindPhotosInlineInThePanoramaWorkspace() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.press(forDuration: 0.7)
        app.buttons["photo-Sample-02.tiff"].tap()
        app.buttons["panorama-tool"].tap()
        let editor = app.buttons["panorama.bind.open"]
        let start = app.buttons["choose-panorama-shift"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(editor.exists)
        start.tap()
        let export = app.buttons["panorama-export"]
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 60))
        let controls = app.scrollViews["panorama-controls"]
        func tap(_ element: XCUIElement) {
            for _ in 0..<4 where !element.isHittable { controls.swipeUp() }
            if !element.isHittable {
                for _ in 0..<6 where !element.isHittable { controls.swipeDown() }
            }
            XCTAssertTrue(element.isHittable)
            element.tap()
        }
        tap(editor)
        let horizontal = app.buttons["panorama.bind.add.row"]
        XCTAssertFalse(horizontal.isEnabled)
        tap(app.descendants(matching: .any)["shift-frame-0"].firstMatch)
        XCTAssertFalse(horizontal.isEnabled)
        tap(app.buttons["select-frame-1"])
        tap(horizontal)
        XCTAssertFalse(export.isEnabled)
        let remove = app.buttons["panorama.bind.remove.row.0"]
        XCTAssertTrue(remove.exists)
        tap(editor)
        XCTAssertFalse(remove.exists)
        tap(editor)
        tap(remove)
        XCTAssertTrue(export.isEnabled)

    }

    @MainActor
    func testLowConfidenceCanvasSupportsDragUndoAndApply() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo","--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch(); XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout:60))
        first.press(forDuration:0.7); app.buttons["photo-Sample-02.tiff"].tap()
        app.buttons["panorama-tool"].tap(); app.buttons["choose-panorama-shift"].tap()
        let export = app.buttons["panorama-export"]
        XCTAssertTrue(export.wait(for:\.isEnabled,toEqual:true,timeout:60))
        let open = app.buttons["panorama.placement.open"]
        for _ in 0..<4 where !open.isHittable { app.scrollViews["panorama-controls"].swipeUp() }
        open.tap()
        let photo = app.descendants(matching:.any)["panorama.placement.frame.0"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout:60))
        let start = photo.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:0.45))
        start.press(forDuration:0.15,thenDragTo:start.withOffset(CGVector(dx:30,dy:20)))
        let undo = app.buttons["panorama.placement.undo"]
        XCTAssertTrue(undo.wait(for:\.isEnabled,toEqual:true,timeout:20))
        undo.tap(); app.buttons["panorama.placement.apply"].tap()
        XCTAssertTrue(export.wait(for:\.isEnabled,toEqual:true,timeout:60))
        XCTAssertTrue(photo.waitForNonExistence(timeout:20))
    }

    func testPanoramaGuideHighlightsModulesWithoutChangingAlignment() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.press(forDuration: 0.7)
        app.buttons["photo-Sample-02.tiff"].tap(); app.buttons["panorama-tool"].tap()
        app.buttons["choose-panorama-shift"].tap()
        let help = app.buttons["panorama-guide"], export = app.buttons["panorama-export"]
        XCTAssertTrue(export.wait(for: \.isEnabled,toEqual: true,timeout: 60))
        let hdr = app.buttons["panorama-display-mode"].frame
        help.tap()
        var titles = Set<String>()
        for _ in 0..<20 {
            let title = app.staticTexts["guide-step-title"].label
            titles.insert(title)
            let highlight = app.otherElements["guide-highlight"]
            XCTAssertTrue(highlight.exists,title)
            if title == "HDR / SDR panorama preview" {
                XCTAssertEqual(highlight.frame.minX,hdr.minX,accuracy: 4)
                XCTAssertEqual(highlight.frame.minY,hdr.minY,accuracy: 4)
            }
            if title == "Drag relative positions" {
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Panorama draggable position tutorial"; shot.lifetime = .keepAlways; add(shot)
            }
            if title == "Render and export" {
                XCTAssertLessThan(highlight.frame.maxY,app.buttons["guide-close"].frame.minY)
            }
            if !app.buttons["guide-next"].isEnabled { break }
            app.buttons["guide-next"].tap()
        }
        XCTAssertTrue(titles.isSuperset(of: ["Panorama preview","Histogram","HDR / SDR panorama preview","Panorama controls","Camera and orientation","Drag relative positions","Select a frame and enter X / Y","Automatic or manually guided positions","Alignment options stay visible","Re-align to apply changes","Lens profile and LCC","Exposure and highlight brightness","Render and export"]))
        app.buttons["guide-close"].tap(); XCTAssertTrue(export.isEnabled)
        app.buttons["close-panorama"].tap()
        app.buttons["Discard Panorama"].tap()
        XCTAssertTrue(app.scrollViews["photo-grid"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testChinesePerspectiveGuideInPortrait() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "zh-Hans"; app.launch()
        XCUIDevice.shared.orientation = .portrait
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.press(forDuration: 0.7)
        app.buttons["photo-Sample-02.tiff"].tap(); app.buttons["panorama-tool"].tap()
        app.buttons["choose-panorama-perspective"].tap()
        XCTAssertTrue(app.buttons["panorama-guide"].wait(for: \.isEnabled,toEqual: true,timeout: 60))
        app.buttons["panorama-guide"].tap()
        var titles = Set<String>()
        for _ in 0..<16 {
            titles.insert(app.staticTexts["guide-step-title"].label)
            XCTAssertTrue(app.otherElements["guide-highlight"].exists)
            if !app.buttons["guide-next"].isEnabled { break }
            app.buttons["guide-next"].tap()
        }
        XCTAssertTrue(titles.contains("透视接片布局")); XCTAssertTrue(titles.contains("透视模式中的 LCC"))
        XCTAssertFalse(titles.contains("自动或手动约束解算"))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Chinese portrait panorama export guide"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(app.buttons["guide-close"].label,"关闭")
        app.buttons["guide-close"].tap(); app.buttons["close-panorama"].tap()
    }
    @MainActor
    func testWorkspaceGuidesCoverToolbarAndSinglePhotoGestures() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        let help = app.buttons["workspace-guide"]
        XCTAssertLessThan(help.frame.midX,app.buttons["import-photos"].frame.midX)
        help.tap()
        XCTAssertTrue(app.staticTexts["guide-step-title"].waitForExistence(timeout: 5))
        var titles = Set<String>()
        for _ in 0..<20 {
            titles.insert(app.staticTexts["guide-step-title"].label)
            XCTAssertTrue(app.otherElements["guide-highlight"].exists)
            if !app.buttons["guide-next"].isEnabled { break }
            app.buttons["guide-next"].tap()
        }
        XCTAssertTrue(titles.isSuperset(of: ["Browse and select photos","Library and folders","Grid view","Single-photo view","Replay this guide","Import photos","HDR / SDR preview","Start a panorama","Photo tools","Adjustments and history","Export and share","Settings and cache"]))
        let close = app.buttons["guide-close"]
        XCTAssertGreaterThan(close.frame.midX,app.frame.midX)
        XCTAssertGreaterThan(close.frame.midY,app.frame.midY)
        close.tap(); XCTAssertEqual(first.value as? String,"Not selected")
        first.doubleTap()
        XCTAssertTrue(app.otherElements["photo-canvas-container"].waitForExistence(timeout: 10))
        help.tap(); XCTAssertEqual(app.staticTexts["guide-step-title"].label,"View one photo")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@","swipe left or right")).firstMatch.exists)
        app.buttons["guide-next"].tap(); XCTAssertEqual(app.staticTexts["guide-step-title"].label,"Choose a zoom level")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Single photo zoom guide"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["guide-next"].tap(); XCTAssertEqual(app.staticTexts["guide-step-title"].label,"Move through the folder")
        close.tap(); XCTAssertTrue(app.otherElements["photo-canvas-container"].exists)
    }
    @MainActor
    func testGridSelectionKeepsCardFramesAndHonorsCollapsedInspector() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let cards = (1...3).map { app.buttons[String(format: "photo-Sample-%02d.tiff",$0)] }
        XCTAssertTrue(cards[0].waitForExistence(timeout: 60))
        let inspector = app.otherElements["workspace-inspector"], grid = app.scrollViews["photo-grid"]
        XCTAssertTrue(inspector.exists,"Wide grids reserve the inspector before any selection")
        let dockedFrames = cards.map(\.frame), dockedGridWidth = grid.frame.width
        func assertFrames(_ expected: [CGRect]) {
            for (card,frame) in zip(cards,expected) {
                XCTAssertEqual(card.frame.minX,frame.minX,accuracy: 0.5)
                XCTAssertEqual(card.frame.minY,frame.minY,accuracy: 0.5)
                XCTAssertEqual(card.frame.width,frame.width,accuracy: 0.5)
                XCTAssertEqual(card.frame.height,frame.height,accuracy: 0.5)
            }
        }
        cards[0].tap(); XCTAssertEqual(cards[0].value as? String,"Selected"); assertFrames(dockedFrames)
        cards[2].tap(); XCTAssertEqual(cards[2].value as? String,"Selected"); assertFrames(dockedFrames)
        let selected = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        selected.name = "Fixed grid with selected photo inspector"; selected.lifetime = .keepAlways; add(selected)
        cards[2].tap(); XCTAssertEqual(cards[2].value as? String,"Not selected"); assertFrames(dockedFrames)
        XCTAssertTrue(inspector.exists,"Deselecting empties the inspector without collapsing the grid")
        app.buttons["toggle-inspector"].tap()
        XCTAssertFalse(inspector.exists)
        XCTAssertGreaterThan(grid.frame.width,dockedGridWidth + 250)
        let expandedFrames = cards.map(\.frame)
        for (expanded,docked) in zip(expandedFrames,dockedFrames) {
            XCTAssertEqual(expanded.width,docked.width,accuracy: 0.5)
            XCTAssertEqual(expanded.height,docked.height,accuracy: 0.5)
        }
        cards[0].tap(); XCTAssertEqual(cards[0].value as? String,"Selected"); assertFrames(expandedFrames)
        XCTAssertFalse(inspector.exists,"Selection must respect the user's collapsed panel")
        app.buttons["toggle-inspector"].tap(); XCTAssertTrue(inspector.exists); assertFrames(dockedFrames)
        XCTAssertTrue(app.otherElements["RGB histogram"].exists)
        // Pinching remains an intentional size change, unlike selecting a photo.
        let oldWidth = cards[0].frame.width
        grid.pinch(withScale: oldWidth < 230 ? 1.5 : 0.65,velocity: oldWidth < 230 ? 1 : -1)
        XCTAssertGreaterThan(abs(cards[0].frame.width-oldWidth),oldWidth * 0.1)
    }
    @MainActor
    func testCompactGridFirstTapKeepsGridAndDoubleTapOpens() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .portrait
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        guard app.frame.width < 950 else { throw XCTSkip("Run on an iPad with a compact portrait width") }
        first.tap(); XCTAssertEqual(first.value as? String,"Selected")
        XCTAssertFalse(app.otherElements["RGB histogram"].exists)
        // These are deliberately separate single taps. With immediate feedback two
        // successive automation tap() calls can fall inside UIKit's double-tap window.
        Thread.sleep(forTimeInterval: 0.7)
        first.tap(); XCTAssertEqual(first.value as? String,"Not selected")
        first.doubleTap()
        XCTAssertTrue(app.descendants(matching: .any)["photo-canvas"].waitForExistence(timeout: 10))
        app.buttons["grid-view"].tap()
        app.buttons["toggle-inspector"].tap()
        XCTAssertTrue(app.otherElements["RGB histogram"].waitForExistence(timeout: 10))
        let inspector = app.otherElements["workspace-inspector"], grid = app.scrollViews["photo-grid"]
        XCTAssertLessThanOrEqual(grid.frame.maxY, inspector.frame.minY + 1)
        app.buttons["toggle-inspector"].tap()
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 5))
        XCTAssertEqual(first.value as? String,"Not selected")
    }
    @MainActor
    private func revealAdjustment(_ element: XCUIElement, in app: XCUIApplication,
                                  towardTop: Bool = false, alsoShowing companion: XCUIElement? = nil) {
        // The charts sit above the form in the side inspector and beside it
        // in portrait. Drag only in the form gutter, clear of chart and slider gestures.
        let form = app.descendants(matching: .any)["inspector-form"].firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 10))
        let high = form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.22))
        let low = form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.76))
        let bounds = form.frame.insetBy(dx: -1, dy: -1)
        for _ in 0..<16 {
            if element.exists && element.isHittable && bounds.contains(element.frame)
                && (companion?.exists ?? true) { return }
            (towardTop ? high : low).press(forDuration: 0.05, thenDragTo: towardTop ? low : high,
                                          withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(element.isHittable, "Cannot reach \(element) in the adjustment form")
    }

    @MainActor
    func testFilmInspectorEnablesStockControlsAndResetsInOneUndoStep() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let photo = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(photo.waitForExistence(timeout: 60))
        photo.doubleTap()
        let stock = app.buttons["adjust-film.stock"].firstMatch
        let reset = app.buttons["adjust-film.reset"]
        let exposure = app.sliders["adjust-film.exposure"]
        let field = app.textFields["adjust-film.exposure"]
        let inspector = app.otherElements["workspace-inspector"]
        let output = inspector.descendants(matching: .any)["histogram-plot"].firstMatch
        let meters = inspector.descendants(matching: .any).matching(identifier: "film.exposure.histogram")
        let meter = meters.firstMatch
        func assertStackedPlots() {
            XCTAssertTrue(output.waitForExistence(timeout: 5))
            XCTAssertTrue(meter.waitForExistence(timeout: 5))
            XCTAssertEqual(meters.count, 1)
            let top = output.frame, bottom = meter.frame
            XCTAssertFalse(top.isEmpty || bottom.isEmpty)
            XCTAssertGreaterThanOrEqual(bottom.minY, top.maxY)
            XCTAssertEqual(top.midX, bottom.midX, accuracy: 2)
            XCTAssertTrue(inspector.frame.insetBy(dx: -1, dy: -1).contains(top.union(bottom)))
        }
        let mtf = app.switches["adjust-film.mtf"].firstMatch
        let grain = app.switches["adjust-film.grain"].firstMatch
        revealAdjustment(stock, in: app, alsoShowing: exposure)
        XCTAssertTrue(stock.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        XCTAssertTrue(exposure.exists)
        XCTAssertFalse(exposure.isEnabled)
        XCTAssertFalse(meter.exists)
        stock.tap()
        let portra = app.buttons["Kodak Portra 400"].firstMatch
        XCTAssertTrue(portra.waitForExistence(timeout: 5))
        portra.tap()
        assertStackedPlots()
        let measured = NSPredicate(format: "value CONTAINS 'Estimated' AND value CONTAINS '+6.5' AND NOT (value CONTAINS 'No exposure data')")
        let meterReady = XCTNSPredicateExpectation(predicate: measured, object: meter)
        XCTAssertEqual(XCTWaiter.wait(for: [meterReady], timeout: 15), .completed)
        revealAdjustment(exposure, in: app)
        XCTAssertTrue(exposure.isEnabled)
        let plot = XCTAttachment(screenshot: inspector.screenshot())
        plot.name = "Film input and Portra 400 latitude"
        plot.lifetime = .keepAlways
        add(plot)
        exposure.adjust(toNormalizedSliderPosition: 0.75)
        let value = try XCTUnwrap(field.value as? String)
        XCTAssertNotEqual(value, "0")
        let outputY = output.frame.minY, inputY = meter.frame.minY
        let light = app.sliders["adjust-light.exposure"]
        revealAdjustment(light, in: app, towardTop: true)
        let originalLight = try XCTUnwrap(light.value as? String)
        light.adjust(toNormalizedSliderPosition: 0.45)
        XCTAssertNotEqual(light.value as? String, originalLight)
        assertStackedPlots()
        XCTAssertEqual(output.frame.minY, outputY, accuracy: 1)
        XCTAssertEqual(meter.frame.minY, inputY, accuracy: 1)
        revealAdjustment(mtf, in: app)
        mtf.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(mtf.value as? String, "1")
        revealAdjustment(grain, in: app)
        grain.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(grain.value as? String, "1")

        revealAdjustment(reset, in: app, towardTop: true)
        reset.tap()
        XCTAssertFalse(exposure.isEnabled)
        XCTAssertTrue(meter.waitForNonExistence(timeout: 5))
        XCTAssertTrue(output.exists)
        app.buttons["undo-edit"].tap()
        XCTAssertEqual(field.value as? String, value)
        assertStackedPlots()
        revealAdjustment(grain, in: app)
        XCTAssertEqual(grain.value as? String, "1")
        XCTAssertEqual(mtf.value as? String, "1")
        app.buttons["redo-edit"].tap()
        XCTAssertFalse(grain.isEnabled)
        XCTAssertFalse(mtf.isEnabled)
        XCTAssertTrue(meter.waitForNonExistence(timeout: 5))

        app.buttons["undo-edit"].tap()
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .landscapeLeft }
        // Compact windows start with the bottom inspector closed.
        if app.frame.width < 950 && !inspector.exists { app.buttons["toggle-inspector"].tap() }
        assertStackedPlots()
    }

    @MainActor
    func testDoubleTapExposureTrackAndTitleResetOnlyExposureAndUndoRestoresIt() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let photo = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(photo.waitForExistence(timeout: 45))
        photo.doubleTap()
        let slider = app.sliders["adjust-light.exposure"]
        let title = app.staticTexts["adjust-light.exposure"].firstMatch
        let field = app.textFields["adjust-light.exposure"]
        let temperature = app.sliders["Temperature"]
        revealAdjustment(temperature, in: app)
        XCTAssertTrue(temperature.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        temperature.adjust(toNormalizedSliderPosition: 0.3)
        let temperatureField = app.textFields["Temperature"]
        let displayed = try XCTUnwrap(temperatureField.value as? String).replacingOccurrences(of: ",", with: "")
        XCTAssertEqual(try XCTUnwrap(Double(displayed)), 3000, accuracy: 350, "30% of travel should land around 3000 K")
        let whiteBalance = temperature.value as? String
        revealAdjustment(slider, in: app)
        let initial = try XCTUnwrap(field.value as? String)
        slider.adjust(toNormalizedSliderPosition: 0.65)
        let edited = try XCTUnwrap(field.value as? String)
        XCTAssertNotEqual(initial, edited)
        // Tap away from the thumb so a spurious first-click edit would also appear in Undo.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.5)).doubleTap()
        XCTAssertEqual(field.value as? String, initial)
        revealAdjustment(temperature, in: app, towardTop: true)
        XCTAssertEqual(temperature.value as? String, whiteBalance)
        app.buttons["undo-edit"].tap()
        revealAdjustment(slider, in: app)
        XCTAssertEqual(field.value as? String, edited)
        title.doubleTap()
        XCTAssertEqual(field.value as? String, initial)
        revealAdjustment(temperature, in: app, towardTop: true)
        XCTAssertEqual(temperature.value as? String, whiteBalance)
    }

    @MainActor
    func testPortraitAdjustmentsDockBelowLivePhotoAndFollowRotation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        guard app.frame.width < 950 else { throw XCTSkip("Requires a compact portrait window") }
        first.doubleTap()
        let canvas = app.otherElements["photo-canvas-container"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let fullHeight = canvas.frame.height
        let toggle = app.buttons["toggle-inspector"], inspector = app.otherElements["workspace-inspector"]
        toggle.tap()
        XCTAssertTrue(inspector.waitForExistence(timeout: 5))
        XCTAssertEqual(inspector.frame.width, app.frame.width, accuracy: 2)
        XCTAssertLessThanOrEqual(canvas.frame.maxY, inspector.frame.minY + 1)
        XCTAssertGreaterThan(canvas.frame.height, fullHeight * 0.5)
        XCTAssertLessThan(canvas.frame.height, fullHeight - 100)
        let temperature = app.sliders["Temperature"]
        // Capture annotations precede white balance and fill the first page in portrait.
        revealAdjustment(temperature, in: app)
        XCTAssertTrue(temperature.isHittable)
        temperature.adjust(toNormalizedSliderPosition: 0.17)
        app.buttons["Transform"].tap()
        let rotate = app.buttons["Rotate clockwise"]
        revealAdjustment(rotate, in: app, towardTop: true)
        rotate.tap()
        XCTAssertTrue(app.staticTexts["zoom-state"].wait(for: \.label, toEqual: "Fit", timeout: 10))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Portrait photo with bottom adjustments"; preview.lifetime = .keepAlways; add(preview)

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(rotate.isHittable)
        XCTAssertLessThanOrEqual(canvas.frame.maxX, inspector.frame.minX + 1)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(rotate.isHittable)
        XCTAssertLessThanOrEqual(canvas.frame.maxY, inspector.frame.minY + 1)
        toggle.tap()
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 5))
        XCTAssertEqual(canvas.frame.height, fullHeight, accuracy: 1)
        XCTAssertEqual(app.staticTexts["current-photo-name"].label, "Sample-01.tiff")
        let fit = XCTAttachment(screenshot: app.screenshot())
        fit.name = "Portrait photo fit with adjustments closed"; fit.lifetime = .keepAlways; add(fit)
    }

    @MainActor
    func testGridDragDoesNotSelectPhoto() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        let start = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.65))
        start.press(forDuration: 0.05,thenDragTo: start.withOffset(CGVector(dx: 0,dy: -100)))
        XCTAssertEqual(first.value as? String,"Not selected")
        XCTAssertFalse(app.buttons["finish-selection"].exists)
        XCTAssertTrue(app.scrollViews["photo-grid"].exists)
        first.tap(); XCTAssertEqual(first.value as? String,"Selected")
    }
    @MainActor
    func testOptionalLargeRAWZoomAt100PercentDoesNotCrash() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo","--boston"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["toggle-sidebar"].waitForExistence(timeout: 15))
        app.buttons["toggle-sidebar"].tap()
        guard app.buttons["load-boston"].exists else { throw XCTSkip("Optional locally bundled 100 MP RAW fixture") }
        app.buttons["toggle-sidebar"].tap()
        let photo = app.buttons["photo-B0000628.3FR"]
        XCTAssertTrue(photo.waitForExistence(timeout: 120)); photo.doubleTap()
        let canvas = app.otherElements["photo-canvas-container"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        let viewport = canvas.descendants(matching: .any)["photo-canvas"].firstMatch
        let state = canvas.staticTexts["zoom-state"], notice = canvas.staticTexts["detail-status"]
        canvas.buttons["zoom-options"].tap(); app.buttons["100%"].tap()
        viewport.doubleTap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "100%",timeout: 10))
        XCTAssertTrue(notice.wait(for: \.label,toEqual: "Detail preview limited to 50% resolution",timeout: 60))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "100 percent RAW zoom with bounded detail"; shot.lifetime = .keepAlways; add(shot)
        viewport.swipeLeft()
        canvas.buttons["zoom-options"].tap(); app.buttons["200%"].tap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "200%",timeout: 10))
        XCTAssertTrue(notice.wait(for: \.label,toEqual: "Detail preview limited to 50% resolution",timeout: 60))
        app.buttons["display-mode"].tap()
        XCTAssertTrue(notice.wait(for: \.label,toEqual: "Detail preview limited to 50% resolution",timeout: 60))
        XCTAssertEqual(app.state,.runningForeground)
        canvas.buttons["zoom-fit"].tap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "Fit",timeout: 10))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 10))
        canvas.buttons["zoom-options"].tap(); app.buttons["100%"].tap()
        viewport.doubleTap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "100%",timeout: 10))
        XCTAssertTrue(notice.wait(for: \.label,toEqual: "Detail preview limited to 50% resolution",timeout: 60))
        XCTAssertEqual(app.state,.runningForeground)
    }
    @MainActor
    func testMultiSelectionTapsToggleWithoutOpeningPhotos() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"], second = app.buttons["photo-Sample-02.tiff"], third = app.buttons["photo-Sample-03.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.press(forDuration: 0.7)
        XCTAssertEqual(first.value as? String,"Selected")
        second.tap(); XCTAssertEqual(second.value as? String,"Selected")
        third.tap(); XCTAssertEqual(third.value as? String,"Selected")
        second.tap(); XCTAssertEqual(second.value as? String,"Not selected")
        third.tap(); XCTAssertEqual(third.value as? String,"Not selected")
        // Two quick taps are independent checkbox actions in selection mode.
        second.doubleTap(); XCTAssertEqual(second.value as? String,"Not selected")
        XCTAssertTrue(app.scrollViews["photo-grid"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["photo-canvas"].exists)
        app.buttons["finish-selection"].tap()
        second.doubleTap()
        XCTAssertTrue(app.descendants(matching: .any)["photo-canvas"].waitForExistence(timeout: 10))
    }
    @MainActor
    func testPanoramaZoomShowsPreviewNoticeAndFitClearsIt() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.press(forDuration: 0.7)
        app.buttons["photo-Sample-02.tiff"].tap(); app.buttons["panorama-tool"].tap()
        app.buttons["choose-panorama-shift"].tap()
        let preview = app.descendants(matching: .any)["panorama-preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 60))
        let canvas = app.otherElements["panorama-preview-container"]
        canvas.buttons["zoom-options"].tap(); app.buttons["200%"].tap()
        preview.doubleTap()
        let notice = canvas.staticTexts["detail-status"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertEqual(notice.label,"Previewing low-res stitch")
        XCTAssertFalse(app.staticTexts["Rendering detail…"].exists)
        canvas.buttons["zoom-fit"].tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        app.buttons["close-panorama"].tap()
    }
    @MainActor
    func testPanoramaHistogramStaysInsidePreviewAndFolds() throws {
        continueAfterFailure=false
        let app=XCUIApplication();app.launchArguments=["--demo","--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"]="en";app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first=app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout:60));first.press(forDuration:0.7)
        app.buttons["photo-Sample-02.tiff"].tap();app.buttons["panorama-tool"].tap()
        app.buttons["choose-panorama-shift"].tap()
        let toggle=app.buttons["panorama-histogram-toggle"],plot=app.otherElements["panorama-histogram"].descendants(matching:.any)["histogram-plot"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout:60));XCTAssertTrue(plot.exists)
        let controls=app.scrollViews["panorama-controls"]
        XCTAssertLessThanOrEqual(plot.frame.maxX,controls.frame.minX)
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Histogram inside preview";shot.lifetime = .keepAlways;add(shot)
        toggle.tap();XCTAssertTrue(plot.waitForNonExistence(timeout:5));XCTAssertTrue(toggle.exists)
        toggle.tap();XCTAssertTrue(plot.waitForExistence(timeout:5))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertLessThanOrEqual(plot.frame.maxX,controls.frame.minX)
        app.buttons["close-panorama"].tap()
    }
    @MainActor
    func testLanguageChangesImmediatelyAndSystemDefaultLocalizesQuickStart() throws {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo","--reset-demo","-AppleLanguages","(en)"]
        app.launch(); XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["photo-Sample-01.tiff"].waitForExistence(timeout: 60))
        app.buttons["settings-button"].tap(); app.buttons["interface-language"].tap(); app.buttons["English"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Language changes apply immediately."].waitForExistence(timeout: 5))
        app.buttons["close-settings"].tap(); app.buttons["photo-Sample-01.tiff"].tap()
        revealAdjustment(app.sliders["adjust-light.exposure"], in: app)
        app.buttons["settings-button"].tap(); app.buttons["interface-language"].tap(); app.buttons["简体中文"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["语言更改立即生效。"].waitForExistence(timeout: 5))
        app.buttons["close-settings"].tap()
        revealAdjustment(app.sliders["adjust-light.exposure"], in: app)
        XCTAssertTrue(app.staticTexts["曝光"].exists,"Cached adjustment titles must change too")
        app.buttons["workspace-guide"].tap(); XCTAssertEqual(app.staticTexts["guide-step-title"].label,"浏览与多选照片")
        app.buttons["guide-close"].tap(); app.buttons["settings-button"].tap()
        app.buttons["interface-language"].tap(); app.buttons["English"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Language changes apply immediately."].waitForExistence(timeout: 5))
        app.buttons["interface-language"].tap(); app.buttons["System default"].firstMatch.tap()
        app.buttons["close-settings"].tap(); app.terminate()
        app.launchArguments = ["--demo","--test-onboarding","-AppleLanguages","(zh-Hans)"]
        app.launchEnvironment["PHOTONS_GUIDE_TEST_BUILD"] = "system-language-" + UUID().uuidString
        app.launch()
        XCTAssertTrue(app.staticTexts["guide-step-title"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["guide-step-title"].label,"欢迎使用 Photons")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Device language Chinese quick start"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["guide-close"].tap()
        app.buttons["settings-button"].tap(); app.buttons["interface-language"].tap(); app.buttons["English"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Language changes apply immediately."].waitForExistence(timeout: 5))
    }
    @MainActor
    func testChineseInterfaceCoversBrowsingSettingsAndLensDetails() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "zh-Hans"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.tap()
        XCTAssertTrue(app.otherElements["RGB 直方图"].waitForExistence(timeout: 15))
        let histogram = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); histogram.name = "Chinese grid and inspector"; histogram.lifetime = .keepAlways; add(histogram)
        first.doubleTap(); app.buttons["zoom-options"].tap()
        XCTAssertTrue(app.buttons["自定义…"].waitForExistence(timeout: 5)); app.buttons["自定义…"].tap()
        XCTAssertTrue(app.navigationBars["自定义倍率"].waitForExistence(timeout: 5))
        app.buttons["取消"].firstMatch.tap()
        app.buttons["settings-button"].tap()
        XCTAssertTrue(app.buttons["interface-language"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["语言更改立即生效。"].exists)
        let settings = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); settings.name = "Chinese settings"; settings.lifetime = .keepAlways; add(settings)
        app.buttons["镜头配置"].firstMatch.tap()
        app.buttons["lens-profile-43A1CC00-1115-4000-8000-000000000001"].tap()
        XCTAssertTrue(app.staticTexts["标定机身"].waitForExistence(timeout: 10))
        let lens = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); lens.name = "Chinese lens profile"; lens.lifetime = .keepAlways; add(lens)
    }
    @MainActor
    func testLensProfileOpensMetadataCoverageAndCaptureDetails() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["photo-Sample-01.tiff"].waitForExistence(timeout: 60))
        app.buttons["settings-button"].tap(); app.buttons["Lens profiles"].firstMatch.tap()
        let profile = app.buttons["lens-profile-43A1CC00-1115-4000-8000-000000000001"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10)); profile.tap()
        XCTAssertTrue(app.staticTexts["Calibration body"].waitForExistence(timeout: 10))
        let capture = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-capture-")).firstMatch
        for _ in 0..<6 where !capture.isHittable { app.swipeUp() }
        XCTAssertTrue(capture.exists); capture.tap()
        XCTAssertTrue(app.staticTexts["Sensor size"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Lens profile capture details"; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor
    func testEditLensAperturePersistsAfterRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        func openEditor() {
            XCTAssertTrue(app.buttons["photo-Sample-01.tiff"].waitForExistence(timeout: 60))
            app.buttons["settings-button"].tap()
            app.buttons["Lens profiles"].firstMatch.tap()
            let lens = app.buttons["lens-profile-A060102A-B2E6-4408-A9C0-F151E042F87D"]
            XCTAssertTrue(lens.waitForExistence(timeout: 10))
            lens.tap()
            let edit = app.buttons["profile-edit-metadata"]
            XCTAssertTrue(edit.waitForExistence(timeout: 10))
            edit.tap()
        }
        let aperture = app.textFields["profile-edit-aperture"]
        let save = app.buttons["profile-save-metadata"]
        func enter(_ value: String) {
            aperture.tap()
            aperture.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + value)
        }
        openEditor()
        XCTAssertTrue(aperture.waitForExistence(timeout: 10))
        let initial = try XCTUnwrap(aperture.value as? String)
        let changed = initial == "5.6" ? "8" : "5.6"
        enter("0")
        XCTAssertFalse(save.isEnabled)
        enter(changed)
        save.tap()
        XCTAssertTrue(aperture.waitForNonExistence(timeout: 15))
        app.terminate()
        app.launchArguments = ["--demo"]
        app.launch()
        openEditor()
        XCTAssertTrue(aperture.waitForExistence(timeout: 10))
        XCTAssertEqual(aperture.value as? String, changed)
        enter(initial)
        save.tap()
        XCTAssertTrue(aperture.waitForNonExistence(timeout: 15))
    }

    @MainActor
    func testSettingsMeasuresAndClearsPreviewCache() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["photo-Sample-01.tiff"].waitForExistence(timeout: 60))
        app.buttons["settings-button"].tap()
        let clear = app.buttons["clear-preview-cache"]
        for _ in 0..<3 where !clear.isHittable { app.swipeUp() }
        XCTAssertTrue(clear.waitForExistence(timeout: 10)); clear.tap()
        app.buttons["confirm-clear-cache"].firstMatch.tap()
        let count = app.descendants(matching: .any)["cache-file-count"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"),object: count)],timeout: 10),.completed)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Preview cache settings"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["close-settings"].tap()
        XCTAssertTrue(app.buttons["photo-Sample-01.tiff"].waitForExistence(timeout: 5))
    }
    @MainActor
    func testHistogramShowsClippingAndTouchReadout() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.tap()
        let plot = app.descendants(matching: .any)["histogram-plot"].firstMatch
        XCTAssertTrue(plot.waitForExistence(timeout: 15)); plot.tap()
        XCTAssertTrue(app.descendants(matching: .any)["histogram-readout"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["histogram-clipping"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "iPad histogram details"; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor
    func testFoldersFilterMoveAndPersist() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        app.buttons["toggle-sidebar"].tap(); app.buttons["new-library-folder"].tap()
        let name = app.textFields["library-folder-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText("Travel")
        app.buttons["save-library-folder"].tap(); XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        first.press(forDuration: 0.7)
        app.buttons["move-to-folder"].tap(); app.buttons["Move to Travel"].tap()
        app.buttons["Travel"].firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["photo-Sample-02.tiff"].exists)
        app.buttons["Unfiled"].firstMatch.tap()
        XCTAssertTrue(app.buttons["photo-Sample-02.tiff"].waitForExistence(timeout: 5))
        XCTAssertFalse(first.exists)
    }
    @MainActor
    func testDoubleTapOpensPhotoAndSwipesNavigate() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.doubleTap()
        let name = app.staticTexts["current-photo-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10)); XCTAssertEqual(name.label,"Sample-01.tiff")
        let canvas = app.descendants(matching: .any)["photo-canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10)); canvas.swipeLeft()
        XCTAssertTrue(name.wait(for: \.label,toEqual: "Sample-02.tiff",timeout: 10))
        canvas.swipeRight()
        XCTAssertTrue(name.wait(for: \.label,toEqual: "Sample-01.tiff",timeout: 10))
        canvas.swipeRight()
        XCTAssertEqual(name.label,"Sample-01.tiff")
        XCTAssertFalse(app.buttons["previous-photo"].isEnabled)
    }
    @MainActor
    func testDoubleTapTogglesFitAndSelectedMagnification() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60)); first.doubleTap()
        let state = app.staticTexts["zoom-state"]
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        let canvas = app.descendants(matching: .any)["photo-canvas"].firstMatch
        app.buttons["zoom-options"].tap(); app.buttons["200%"].tap()
        XCTAssertEqual(state.label,"Fit")
        canvas.doubleTap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "200%",timeout: 10))
        canvas.doubleTap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "Fit",timeout: 10))
        app.buttons["zoom-options"].tap(); app.buttons["50%"].tap()
        canvas.doubleTap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "50%",timeout: 10))
        canvas.doubleTap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "Fit",timeout: 10))
        app.buttons["zoom-options"].tap(); app.buttons["Custom…"].tap()
        let input = app.textFields["zoom-custom-input"]
        input.tap(); input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,count: 3) + "150")
        XCTAssertEqual(input.value as? String,"150")
        app.buttons["zoom-custom-apply"].tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 5))
        canvas.doubleTap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "150%",timeout: 10))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Custom 150 percent magnification"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["zoom-fit"].tap()
        XCTAssertTrue(state.wait(for: \.label,toEqual: "Fit",timeout: 10))
    }
    @MainActor
    func testGridInspectorToggleDeselectsPhoto() throws {
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        func selection(_ value: String) {
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@",value),object: first)
            XCTAssertEqual(XCTWaiter.wait(for: [changed],timeout: 5),.completed)
        }
        first.tap()
        selection("Selected")
        XCTAssertTrue(app.otherElements["RGB histogram"].waitForExistence(timeout: 20))
        first.tap()
        selection("Not selected")
        XCTAssertFalse(app.otherElements["RGB histogram"].exists)
        first.tap()
        selection("Selected")
        app.buttons["toggle-inspector"].tap()
        selection("Not selected")
    }
    @MainActor
    func testSliceExportShowsOptionsAndCancelsBackToComposition() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        let second = app.buttons["photo-Sample-02.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.press(forDuration: 0.7)
        second.tap()
        XCTAssertEqual(second.value as? String, "Selected")
        app.buttons["tools-menu"].tap()
        let tool = app.buttons["slices-tool"]
        XCTAssertTrue(tool.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        tool.tap()

        let export = app.buttons["slices-export-selection"]
        let range = app.segmentedControls["slices-range"]
        let quality = app.sliders["slices-quality"]
        let format = app.buttons["export-format"]
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        XCTAssertFalse(range.exists)
        XCTAssertFalse(quality.exists)
        XCTAssertFalse(format.exists)
        let composition = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        composition.name = "Slice composition"
        composition.lifetime = .keepAlways
        add(composition)
        export.tap()

        XCTAssertTrue(range.waitForExistence(timeout: 10))
        range.buttons["HDR"].tap()
        XCTAssertTrue(quality.exists)
        XCTAssertFalse(app.buttons["export-size"].exists)
        format.tap()
        let png = app.buttons["PNG"]
        XCTAssertTrue(png.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["16-bit lossless linear DNG"].exists)
        png.tap()
        range.buttons["SDR"].tap()
        XCTAssertTrue(range.buttons["SDR"].isSelected)
        XCTAssertFalse(quality.exists)
        XCTAssertTrue(app.descendants(matching: .any)["slices-parent"].firstMatch.exists)
        let example = app.staticTexts["slices-example"]
        XCTAssertTrue(example.waitForExistence(timeout: 5))
        XCTAssertTrue(example.label.contains("slice_Sample-"), example.label)
        XCTAssertTrue(example.label.hasSuffix("_slice_001.png"), example.label)
        let confirm = app.buttons["confirm-export"]
        for _ in 0..<3 where !confirm.isHittable { app.swipeUp() }
        XCTAssertTrue(confirm.isHittable)
        XCTAssertTrue(confirm.isEnabled)
        let options = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        options.name = "SDR PNG slice export options"
        options.lifetime = .keepAlways
        add(options)
        app.buttons["slices-options-cancel"].tap()
        XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertFalse(confirm.exists)
        app.buttons["slices-close"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(first.value as? String, "Selected")
        XCTAssertEqual(second.value as? String, "Selected")
    }

    @MainActor
    func testPhotoExportShowsSampledEstimateAndRespondsToFormat() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.tap()
        app.buttons["export-photo"].tap()
        let label = app.staticTexts["export-size-estimate"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        let measured = NSPredicate(format: "label BEGINSWITH 'Estimated size:' AND NOT (label CONTAINS '–') AND NOT (label CONTAINS '—')")
        let initial = XCTNSPredicateExpectation(predicate: measured, object: label)
        XCTAssertEqual(XCTWaiter.wait(for: [initial], timeout: 30), .completed)
        let previous = label.label
        app.buttons["export-format"].tap()
        app.buttons["TIFF"].tap()
        let changed = NSCompoundPredicate(andPredicateWithSubpredicates: [measured, NSPredicate(format: "label != %@", previous)])
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: label)], timeout: 30), .completed)
    }

    @MainActor
    func testGridInspectorSelectionAndPanoramaWorkflow() async throws {
        let store = try subscriptionSession()
        defer { store.clearTransactions() }
        _ = try await store.buyProduct(identifier: "com.leoaokma.photons.omni.yearly")
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--demo", "--reset-demo"]; app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"; app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertFalse(app.buttons["panorama-tool"].exists)
        app.buttons["toggle-sidebar"].tap()
        XCTAssertTrue(app.buttons["All photographs"].waitForExistence(timeout: 5))
        app.buttons["toggle-sidebar"].tap()
        XCTAssertFalse(app.buttons["All photographs"].exists)
        let width = first.frame.width
        app.scrollViews["photo-grid"].pinch(withScale: width < 230 ? 1.5 : 0.65, velocity: width < 230 ? 1 : -1)
        XCTAssertGreaterThan(abs(first.frame.width - width), width * 0.1)

        first.tap()
        XCTAssertTrue(app.otherElements["RGB histogram"].waitForExistence(timeout: 30))
        first.tap()
        // A repeated single tap clears selection and its histogram.
        XCTAssertTrue(app.otherElements["RGB histogram"].waitForNonExistence(timeout: 5))
        first.press(forDuration: 0.7)
        XCTAssertTrue(app.buttons["finish-selection"].waitForExistence(timeout: 5))
        app.buttons["photo-Sample-02.tiff"].tap()
        XCTAssertTrue(app.buttons["panorama-tool"].waitForExistence(timeout: 5))
        app.buttons["panorama-tool"].tap()
        XCTAssertTrue(app.buttons["choose-panorama-shift"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["panorama-preview"].exists)
        app.buttons["choose-panorama-shift"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["panorama-preview"].waitForExistence(timeout: 90), app.debugDescription)
        let displayMode = app.buttons["panorama-display-mode"], originalMode = app.buttons["panorama-display-mode"].label
        displayMode.tap()
        XCTAssertNotEqual(displayMode.label,originalMode)
        displayMode.tap()
        XCTAssertEqual(displayMode.label,originalMode)
        let exposure = app.sliders["Exposure (EV)"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 5),app.debugDescription)
        exposure.adjust(toNormalizedSliderPosition: 0.625)
        let resetBrightness = app.buttons["reset-panorama-brightness"]
        XCTAssertTrue(resetBrightness.isEnabled)
        let highlights = app.sliders["HDR highlight brightness (stops)"]
        highlights.adjust(toNormalizedSliderPosition: 0.25)
        let ready = NSPredicate(format: "enabled == true")
        XCTAssertTrue(app.buttons["panorama-export"].wait(for: \.isEnabled,toEqual: true,timeout: 15))
        let tone = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); tone.name = "Panorama exposure and HDR brightness"; tone.lifetime = .keepAlways; add(tone)
        resetBrightness.tap()
        XCTAssertFalse(resetBrightness.isEnabled)
        expectation(for: ready,evaluatedWith: app.buttons["panorama-export"])
        waitForExpectations(timeout: 15)
        for angle in [90,180,270,0] {
            let orientation = app.buttons["panorama.body.orientation.\(angle)"]
            XCTAssertTrue(orientation.exists)
            orientation.tap()
            XCTAssertEqual(orientation.value as? String,"Selected")
        }
        let angles = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); angles.name = "Body orientation diagrams"; angles.lifetime = .keepAlways; add(angles)
        let frame = app.descendants(matching: .any)["shift-frame-0"]
        XCTAssertTrue(frame.exists, app.debugDescription)
        let value = frame.value as? String
        let originalCenter = CGPoint(x: frame.frame.midX,y: frame.frame.midY)
        let start = frame.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 10, dy: -8)))
        XCTAssertNotEqual(frame.value as? String, value)
        XCTAssertEqual(frame.frame.midX-originalCenter.x,10,accuracy: 2)
        XCTAssertEqual(frame.frame.midY-originalCenter.y,-8,accuracy: 2)
        XCTAssertFalse(app.buttons["panorama-export"].isEnabled)
        let revert = app.buttons["revert-panorama-layout"]
        XCTAssertTrue(revert.isEnabled); revert.tap()
        XCTAssertEqual(frame.value as? String,value)
        XCTAssertEqual(frame.frame.midX,originalCenter.x,accuracy: 1)
        XCTAssertEqual(frame.frame.midY,originalCenter.y,accuracy: 1)
        XCTAssertFalse(revert.isEnabled)
        XCTAssertTrue(app.buttons["panorama-export"].isEnabled,"Revert restores the existing aligned preview immediately")
        // Grabbing away from the center must move the same geometric center by the finger delta.
        let corner = frame.coordinate(withNormalizedOffset: CGVector(dx: 0.2,dy: 0.25))
        corner.press(forDuration: 0.1,thenDragTo: corner.withOffset(CGVector(dx: 12,dy: 6)))
        XCTAssertEqual(frame.frame.midX-originalCenter.x,12,accuracy: 2)
        XCTAssertEqual(frame.frame.midY-originalCenter.y,6,accuracy: 2)
        revert.tap()
        XCTAssertEqual(frame.value as? String,value)
        let controls = app.scrollViews["panorama-controls"]
        func scrollControls() {
            // The diagram intentionally consumes drags over frames; scroll through the gutter.
            let start = controls.coordinate(withNormalizedOffset: CGVector(dx: 0.98,dy: 0.85))
            start.press(forDuration: 0.05,thenDragTo: controls.coordinate(withNormalizedOffset: CGVector(dx: 0.98,dy: 0.2)))
        }
        let xHint = app.buttons["panorama-shift-x"], yHint = app.buttons["panorama-shift-y"]
        if !xHint.isHittable { scrollControls() }
        let unknownY = yHint.value as? String
        xHint.tap()
        app.buttons["Maximum right"].tap()
        XCTAssertEqual(yHint.value as? String, unknownY)
        XCTAssertFalse(app.buttons["panorama-export"].isEnabled)
        // Clear the new hint and restore the display positions produced by registration.
        revert.tap()
        XCTAssertTrue(app.buttons["panorama-export"].isEnabled)
        scrollControls()
        let deghost = app.switches["panorama-deghost"]
        if !deghost.isHittable { scrollControls() }
        XCTAssertEqual(deghost.value as? String, "0")
        let exportButton = app.buttons["panorama-export"]
        for expected in ["1", "0"] {
            deghost.tap()
            XCTAssertEqual(deghost.value as? String, expected)
            XCTAssertTrue(exportButton.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        }
        let exposureMatch = app.switches["Match exposure"]
        if !exposureMatch.isHittable { scrollControls() }
        XCTAssertEqual(exposureMatch.value as? String, "1")
        exposureMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(exposureMatch.value as? String, "0", app.debugDescription)
        XCTAssertTrue(exportButton.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        let update = app.buttons["align-panorama"]
        XCTAssertEqual(update.label, "Update seams")
        update.tap()
        XCTAssertTrue(exportButton.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        XCTAssertEqual(update.label, "Update alignment")
        let softness = app.sliders["Seam softness"]
        let initialSoftness = try XCTUnwrap(softness.value as? String)
        softness.adjust(toNormalizedSliderPosition: 0.8)
        XCTAssertNotEqual(softness.value as? String, initialSoftness)
        XCTAssertFalse(exportButton.isEnabled)
        softness.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).doubleTap()
        XCTAssertEqual(softness.value as? String, initialSoftness)
        XCTAssertEqual(exposureMatch.value as? String, "0")
        XCTAssertTrue(exportButton.isEnabled)
        let crop = app.switches["panorama-crop-lcc"]
        if !crop.isHittable { scrollControls() }
        XCTAssertTrue(crop.exists)
        crop.tap()
        XCTAssertEqual(crop.value as? String,"1")
        XCTAssertFalse(app.buttons["panorama-export"].isEnabled, "A requested LCC crop must be applied before exporting")
        crop.tap()
        XCTAssertEqual(crop.value as? String,"0")
        XCTAssertTrue(app.buttons["panorama-export"].isEnabled)
        let workspace = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); workspace.name = "Large panorama workspace"; workspace.lifetime = .keepAlways; add(workspace)
        app.buttons["panorama-export"].tap()
        XCTAssertTrue(app.staticTexts["export-size-estimate"].waitForExistence(timeout: 5))
        app.buttons["export-size"].tap()
        app.buttons["Full resolution"].tap()
        app.buttons["confirm-export"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Saved ")).firstMatch.waitForExistence(timeout: 90), app.debugDescription)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "iPad panorama workspace"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["settings-button"].tap()
        XCTAssertTrue(app.navigationBars["General"].waitForExistence(timeout: 5))
        app.buttons["Photo library"].firstMatch.tap()
        XCTAssertTrue(app.switches["Skip duplicate imports"].waitForExistence(timeout: 5))
        app.buttons["Lens profiles"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Import lens profile"].waitForExistence(timeout: 5))
        let settings = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); settings.name = "Full-screen settings tabs"; settings.lifetime = .keepAlways; add(settings)
        app.buttons["close-settings"].tap()
        app.buttons["grid-view"].tap()
        app.buttons["panorama-tool"].tap()
        app.buttons["choose-panorama-perspective"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["panorama-preview"].waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["body-shift-diagram"].exists)
        XCTAssertTrue(app.navigationBars["Perspective panorama"].exists)
        app.buttons["close-panorama"].tap()
    }
}

extension IPadUITests {
    @MainActor
    func testGlobalComparisonDividerPreservesZoomAndExitsOnNextPhoto() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo"]
        app.launchEnvironment["PHOTONS_LANGUAGE"] = "en"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let first = app.buttons["photo-Sample-01.tiff"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        first.doubleTap()
        let compare = app.buttons["photo-comparison"]
        XCTAssertTrue(compare.waitForExistence(timeout: 15))
        XCTAssertEqual(compare.label,"Compare original and edited photo")
        let canvas = app.descendants(matching: .any)["photo-canvas"].firstMatch
        app.buttons["zoom-options"].tap(); app.buttons["200%"].tap()
        canvas.doubleTap()
        let zoom = app.staticTexts["zoom-state"]
        XCTAssertTrue(zoom.wait(for: \.label,toEqual: "200%",timeout: 10))
        compare.tap()
        let divider = app.descendants(matching: .any)["photo-comparison-divider"].firstMatch
        XCTAssertTrue(divider.waitForExistence(timeout: 20))
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.5))
        let previousX = divider.frame.midX
        start.press(forDuration: 0.15,thenDragTo: start.withOffset(CGVector(dx: 70,dy: 0)))
        XCTAssertGreaterThan(divider.frame.midX,previousX + 20)
        XCTAssertEqual(zoom.label,"200%")
        app.buttons["next-photo"].tap()
        XCTAssertTrue(app.staticTexts["current-photo-name"].wait(for: \.label,toEqual: "Sample-02.tiff",timeout: 10))
        XCTAssertTrue(divider.waitForNonExistence(timeout: 5))
        XCTAssertFalse(compare.isSelected)
    }
}
