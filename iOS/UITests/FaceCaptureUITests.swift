import XCTest

/// Drives the app on the replay source: the synthetic recording goes through the same
/// engine, recorder and library as a live take. No camera or microphone is used.
@MainActor final class FaceCaptureUITests: XCTestCase {
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-replaySynthetic", "-resetState"] + extra
        app.launch()
        return app
    }

    func testFirstRunListsCapabilitiesAndPrivacy() {
        continueAfterFailure = false
        let app = launch()
        let proceed = app.buttons["firstRunContinue"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 30))
        func shows(_ text: String) -> Bool {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(shows("What Face Capture records"))
        XCTAssertTrue(shows("No video and no face mesh are saved"))
        app.swipeUp()
        XCTAssertTrue(shows("personal data"))
        app.swipeUp()
        XCTAssertTrue(shows("Face tracking"))
        XCTAssertTrue(shows("TrueDepth"))
        XCTAssertTrue(shows("LiDAR"))
        app.buttons["firstRunContinue"].tap()
        XCTAssertTrue(app.buttons["recordButton"].waitForExistence(timeout: 10))
    }

    #if DEBUG && targetEnvironment(simulator)
    func testReviewFindsSensorStallWithNoFlaggedFrames() {
        continueAfterFailure = false
        let app = launch(["-skipFirstRun", "-reviewSensorStall"])
        let library = app.tabBars.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 20))
        library.tap()
        let review = app.buttons["reviewTake"]
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        review.tap()
        let frame = app.staticTexts["reviewFrame"]
        XCTAssertTrue(frame.waitForExistence(timeout: 10))
        XCTAssertEqual(frame.label, "Frame 1 of 4")
        XCTAssertFalse(app.buttons["reviewNextIssue"].exists)
        let gap = app.buttons["reviewNextGap"]
        XCTAssertTrue(gap.waitForExistence(timeout: 10))
        if !gap.isHittable { app.swipeUp() }
        gap.tap()
        let warning = app.descendants(matching: .any)["reviewActiveGap"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["reviewGapRange"].label, "0.100–0.300 s")
        XCTAssertEqual(frame.label, "Frame 2 of 4")
        if !warning.isHittable { app.swipeDown() }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Sensor stall in take review"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["reviewNext"].tap()
        XCTAssertEqual(frame.label, "Frame 3 of 4")
        XCTAssertTrue(warning.waitForNonExistence(timeout: 6))
        app.buttons["reviewDone"].tap()
    }
    #endif

    func testReplaySourcePlaysTheFixtureThroughATake() {
        continueAfterFailure = false
        let app = launch(["-skipFirstRun"])
        let record = app.buttons["recordButton"]
        XCTAssertTrue(record.waitForExistence(timeout: 20))
        XCTAssertEqual(app.staticTexts["prompterLine"].label, "Hold the door.")
        // The replay is running before a take starts: the badge and the bars are live.
        let badge = app.staticTexts["qualityBadge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        let live = NSPredicate(format: "label == %@", "Replay")
        wait(for: [expectation(for: live, evaluatedWith: badge)], timeout: 10)
        XCTAssertFalse(app.buttons["retakeButton"].isEnabled)
        record.tap()
        let phase = app.staticTexts["phaseLabel"]
        // The 1.5 s neutral countdown can be over before the first query returns, so only its end is awaited.
        wait(for: [expectation(for: NSPredicate(format: "label == %@", "Read the line"), evaluatedWith: phase)], timeout: 15)
        // The fixture's 4 Hz jaw is among the most active coefficients once reading starts.
        XCTAssertTrue(app.staticTexts["jawOpen"].waitForExistence(timeout: 5))
        sleep(1)
        record.tap()
        let saved = app.staticTexts["takeSaved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        XCTAssertTrue(saved.label.hasPrefix("Saved take 1: "), saved.label)
        XCTAssertTrue(saved.label.hasSuffix(" 0 dropped"), saved.label)
        XCTAssertTrue(app.buttons["retakeButton"].isEnabled)

        app.tabBars.buttons["Library"].tap()
        let detail = app.staticTexts["takeDetail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.label.hasPrefix("Line 1, take 1 · "), detail.label)
        XCTAssertTrue(app.staticTexts["Hold the door."].exists)
        XCTAssertTrue(app.buttons["sendTake"].exists)

        app.buttons["reviewTake"].tap()
        let frame = app.staticTexts["reviewFrame"]
        XCTAssertTrue(frame.waitForExistence(timeout: 12))
        let initial = frame.label
        XCTAssertTrue(initial.hasPrefix("Frame 1 of "), initial)
        XCTAssertFalse(app.buttons["reviewPrevious"].isEnabled)
        app.buttons["reviewNext"].tap()
        XCTAssertTrue(frame.label.hasPrefix("Frame 2 of "), frame.label)
        app.buttons["reviewPrevious"].tap()
        XCTAssertEqual(frame.label, initial)
        app.buttons["reviewReading"].tap()
        XCTAssertNotEqual(frame.label, initial)
        let slider = app.sliders["reviewScrub"]
        XCTAssertTrue(slider.exists)
        slider.adjust(toNormalizedSliderPosition: 0.75)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Take review"
        shot.lifetime = .keepAlways
        add(shot)
        slider.adjust(toNormalizedSliderPosition: 0.05)
        let start = frame.label
        app.buttons["reviewMute"].tap()
        let play = app.buttons["reviewPlay"]
        play.tap()
        wait(for: [expectation(for: NSPredicate(format: "label != %@", start), evaluatedWith: frame)], timeout: 6)
        if play.label == "Pause" { play.tap() }
        app.buttons["reviewDone"].tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 8))

        // No Mac is paired, so the take offers the share sheet only, and Macs explains how to pair.
        XCTAssertFalse(app.buttons["sendToMac"].exists)
        app.tabBars.buttons["Macs"].tap()
        XCTAssertTrue(app.staticTexts["noMacs"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["scanCode"].exists)

        app.tabBars.buttons["Script"].tap()
        XCTAssertTrue(app.staticTexts["takes-1"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["takes-1"].label, "1 take")
        XCTAssertEqual(app.staticTexts["takes-2"].label, "No takes")

        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["deleteAll"].waitForExistence(timeout: 10))
        app.buttons["deleteAll"].tap()
        app.buttons["confirmDeleteSaved"].firstMatch.tap()
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["No captures"].waitForExistence(timeout: 10))
    }
}
