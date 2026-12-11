import XCTest

final class DuolingoGateUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // Requires the simulator Photos library to contain exactly the 23 Phase 0
    // Duolingo screenshots and Photos access granted before launch:
    //   xcrun simctl addmedia booted samples/duolingo/*.PNG
    //   xcrun simctl privacy booted grant photos com.deechiang.ScreenshotVault
    func testScanIndexesAllAndDuolingoSearchReturnsEveryScreenshot() throws {
        let app = XCUIApplication()
        app.launch()

        addUIInterruptionMonitor(withDescription: "Photos access") { alert in
            for label in ["Allow Full Access", "Allow Access to All Photos", "Allow"] {
                let button = alert.buttons[label]
                if button.exists {
                    button.tap()
                    return true
                }
            }
            return false
        }

        app.tabBars.buttons["Scan"].tap()
        app.tap()

        let scanButton = app.buttons["scan.button"]
        XCTAssertTrue(scanButton.waitForExistence(timeout: 20), "scan button missing")
        scanButton.tap()
        app.tap()

        let indexed = app.staticTexts["stat.indexed"]
        XCTAssertTrue(indexed.waitForExistence(timeout: 20), "indexed stat missing")

        let indexedAll = expectation(
            for: NSPredicate(format: "label == %@", "23"),
            evaluatedWith: indexed
        )
        wait(for: [indexedAll], timeout: 300)

        XCTAssertEqual(app.staticTexts["stat.failed"].label, "0", "some screenshots failed")
        attachScreenshot(app, name: "scan-complete")

        app.tabBars.buttons["Search"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "search field missing")
        field.tap()
        field.typeText("duolingo")

        let header = app.staticTexts["search.resultsHeader"]
        XCTAssertTrue(header.waitForExistence(timeout: 30), "search returned nothing")
        let allHit = expectation(
            for: NSPredicate(format: "label == %@", "23 screenshots"),
            evaluatedWith: header
        )
        wait(for: [allHit], timeout: 60)
        attachScreenshot(app, name: "search-duolingo-23")

        app.cells.firstMatch.tap()
        XCTAssertTrue(
            app.staticTexts["Recognized text"].waitForExistence(timeout: 10),
            "detail screen has no OCR text"
        )
        attachScreenshot(app, name: "detail-ocr")
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
