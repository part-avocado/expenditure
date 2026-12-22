import XCTest

/// Imports real receipt images through the on-device reader, then creates an invoice for the full amount.
final class ReimbursementFlowTests: XCTestCase {
    @MainActor func testReceiptsToInvoice() throws {
        let app = XCUIApplication()
        let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("SampleReceipts")
        app.launchArguments = ["-inMemory", "-name", "Alex Rivera", "-billTo", "Acme Corp, Accounts Payable", "-nextInvoiceNumber", "1"]
        app.launchEnvironment["SEED_RECEIPTS_DIR"] = samples.path
        app.launch()

        // 13.20 (after tip) + 1,226.69 + 52.90
        XCTAssertTrue(app.staticTexts["$1,292.79"].waitForExistence(timeout: 30))
        snapshot("1-home")

        // A plain tap offers every way to add a receipt.
        app.buttons["addReceipt"].tap()
        XCTAssertTrue(app.buttons["Photos"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Files"].exists)
        snapshot("1b-add-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(app.buttons["Photos"].waitForNonExistence(timeout: 5))

        app.staticTexts["Blue Bottle Coffee"].tap()
        XCTAssertEqual(app.textFields["amountField"].value as? String, "13.20")
        snapshot("2-receipt")

        // Items read from the photo, and editable in place.
        app.swipeUp()
        let latte = app.textFields.matching(NSPredicate(format: "value == 'Latte'")).firstMatch
        XCTAssertTrue(latte.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == 'Croissant'")).firstMatch.exists)
        latte.tap()
        latte.typeText(" (oat)")
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == 'Latte (oat)'")).firstMatch.exists)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        snapshot("2b-items")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["createInvoice"].tap()
        let confirm = app.buttons["confirmInvoice"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        snapshot("3-new-invoice")
        confirm.tap()

        XCTAssertTrue(app.buttons["sendInvoice"].waitForExistence(timeout: 10))
        snapshot("4-invoice")
        app.buttons["Done"].tap()

        XCTAssertTrue(app.staticTexts["INV-0001 · \(Date.now.formatted(.dateTime.month().day()))"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["unclaimedTotal"].exists)
        snapshot("5-home-after")
    }

    /// Saves a screenshot to $SCREENSHOT_DIR when it is set, for reviewing the UI.
    @MainActor private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
