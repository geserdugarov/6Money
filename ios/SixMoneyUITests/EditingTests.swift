import XCTest

/// Persistence, editing, and Settings flows.
final class EditingTests: XCTestCase {
    private let gap = "\u{00A0}"
    private let minus = "\u{2212}"

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, labelled label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    private func button(_ app: XCUIApplication, startingWith prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func assertExists(_ element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), message, file: file, line: line)
    }

    /// Taps the first button with this label that is on screen. A tab bar item under a sheet
    /// can share a label with a row in the sheet.
    @MainActor
    private func tapVisible(_ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let matches = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label))
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 5), "\(label) exists", file: file, line: line)
        for candidate in matches.allElementsBoundByIndex where candidate.isHittable {
            candidate.tap()
            return
        }
        XCTFail("\(label) is not on screen", file: file, line: line)
    }

    /// Scrolls a form until the button is on screen, then taps it. Forms build rows lazily.
    @MainActor
    private func scrollToAndTap(_ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = app.buttons[label]
        for _ in 0..<5 where !(target.exists && target.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(target.exists && target.isHittable, "\(label) can be reached", file: file, line: line)
        target.tap()
    }

    /// Closes a half-height sheet by tapping the dimmed area above it.
    @MainActor
    private func dismissSheet(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
    }

    /// The names of ledger copies the tested app has staged for sharing, read from its own
    /// container. Another app's files, or those of another install of this project, are not
    /// this app's doing and do not count. Nil where the container cannot be seen.
    private func stagedExports() -> [String]? {
        guard let container = AppContainer.url else { return nil }
        let folder = container.appendingPathComponent("tmp/Export").path
        return (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }

    /// Waits for the staged copies to be removed. True right away where they cannot be seen.
    private func stagedExportsAreGone() -> Bool {
        for _ in 0..<20 where stagedExports()?.isEmpty == false {
            Thread.sleep(forTimeInterval: 0.25)
        }
        return stagedExports()?.isEmpty ?? true
    }

    @MainActor
    func testEntrySurvivesRelaunchOnALedgerFile() {
        // A fresh file in the app's temporary folder for this run.
        let arguments = ["-scratch", UUID().uuidString]
        var app = launch(arguments)

        app.buttons["Add an account"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Wallet")
        app.buttons["Save"].tap()
        assertExists(element(app, labelled: "Wallet, 0\(gap)$, default account"), "The account is saved")

        app.tabBars.buttons["Transactions"].tap()
        app.buttons["Add entry"].tap()
        app.buttons["New category"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Food")
        app.buttons["Save"].tap()
        app.buttons["Food"].tap()
        for key in ["7", "Add", "5", "Decimal separator", "5", "Equals"] {
            app.buttons[key].tap()
        }
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "12,5\(gap)$", "The keypad adds")
        app.buttons["Save"].tap()
        assertExists(button(app, startingWith: "Expense, Food, Wallet, \(minus)12,50"), "The expense is listed")

        app.terminate()
        app = launch(arguments)

        // A ledger with accounts opens on Transactions.
        assertExists(
            button(app, startingWith: "Expense, Food, Wallet, \(minus)12,50"),
            "The expense is still there after a relaunch"
        )
        app.tabBars.buttons["Accounts"].tap()
        assertExists(element(app, labelled: "Wallet, \(minus)12,50\(gap)$, default account"), "So is the balance")
    }

    @MainActor
    func testRenameAndArchiveAnAccount() {
        let app = launch(["-demo", "-tab", "accounts"])
        assertExists(app.staticTexts["3\(gap)490,86\(gap)$"], "The demo total is shown")

        button(app, startingWith: "Savings, ").tap()
        app.buttons["account-action-Edit"].tap()
        let name = app.textFields["Name"]
        assertExists(name, "The account form opens")
        name.tap()
        name.typeText(" plus")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Savings plus"], "The card shows the new name")

        app.buttons["account-action-Edit"].tap()
        scrollToAndTap(app, "Archive account")
        dismissSheet(app)

        assertExists(app.buttons["Archived (1)"], "The archived account moves out of the list")
        assertExists(app.staticTexts["1\(gap)890,86\(gap)$"], "The total leaves it out")
        XCTAssertFalse(button(app, startingWith: "Savings plus").exists)

        // An archived account takes no new entries, and a balance correction is one.
        app.buttons["Archived (1)"].tap()
        button(app, startingWith: "Savings plus").tap()
        assertExists(app.buttons["account-action-Transactions"], "The archived account still opens")
        for action in ["Balance", "Recharge", "Withdraw", "Transfer"] {
            XCTAssertFalse(app.buttons["account-action-\(action)"].isEnabled, "\(action) is off for an archived account")
        }
        XCTAssertTrue(app.buttons["account-action-Transactions"].isEnabled, "Its history stays open")
        XCTAssertTrue(app.buttons["account-action-Edit"].isEnabled, "It can be edited and restored")
        dismissSheet(app)

        // History keeps the account under its new name.
        app.tabBars.buttons["Transactions"].tap()
        app.buttons["Period"].tap()
        app.buttons["All time"].tap()
        app.buttons["Search"].tap()
        app.textFields["Note, category, or account"].typeText("savings plus")
        assertExists(
            button(app, startingWith: "Transfer from Everyday card to Savings plus, 700"),
            "Old transfers use the new name"
        )
    }

    /// The import dates its rates on the balance day, which a scheduled row puts in the
    /// future. That quote says nothing about today: the header asks for a rate instead of
    /// using it, and Settings shows and edits the rate for today, the day it saves one for.
    @MainActor
    func testFutureDatedRateDoesNotStandInForTodays() {
        let app = launch(["-ephemeral", "-importFile", Fixture.url("legacy-scheduled-foreign.csv").path])
        let imported = app.textFields["import-rate-EUR"]
        assertExists(imported, "A rate is asked for the foreign currency")
        imported.tap()
        imported.typeText("1.2")
        scrollToAndTap(app, "Import")
        assertExists(app.staticTexts["Imported 2 entries"], "Both entries are saved")
        app.buttons["Done"].tap()

        assertExists(button(app, startingWith: "Travel tin, 10\(gap)€"), "Today's balance leaves the scheduled income out")
        assertExists(element(app, labelled: "All accounts, Rate needed: EUR"), "No quote is in effect today")
        keepScreenshot(of: app, named: "accounts-rate-needed")

        app.buttons["Settings"].tap()
        tapVisible(app, "Exchange rates")
        let row = button(app, startingWith: "1 EUR")
        assertExists(row, "The foreign currency is listed")
        XCTAssertTrue(row.label.contains("Set a rate"), "Today has no rate: \(row.label)")
        XCTAssertTrue(row.label.contains("1,2\(gap)$ from 2 March 2099"), "The later quote is named as later: \(row.label)")

        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The rate form opens")
        XCTAssertEqual(field.value as? String, "0", "The later quote is not offered for today: only the placeholder shows")
        field.typeText("1.25")
        app.buttons["Save"].tap()
        assertExists(
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "1 EUR", "1,25\(gap)$")).firstMatch,
            "The list shows the rate saved for today"
        )
        XCTAssertTrue(row.label.contains("1,2\(gap)$ from 2 March 2099"), "The later quote is still there: \(row.label)")
        keepScreenshot(of: app, named: "rates-later-quote")

        // The form comes back with the rate it saved.
        row.tap()
        assertExists(field, "The rate form opens again")
        XCTAssertEqual(field.value as? String, "1,25")
        app.buttons["Cancel"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        assertExists(app.staticTexts["17,50\(gap)$"], "10 EUR at 1,25 and 5 USD")
        assertExists(element(app, labelled: "All accounts, 18\(gap)$"), "The header uses today's rate")
    }

    /// Archiving the last account used to bring back the first-run screen, with an import
    /// that a ledger holding anything refuses.
    @MainActor
    func testLedgerWithOnlyArchivedAccountsOffersRestore() {
        let app = launch(["-ephemeral"])
        assertExists(app.buttons["Import a 1Money CSV"], "A ledger that holds nothing offers the import")

        // Without an account there is no entry to start. The sheet says so and leads back
        // to Accounts. It used to open the picker, and then a form that no Save could leave.
        app.tabBars.buttons["Transactions"].tap()
        app.buttons["Add entry"].tap()
        assertExists(app.buttons["Go to Accounts"], "The entry sheet points to the Accounts tab")
        assertExists(element(app, containing: "Add one on the Accounts tab"), "It says what a new entry needs")
        XCTAssertFalse(app.buttons["EXPENSE"].exists, "No entry type is offered")
        app.buttons["Go to Accounts"].tap()
        assertExists(app.buttons["Import a 1Money CSV"], "The sheet closes on the Accounts tab")

        // A category alone is enough for the import to be refused, so it is not offered.
        app.tabBars.buttons["Categories"].tap()
        app.buttons["New category"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Food")
        app.buttons["Save"].tap()
        assertExists(button(app, startingWith: "Food"), "The category has its tile")
        app.tabBars.buttons["Accounts"].tap()
        assertExists(app.staticTexts["No accounts yet"], "There is still no account")
        XCTAssertFalse(app.buttons["Import a 1Money CSV"].exists, "The import is not offered to a ledger with a category")
        keepScreenshot(of: app, named: "accounts-none-with-a-category")

        app.buttons["Add an account"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Wallet")
        app.buttons["Save"].tap()

        // One expense, for the archived account to keep.
        app.tabBars.buttons["Categories"].tap()
        button(app, startingWith: "Food").tap()
        assertExists(app.buttons["Account, Wallet"], "With an account, the tile starts an entry on it")
        app.buttons["5"].tap()
        app.buttons["Save"].tap()
        app.tabBars.buttons["Accounts"].tap()

        button(app, startingWith: "Wallet, ").tap()
        app.buttons["account-action-Edit"].tap()
        scrollToAndTap(app, "Archive account")
        dismissSheet(app)

        assertExists(app.staticTexts["Every account is archived"], "The ledger is not called empty")
        XCTAssertFalse(app.staticTexts["No accounts yet"].exists)
        XCTAssertFalse(app.buttons["Import a 1Money CSV"].exists, "No import is offered")
        assertExists(button(app, startingWith: "Wallet, "), "The archived account is listed")
        XCTAssertEqual(button(app, startingWith: "Wallet, ").label, "Wallet, \(minus)5\(gap)$", "Archiving took its star")
        keepScreenshot(of: app, named: "accounts-all-archived")

        // A category tile opened a new entry with no account and an empty account menu. It
        // took an amount, and every Save said that the account no longer exists.
        app.tabBars.buttons["Categories"].tap()
        button(app, startingWith: "Food").tap()
        assertExists(app.buttons["Go to Accounts"], "The entry sheet points to the Accounts tab")
        assertExists(element(app, containing: "Restore one on the Accounts tab"), "It says what a new entry needs")
        XCTAssertFalse(app.buttons["Account, none"].exists, "No form without an account is opened")
        XCTAssertFalse(app.buttons["Save"].exists, "Nothing there can be saved")
        keepScreenshot(of: app, named: "entry-no-active-account")
        app.buttons["Cancel"].tap()
        // The same from the button that starts with the picker.
        app.tabBars.buttons["Transactions"].tap()
        app.buttons["Add entry"].tap()
        assertExists(app.buttons["Go to Accounts"], "The picker is not offered either")
        XCTAssertFalse(app.buttons["EXPENSE"].exists, "No entry type is offered")
        app.buttons["Cancel"].tap()
        // The entry that is on the archived account still opens, and saves.
        let kept = button(app, startingWith: "Expense, Food, Wallet")
        assertExists(kept, "The archived account keeps its entry")
        kept.tap()
        assertExists(app.buttons["Delete entry"], "The stored entry opens for editing")
        XCTAssertFalse(app.buttons["Go to Accounts"].exists)
        app.buttons["Clear"].tap()
        app.buttons["7"].tap()
        app.buttons["Save"].tap()
        assertExists(button(app, startingWith: "Expense, Food, Wallet, \(minus)7\(gap)$"), "Its edit is saved")
        // From the sheet to where an account is restored.
        app.buttons["Add entry"].tap()
        app.buttons["Go to Accounts"].tap()
        assertExists(app.staticTexts["Every account is archived"], "The sheet closes on the Accounts tab")

        app.buttons["Restore Wallet"].tap()
        XCTAssertTrue(app.buttons["Restore Wallet"].waitForNonExistence(timeout: 5), "The row left the archived list")
        assertExists(element(app, labelled: "Wallet, \(minus)7\(gap)$"), "The account is back in the list")
        XCTAssertFalse(app.staticTexts["Every account is archived"].exists)
        XCTAssertFalse(app.buttons["Archived (1)"].exists)

        // The restored account works like any other: it opens its actions.
        button(app, startingWith: "Wallet, ").tap()
        assertExists(app.buttons["account-action-Balance"], "The account sheet opens")
        XCTAssertTrue(app.buttons["account-action-Balance"].isEnabled, "A restored account takes a balance correction")
    }

    @MainActor
    func testRatesCategoriesExportAndDelete() {
        let app = launch(["-demo", "-tab", "accounts", "-show", "settings"])

        // A new rate revalues the foreign balance.
        tapVisible(app, "Exchange rates")
        button(app, startingWith: "1 EUR").tap()
        let rate = app.textFields.firstMatch
        assertExists(rate, "The rate form opens")
        rate.typeText("5")
        app.buttons["Save"].tap()
        assertExists(element(app, containing: "1,15\(gap)$"), "The list shows the new rate")
        app.navigationBars.buttons.firstMatch.tap()

        // Archive a category.
        tapVisible(app, "Categories")
        button(app, startingWith: "Clothes").tap()
        scrollToAndTap(app, "Archive category")
        assertExists(element(app, containing: "Archived"), "The category is marked archived")
        app.navigationBars.buttons.firstMatch.tap()

        // The export hands a ledger file to the share sheet.
        app.buttons["Export a copy of the ledger"].tap()
        assertExists(element(app, containing: "6Money-"), "The share sheet names the exported file")
        if AppContainer.isVisible {
            XCTAssertEqual(stagedExports()?.count, 1, "One copy is staged while the share sheet is open")
        }
        let close = app.buttons["Close"]
        if close.waitForExistence(timeout: 2) {
            close.tap()
        } else {
            app.swipeDown(velocity: .fast)
        }
        // The staged copy is the whole ledger. It goes when sharing ends.
        assertExists(app.buttons["Export a copy of the ledger"], "Settings is back")
        XCTAssertTrue(stagedExportsAreGone(), "No copy is left behind after the share sheet closes")

        app.buttons["Done"].tap()
        assertExists(app.staticTexts["3\(gap)501,41\(gap)$"], "211 EUR at 1,15 changes the total")

        // Delete everything. Settings was opened on the ledger that is gone and closes with it.
        app.buttons["Settings"].tap()
        app.buttons["Delete all data"].tap()
        app.buttons["Delete everything"].tap()
        assertExists(app.staticTexts["No accounts yet"], "The ledger is empty again")
        XCTAssertTrue(app.buttons["Delete all data"].waitForNonExistence(timeout: 5), "Settings closed with the old ledger")
        XCTAssertEqual(stagedExports() ?? [], [], "Deleting the data leaves no staged copy either")
    }
}
