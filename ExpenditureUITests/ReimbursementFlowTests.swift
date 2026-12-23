import XCTest

/// Imports real receipt images through the on-device reader, then sorts them onto two invoices for different people.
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
        // Like a finger, a tap at a point past the text puts the cursor at its end; `tap()` puts it at the start of a multi-line field.
        latte.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        latte.typeText(" (oat)")
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == 'Latte (oat)'")).firstMatch.exists)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        snapshot("2b-items")

        // A new item's price starts as a placeholder, so typing replaces it.
        app.buttons["Add Item"].tap()
        let prices = app.textFields.matching(identifier: "itemPrice")
        let newPrice = prices.element(boundBy: prices.count - 1)
        newPrice.tap()
        newPrice.typeText("4.05")
        XCTAssertEqual(newPrice.value as? String, "4.05")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        // The price is still there after leaving the receipt and coming back.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.staticTexts["Blue Bottle Coffee"].tap()
        XCTAssertTrue(app.textFields["amountField"].waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == '4.05'")).firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // The first invoice takes every receipt except the taxi.
        app.buttons["createInvoice"].tap()
        let confirm = app.buttons["confirmInvoice"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        row("$52.90", in: app).tap()
        snapshot("3-new-invoice")
        confirm.tap()
        let total = app.staticTexts["invoiceTotal"]
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertEqual(total.label, "Total, $1,239.89")

        // Rename it.
        let name = app.textFields["invoiceName"]
        name.tap()
        name.typeText("Client dinner")
        XCTAssertTrue(app.navigationBars["Client dinner"].waitForExistence(timeout: 5))
        snapshot("4-invoice")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // The second invoice starts empty, bills someone else, and takes the taxi afterwards.
        XCTAssertEqual(app.staticTexts["unclaimedTotal"].label, "$52.90")
        app.buttons["createInvoice"].tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        app.buttons["Deselect All"].tap()
        app.textFields["newInvoiceName"].tap()
        app.textFields["newInvoiceName"].typeText("Airport trip")
        let billTo = app.descendants(matching: .any)["newInvoiceBillTo"].firstMatch
        billTo.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        billTo.typeText(" and Globex")
        confirm.tap()
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertEqual(total.label, "Total, $0.00")
        XCTAssertFalse(app.buttons["previewInvoice"].isEnabled)
        snapshot("5-empty-invoice")
        row("$52.90", in: app).tap()
        XCTAssertEqual(total.label, "Total, $52.90")

        app.buttons["previewInvoice"].tap()
        XCTAssertTrue(app.buttons["sendInvoice"].waitForExistence(timeout: 10))
        snapshot("6-preview")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Each invoice keeps its own name, payer, and total.
        XCTAssertTrue(app.staticTexts["Airport trip"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Client dinner"].exists)
        XCTAssertTrue(app.staticTexts["$1,239.89"].exists)
        XCTAssertTrue(app.staticTexts["$52.90"].exists)
        XCTAssertTrue(app.staticTexts["Acme Corp, Accounts Payable"].exists)
        XCTAssertTrue(app.staticTexts["Acme Corp, Accounts Payable and Globex"].exists)
        XCTAssertFalse(app.staticTexts["unclaimedTotal"].exists)
        snapshot("7-home-after")

        // Moving a receipt changes both invoices.
        app.staticTexts["Client dinner"].tap()
        app.staticTexts["Blue Bottle Coffee"].tap()
        let picker = app.descendants(matching: .any)["invoicePicker"].firstMatch
        for _ in 0..<3 where !picker.exists || !picker.isHittable { app.swipeUp() }
        snapshot("8-receipt-invoice")
        picker.tap()
        app.buttons["Airport trip"].firstMatch.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertEqual(total.label, "Total, $1,226.69")

        // A paid invoice keeps its receipts.
        app.buttons["More"].tap()
        app.buttons["Mark as Paid"].tap()
        app.staticTexts["The French Laundry"].tap()
        for _ in 0..<3 where !picker.exists || !picker.isHittable { app.swipeUp() }
        XCTAssertFalse(picker.isEnabled)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(total.waitForExistence(timeout: 5))

        // Deleting an invoice returns its receipts to the list.
        app.buttons["More"].tap()
        app.buttons["Delete Invoice"].firstMatch.tap()
        let confirmDelete = app.buttons["Delete Invoice"].firstMatch
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 5))
        sleep(1)
        snapshot("9-delete")
        confirmDelete.tap()
        XCTAssertTrue(app.staticTexts["unclaimedTotal"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["unclaimedTotal"].label, "$1,226.69")
        XCTAssertTrue(app.staticTexts["$66.10"].exists)
        snapshot("10-home-end")
    }

    /// The receipt row with this amount, on the frontmost screen when a sheet covers another list.
    @MainActor private func row(_ amount: String, in app: XCUIApplication) -> XCUIElement {
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", amount))
        return rows.element(boundBy: max(0, rows.count - 1))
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
