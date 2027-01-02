import UIKit
import XCTest

/// Drives the main flows in the Simulator against throwaway in-memory ledgers.
/// `-ephemeral` starts empty and `-demo` starts from the fictional demo ledger.
final class FlowTests: XCTestCase {
    private let gap = "\u{00A0}"
    private let minus = "\u{2212}"

    @MainActor
    private func launch(_ arguments: String...) -> XCUIApplication {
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
    private func button(_ app: XCUIApplication, startingWith prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func assertExists(_ element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), message, file: file, line: line)
    }

    /// Whether a button with this label prefix can be tapped. A row under a sheet stays in the
    /// hierarchy, so existence alone does not say what the sheet offers.
    @MainActor
    private func offers(_ app: XCUIApplication, buttonStartingWith prefix: String) -> Bool {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).allElementsBoundByIndex
            .contains { $0.isHittable }
    }

    @MainActor
    private func type(_ keys: String, on app: XCUIApplication) {
        for key in keys {
            app.buttons[key == "," ? "Decimal separator" : String(key)].tap()
        }
    }

    @MainActor
    func testFirstExpenseThenEditAndDelete() {
        let app = launch("-ephemeral")

        // An empty ledger offers to add an account.
        app.buttons["Add an account"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Wallet")
        app.buttons["Save"].tap()
        assertExists(element(app, labelled: "Wallet, 0\(gap)$, default account"), "The new account is listed and starred")

        // With one account there is nowhere to transfer to, so the account is not offered
        // as its own destination.
        app.tabBars.buttons["Transactions"].tap()
        app.buttons["Add entry"].tap()
        app.buttons["TRANSFER"].tap()
        assertExists(
            app.staticTexts["A transfer needs a second account. Add one on the Accounts tab."],
            "A one-account ledger offers no transfer"
        )
        XCTAssertFalse(offers(app, buttonStartingWith: "Wallet"), "The only account is not a destination")

        // Add a category from the entry sheet and record an expense in it.
        app.buttons["EXPENSE"].tap()
        app.buttons["New category"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Food")
        app.buttons["Save"].tap()
        app.buttons["Food"].tap()
        type("12,5", on: app)
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "12,5\(gap)$")
        app.buttons["Save"].tap()

        // The row says what kind of entry it is and signs the amount, so it reads without color.
        let row = button(app, startingWith: "Expense, Food, Wallet")
        assertExists(row, "The expense appears in Transactions")
        XCTAssertEqual(row.label, "Expense, Food, Wallet, \(minus)12,50\(gap)$")
        assertExists(app.staticTexts["\(minus)12,50\(gap)$"], "The sign is on screen too")
        assertExists(element(app, labelled: "Ending balance, \(minus)12,50\(gap)$"), "The period card follows the entry")

        app.tabBars.buttons["Accounts"].tap()
        assertExists(element(app, labelled: "Wallet, \(minus)12,50\(gap)$, default account"), "The balance follows the entry")

        // Edit the amount.
        app.tabBars.buttons["Transactions"].tap()
        row.tap()
        app.buttons["Clear"].tap()
        type("20", on: app)
        app.buttons["Save"].tap()
        assertExists(button(app, startingWith: "Expense, Food, Wallet, \(minus)20\(gap)$"), "The edited amount is shown")

        // Delete it.
        button(app, startingWith: "Expense, Food, Wallet").tap()
        app.buttons["Delete entry"].tap()
        app.buttons["Delete"].tap()
        assertExists(app.staticTexts["No entries in this period."], "The list is empty after the delete")
        app.tabBars.buttons["Accounts"].tap()
        assertExists(element(app, labelled: "Wallet, 0\(gap)$, default account"), "The balance returns to zero")
    }

    @MainActor
    func testCrossCurrencyTransferBalanceAndStar() {
        let app = launch("-demo", "-tab", "accounts")

        button(app, startingWith: "Cash, 114,30").tap()
        app.buttons["account-action-Transfer"].tap()
        // The source is fixed, so it is not among the destinations.
        assertExists(button(app, startingWith: "Trip fund"), "Other accounts are offered")
        XCTAssertFalse(offers(app, buttonStartingWith: "Cash"), "The source is not offered as the destination")
        button(app, startingWith: "Trip fund").tap()
        assertExists(app.buttons["Account, Cash"], "The transfer leaves the account it was started from")
        assertExists(app.buttons["Receiving account, Trip fund"], "It goes to the chosen account")

        // Different currencies ask for both amounts.
        type("55", on: app)
        app.buttons["Received amount"].tap()
        type("50", on: app)
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["59,30\(gap)$"], "The source balance drops by the sent amount")

        // Balance posts the difference as an adjustment. The field starts at the balance.
        app.buttons["account-action-Balance"].tap()
        let field = app.textFields["Actual balance"]
        assertExists(field, "The balance field opens")
        XCTAssertEqual(field.value as? String, "59,3", "The field starts at the balance through the chosen day")
        field.typeText("1")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["59,31\(gap)$"], "The balance matches what was typed")

        // The star moves the default account.
        app.buttons["Make default account"].tap()
        app.buttons["account-action-Transactions"].tap()
        assertExists(element(app, labelled: "Cash, 59\(gap)$"), "Transactions opens scoped to the account")
        assertExists(button(app, startingWith: "Balance adjustment, Cash, +0,01"), "The adjustment is listed")
        assertExists(
            button(app, startingWith: "Transfer from Cash to Trip fund, \(minus)55"),
            "The transfer is listed from the source side"
        )

        app.tabBars.buttons["Accounts"].tap()
        assertExists(element(app, labelled: "Cash, 59,31\(gap)$, default account"), "Cash is now the default")
        assertExists(element(app, labelled: "Trip fund, 261\(gap)€"), "The destination received its own amount")
    }

    @MainActor
    func testChangingTransferSourceCurrencyClearsTheAmount() {
        let app = launch("-demo", "-tab", "transactions", "-show", "transfer")
        type("5", on: app)
        app.buttons["Received amount"].tap()
        type("7", on: app)
        app.buttons["Account, Everyday card"].tap()
        app.buttons["Trip fund"].tap()
        XCTAssertEqual(app.buttons["Sent amount"].value as? String, "7")
        XCTAssertEqual(app.buttons["Received amount"].value as? String, "5")
        app.buttons["Save"].tap()

        button(app, startingWith: "Transfer from Trip fund to Everyday card, 7").tap()
        app.buttons["Account, Trip fund"].tap()
        app.buttons["Cash"].tap()
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "0\(gap)$")
        // Sent from the euro account again with nothing typed, the euros are asked for, and
        // the 5 dollars the transfer stored as received are still there. They used to go
        // with the field that the dollar account had emptied.
        app.buttons["Account, Cash"].tap()
        app.buttons["Trip fund"].tap()
        XCTAssertEqual(app.buttons["Sent amount"].value as? String, "0")
        XCTAssertEqual(app.buttons["Received amount"].value as? String, "5", "The receiving side never changed")
        app.buttons["Account, Trip fund"].tap()
        app.buttons["Cash"].tap()
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "0\(gap)$")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter an amount greater than zero."], "The old euro amount cannot be saved in dollars")
        type("5", on: app)
        app.buttons["Save"].tap()
        assertExists(button(app, startingWith: "Transfer from Cash to Everyday card, 5"), "The new dollar amount is saved")
    }

    /// A fictional export from the package's test fixtures.
    private func fixture(_ name: String) -> URL {
        Fixture.url(name)
    }

    /// 1 ÷ 12 × 1,5 is exactly 0,125. Rounding the quotient before the product used to save
    /// it as 0,12.
    @MainActor
    func testKeypadChainRoundsOnceAtItsEnd() {
        let app = launch("-demo", "-tab", "transactions", "-show", "entry")
        app.buttons["Groceries"].tap()
        let chain = ["1", "Divide", "1", "2", "Multiply", "1", "Decimal separator", "5"]
        for key in chain + ["Equals"] {
            app.buttons[key].tap()
        }
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "0,13\(gap)$", "The equals key rounds the exact result")

        // Save takes the same amount from a chain that is still open.
        app.buttons["Clear"].tap()
        for key in chain {
            app.buttons[key].tap()
        }
        app.buttons["Save"].tap()
        assertExists(
            button(app, startingWith: "Expense, Groceries, Everyday card, \(minus)0,13\(gap)$"),
            "The expense is booked at thirteen cents"
        )
    }

    /// A file with balances and no dated rows cannot suggest a day, so Import waits for one.
    @MainActor
    func testBalancesOnlyImportAsksForTheDay() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-balances.csv").path)

        assertExists(app.staticTexts["Accounts with a closing balance"], "The file summary is shown")
        let commit = app.buttons["Import"]
        assertExists(commit, "The import button is shown")
        XCTAssertFalse(commit.isEnabled, "Import waits for the balance day")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Total on ")).firstMatch.exists,
            "No day is assumed"
        )

        // The row reads as one button: its caption, then the action.
        XCTAssertEqual(button(app, startingWith: "Balances are as of").label, "Balances are as of, Choose a day")
        button(app, startingWith: "Balances are as of").tap()
        assertExists(
            app.staticTexts.matching(NSPredicate(
                format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Total on ", ", 17,50\(gap)$"
            )).firstMatch,
            "The chosen day is named and the balances are totalled for it"
        )
        XCTAssertTrue(commit.isEnabled, "Import is available once a day is set")
        commit.tap()
        assertExists(app.staticTexts["Imported 0 entries"], "The balances are saved without entries")
        app.buttons["Done"].tap()
        assertExists(button(app, startingWith: "Stage tin, 5\(gap)$"), "The first account opens at its balance")
        assertExists(button(app, startingWith: "Prop jar, 12,50\(gap)$"), "So does the second")
    }

    @MainActor
    func testImportOfTheFictionalExport() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-ledger.csv").path, "-importDelay", "4")

        assertExists(app.staticTexts["Accounts with a closing balance"], "The file summary is shown")
        let rate = app.textFields["import-rate-EUR"]
        assertExists(rate, "A rate is asked for the foreign currency")
        rate.tap()
        rate.typeText("1.25")
        let commit = app.buttons["Import"]
        if !commit.isHittable {
            app.swipeUp()
        }
        // The rates are not for this file alone, and the form says so before Import.
        let ratesNote = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "These rates value the file")).firstMatch
        assertExists(ratesNote, "The form says what the rates are used for")
        XCTAssertTrue(ratesNote.label.contains("also saved as your exchange rates from that day on"), ratesNote.label)
        // The balance day starts at the latest day in the file, not at today.
        assertExists(app.staticTexts["Total on 2 March 2024, 17,50\(gap)$"], "The file's latest day is suggested")
        commit.tap()
        assertExists(app.buttons["Importing…"], "The batch is being prepared")
        XCTAssertFalse(app.textFields["import-currency"].isEnabled)
        XCTAssertFalse(app.datePickers["import-cutoff"].isEnabled)
        XCTAssertFalse(rate.isEnabled)
        XCTAssertTrue(app.buttons["Cancel"].isEnabled)
        assertExists(app.staticTexts["Imported 4 entries"], "The import reports what it saved")
        app.buttons["Done"].tap()

        // Closing balances match the file, and the total uses the rate.
        assertExists(button(app, startingWith: "Pocket EUR, 6\(gap)€"), "The first account closes at the file's balance")
        assertExists(button(app, startingWith: "Envelope USD, 10\(gap)$"), "The second account closes at the file's balance")
        assertExists(app.staticTexts["17,50\(gap)$"], "The total values the foreign balance at the rate")

        app.tabBars.buttons["Transactions"].tap()
        assertExists(element(app, labelled: "Starting balance, 6,50\(gap)$"), "The opening value is inferred")
        assertExists(element(app, labelled: "Ending balance, 17,50\(gap)$"), "The ending value matches the total")
    }

    @MainActor
    func testScheduledIncomeStaysOutOfCurrentBalances() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-scheduled.csv").path)
        app.buttons["Import"].tap()
        assertExists(app.staticTexts["Imported 2 entries"], "Both entries are saved")
        app.buttons["Done"].tap()
        assertExists(element(app, labelled: "All accounts, 90\(gap)$"), "The header excludes future income")
        let account = button(app, startingWith: "Jar, 90\(gap)$")
        assertExists(account, "The row shows today's balance")
        account.tap()
        assertExists(app.staticTexts["90\(gap)$"], "The account card agrees")
        app.buttons["account-action-Balance"].tap()
        XCTAssertEqual(app.textFields["Actual balance"].value as? String, "90")
        app.buttons["Cancel"].tap()
        app.buttons["account-action-Transactions"].tap()
        assertExists(element(app, labelled: "Jar, 90\(gap)$"), "The scoped header agrees")
        assertExists(element(app, labelled: "Ending balance, 180\(gap)$"), "All time includes future income")
    }

    /// Replaces the default currency on the import screen.
    @MainActor
    private func setImportCurrency(_ code: String, on app: XCUIApplication) {
        let field = app.textFields["import-currency"]
        // Back to the top of the form. Further down the field can sit under the navigation
        // bar, where it still counts as hittable and a tap does not reach it. The first
        // section is told by where it is: its label never counts as hittable, so this
        // swiped four times whatever the form showed, and a swipe down on a form that is at
        // its top pulls the sheet. One run in nine closed the import that way.
        let top = app.staticTexts["Accounts with a closing balance"]
        let bar = app.navigationBars["Import from 1Money"]
        for _ in 0..<4 where !(top.exists && top.frame.minY >= bar.frame.maxY) {
            app.swipeDown()
        }
        // A tap at the right edge puts the cursor after the code.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + code)
        XCTAssertEqual(field.value as? String, code)
    }

    @MainActor
    private func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        for _ in 0..<4 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
    }

    /// 1.25 typed as USD per EUR used to stay in the field as JPY per EUR, and the import
    /// then valued everything with it.
    @MainActor
    func testImportRateBelongsToItsDefaultCurrency() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-ledger.csv").path)
        let rate = app.textFields["import-rate-EUR"]
        assertExists(rate, "A rate is asked for the foreign currency")
        rate.tap()
        rate.typeText("1.25")
        let dollars = app.staticTexts["Total on 2 March 2024, 17,50\(gap)$"]
        scroll(app, to: dollars)
        assertExists(dollars, "The balances are totalled at the typed rate")

        // In yen both currencies of the file are foreign, and neither has a rate yet.
        setImportCurrency("JPY", on: app)
        scroll(app, to: app.buttons["Import"])
        assertExists(app.textFields["import-rate-USD"], "The dollar now needs a rate too")
        XCTAssertEqual(rate.value as? String, "0", "The euro field is empty: only its placeholder shows")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Total on ")).firstMatch.exists,
            "No total is shown without rates"
        )
        app.buttons["Import"].tap()
        assertExists(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Enter a rate for ")).firstMatch,
            "The import asks for a missing rate"
        )

        // Back in dollars the quote that was typed for dollars is there again.
        setImportCurrency("USD", on: app)
        scroll(app, to: app.buttons["Import"])
        XCTAssertEqual(rate.value as? String, "1.25")
        assertExists(dollars, "The total is back")
        app.buttons["Import"].tap()
        assertExists(app.staticTexts["Imported 4 entries"], "The import goes through in dollars")
        app.buttons["Done"].tap()
        assertExists(app.staticTexts["17,50\(gap)$"], "The total uses the dollar rate")
    }

    /// The preview named a row it sets aside by its position among the transactions, which
    /// counts from zero: the first transaction of the file was `Row 0`. It is row 2 of the
    /// file, under the header.
    @MainActor
    func testImportNamesASkippedRowByItsRowInTheFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("skipped-row-\(UUID().uuidString).csv")
        let rows = [
            #""DATE","TYPE","FROM ACCOUNT","TO ACCOUNT / TO CATEGORY","AMOUNT","CURRENCY","AMOUNT 2","CURRENCY 2","TAGS","NOTES""#,
            #""02.03.2024","Expense","Stage wallet","Set supplies","-3","USD","3","USD","","""#,
            #""01.03.2024","Income","Stage wallet","Demo income","20","USD","20","USD","","""#,
            ",", ",",
            #""NAME","BALANCE","CURRENCY""#,
            #""Stage wallet","20","USD""#,
            ",",
        ]
        try Data(rows.joined(separator: "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let app = launch("-ephemeral", "-importFile", file.path)
        let header = app.staticTexts.matching(
            NSPredicate(format: "label ==[c] %@", "Rows that will be skipped (1)")
        ).firstMatch
        scroll(app, to: header)
        assertExists(header, "The preview counts the row it sets aside")
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Row ")).firstMatch
        assertExists(row, "The preview names the row")
        XCTAssertTrue(row.label.hasPrefix("Row 2 of the file: "), row.label)
        assertExists(
            app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH %@", "Rows are counted from the top of the file, its header row included")
            ).firstMatch,
            "It says how rows are counted"
        )
        keepScreenshot(of: app, named: "import-skipped-row")
    }

    /// `1` and `250` on two lines, pasted into an import rate, read `1 250` once the field
    /// had put a space where the break was, and the file was valued at 1250 dollars a euro.
    @MainActor
    func testImportRateTakesNoPastedLines() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-ledger.csv").path)
        let rate = app.textFields["import-rate-EUR"]
        assertExists(rate, "A rate is asked for the foreign currency")
        rate.tap()
        assertExists(app.keyboards.firstMatch, "The field takes the keyboard")

        UIPasteboard.general.string = "1\n250"
        let spot = rate.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let paste = app.menuItems["Paste"]
        for _ in 0..<3 where !paste.exists {
            spot.tap()
            _ = paste.waitForExistence(timeout: 2)
        }
        assertExists(paste, "The edit menu offers Paste")
        paste.tap()
        let refusal = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "The text on the clipboard is more than one line")
        ).firstMatch
        assertExists(refusal, "The form says, with the rates, why nothing was pasted")
        // The field that was pasted into sits right above the keyboard, and the line under
        // it was behind the keys.
        let keys = app.keyboards.firstMatch.frame
        let shown = NSPredicate { _, _ in refusal.frame.maxY <= keys.minY && refusal.frame.minY > 0 }
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation(for: shown, evaluatedWith: nil)], timeout: 5), .completed,
            "The message is above the keyboard: \(refusal.frame) over \(keys)"
        )
        XCTAssertEqual(rate.value as? String, "0", "The field is empty: only its placeholder shows")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Total on ")).firstMatch.exists,
            "Nothing is totalled at a rate of 1250"
        )
        keepScreenshot(of: app, named: "import-rate-pasted-lines")

        // A typed rate takes the message away and values the file.
        rate.typeText("1.25")
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 5), "The message goes with the next edit")
        let dollars = app.staticTexts["Total on 2 March 2024, 17,50\(gap)$"]
        scroll(app, to: dollars)
        assertExists(dollars, "The balances are totalled at the typed rate")
    }

    /// The import screen had one line for a paste that a rate field refused, and typing any
    /// rate took it away. With a euro and a pound rate to enter, a paste refused over the
    /// euro rate was no longer mentioned once the pound rate was typed, while the euro
    /// field still held what it held before. The clipboard here holds `1` and `250` as two
    /// items, which the field was handed as `1 250`.
    @MainActor
    func testRefusedImportRatePasteStaysWithItsField() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("two-rates-\(UUID().uuidString).csv")
        let rows = [
            #""DATE","TYPE","FROM ACCOUNT","TO ACCOUNT / TO CATEGORY","AMOUNT","CURRENCY","AMOUNT 2","CURRENCY 2","TAGS","NOTES""#,
            #""02.03.2024","Expense","Stage wallet","Set supplies","3","USD","3","USD","","""#,
            ",", ",",
            #""NAME","BALANCE","CURRENCY""#,
            #""Stage wallet","20","USD""#,
            #""Euro tin","4","EUR""#,
            #""Pound tin","10","GBP""#,
            ",",
        ]
        try Data(rows.joined(separator: "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let app = launch("-ephemeral", "-importFile", file.path)
        let euro = app.textFields["import-rate-EUR"]
        let pound = app.textFields["import-rate-GBP"]
        assertExists(euro, "A rate is asked for the euro")
        assertExists(pound, "And one for the pound")
        euro.tap()
        euro.typeText("1.25")

        func paste(_ items: [String], into field: XCUIElement) {
            UIPasteboard.general.strings = items
            XCTAssertEqual(UIPasteboard.general.numberOfItems, items.count, "The clipboard holds each text as an item")
            let spot = field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            let command = app.menuItems["Paste"]
            for _ in 0..<3 where !command.exists {
                spot.tap()
                _ = command.waitForExistence(timeout: 2)
            }
            assertExists(command, "The edit menu offers Paste")
            command.tap()
        }
        let refusal = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "The text on the clipboard is more than one line or more than one item")
        ).firstMatch
        func isAboveTheKeys() -> Bool {
            let keys = app.keyboards.firstMatch.frame
            let shown = NSPredicate { _, _ in refusal.exists && refusal.frame.maxY <= keys.minY && refusal.frame.minY > 0 }
            return XCTWaiter().wait(for: [expectation(for: shown, evaluatedWith: nil)], timeout: 5) == .completed
        }

        paste(["1", "250"], into: euro)
        assertExists(refusal, "The form says why nothing was pasted")
        XCTAssertTrue(isAboveTheKeys(), "The message is above the keyboard")
        XCTAssertEqual(euro.value as? String, "1.25", "The euro rate is as it was")
        // It is said under the euro field, which is above the pound field.
        XCTAssertGreaterThan(refusal.frame.minY, euro.frame.minY)
        XCTAssertLessThan(refusal.frame.maxY, pound.frame.maxY)

        // The pound rate is typed. The euro field has not changed, and still says so.
        pound.tap()
        pound.typeText("1.4")
        XCTAssertEqual(pound.value as? String, "1.4")
        XCTAssertTrue(refusal.exists, "Typing another rate leaves the message of the euro field")
        XCTAssertEqual(euro.value as? String, "1.25")
        keepScreenshot(of: app, named: "import-rate-refusal-stays")

        // Refused again in the pound field, the line moves under that field.
        paste(["1", "250"], into: pound)
        XCTAssertTrue(isAboveTheKeys(), "The message is above the keyboard again")
        XCTAssertEqual(pound.value as? String, "1.4", "The pound rate is as it was")
        XCTAssertGreaterThan(refusal.frame.minY, pound.frame.minY, "It is under the field that refused")
        // The euro rate changes, which is not the field it is about. A tap at the end of
        // a field puts the caret after its number.
        euro.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        euro.typeText("5")
        XCTAssertEqual(euro.value as? String, "1.255")
        XCTAssertTrue(refusal.exists, "Typing another rate leaves the message of the pound field")
        // It goes when its own field changes.
        pound.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        pound.typeText("5")
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 5), "The message goes when its field changes")
        XCTAssertEqual(pound.value as? String, "1.45")
    }

    /// Cancel used to close the sheet while the import went on and saved the file afterwards.
    /// `-importDelay` keeps the import preparing long enough to cancel it there.
    @MainActor
    func testCancelDuringImportSavesNothing() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-balances.csv").path, "-importDelay", "5")
        assertExists(app.staticTexts["Accounts with a closing balance"], "The file summary is shown")
        button(app, startingWith: "Balances are as of").tap()
        app.buttons["Import"].tap()
        assertExists(app.buttons["Importing…"], "The import is under way")
        app.buttons["Cancel"].tap()
        assertExists(app.staticTexts["No accounts yet"], "The sheet closes on the empty ledger")

        // Wait past the moment the import would have been saved.
        XCTAssertFalse(
            button(app, startingWith: "Stage tin").waitForExistence(timeout: 6), "Nothing is saved after Cancel"
        )
        XCTAssertTrue(app.staticTexts["No accounts yet"].exists, "The ledger is still empty")

        // The same file still imports when it is left to finish.
        app.terminate()
        let again = launch("-ephemeral", "-importFile", fixture("legacy-balances.csv").path, "-importDelay", "1")
        button(again, startingWith: "Balances are as of").tap()
        again.buttons["Import"].tap()
        assertExists(again.staticTexts["Imported 0 entries"], "An import that is not canceled is saved")
    }

    /// An account that only transactions name is imported archived at zero. The preview says
    /// so before the one import the ledger takes.
    @MainActor
    func testImportDisclosesAccountsWithoutAClosingBalance() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-unlisted.csv").path)
        let header = app.staticTexts.matching(
            NSPredicate(format: "label ==[c] %@", "Accounts without a closing balance (1)")
        ).firstMatch
        scroll(app, to: header)
        assertExists(header, "The preview counts the accounts it cannot match")
        assertExists(element(app, labelled: "Loan box, USD"), "It names the account and its currency")
        assertExists(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "imported archived, opening at zero")).firstMatch,
            "It says how the account is imported"
        )

        scroll(app, to: app.buttons["Import"])
        app.buttons["Import"].tap()
        assertExists(app.staticTexts["Imported 2 entries"], "The import reports what it saved")
        app.buttons["Done"].tap()
        assertExists(button(app, startingWith: "Stage wallet, 30\(gap)$"), "The listed account closes at its balance")
        assertExists(app.buttons["Archived (1)"], "The unlisted account is archived")
    }

    /// A file without a closing table states no balances. The recorded balance used to open
    /// at the reverse of the file's entries, so as to end at a zero nobody had stated.
    @MainActor
    func testFileWithoutClosingBalancesStartsFromZero() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-no-closings.csv").path)
        assertExists(app.staticTexts["Accounts with a closing balance"], "The file summary is shown")
        scroll(app, to: app.buttons["Import"])
        assertExists(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "all open at zero")).firstMatch,
            "The preview says where the balances start"
        )
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Total on ")).firstMatch.exists,
            "No total is made up for a file without balances"
        )
        app.buttons["Import"].tap()
        assertExists(app.staticTexts["Imported 1 entries"], "The import reports what it saved")
        app.buttons["Done"].tap()
        assertExists(app.buttons["Archived (1)"], "The account is archived")

        app.tabBars.buttons["Transactions"].tap()
        app.buttons["Period"].tap()
        app.buttons["All time"].tap()
        assertExists(button(app, startingWith: "Expense, Props, Stage wallet, \(minus)5"), "The expense is listed")
        assertExists(element(app, labelled: "Starting balance, 0\(gap)$"), "The recorded balance starts at zero")
        assertExists(element(app, labelled: "Ending balance, \(minus)5\(gap)$"), "It ends where the account does")
    }

    /// A trailing comma on the balance header and on its rows. They used to be set aside as
    /// bad transactions, and the account was imported archived at zero.
    @MainActor
    func testBalanceTableWithTrailingCommasIsRefused() {
        let app = launch("-ephemeral", "-importFile", fixture("legacy-trailing-commas.csv").path)
        assertExists(
            app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH %@", "The balance table needs a recognized header")
            ).firstMatch,
            "The import screen says what is wrong with the file"
        )
        XCTAssertFalse(app.buttons["Import"].exists, "There is nothing to import")
        XCTAssertTrue(app.buttons["Choose CSV file"].exists, "Another file can be chosen")
    }

    /// The period sheet holds the days its pickers show as ledger days, and its buttons
    /// send those: a day picked in the calendar, the same day when the picker opens on it
    /// again, and the range that opens on it at both ends.
    @MainActor
    func testPeriodSheetSendsTheDaysItsPickersShow() throws {
        let app = launch("-demo", "-tab", "transactions")
        let months = [
            "January", "February", "March", "April", "May", "June",
            "July", "August", "September", "October", "November", "December",
        ]
        let today = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        let (year, month, day) = (try XCTUnwrap(today.year), try XCTUnwrap(today.month), try XCTUnwrap(today.day))
        // The 15th of last month, as the sheet and the period chip read it.
        let pickedMonth = months[(month + 10) % 12]
        let pickedYear = month == 1 ? year - 1 : year
        let picked = "15 \(pickedMonth)" + (pickedYear == year ? "" : " \(pickedYear)")
        let period = app.buttons["Period"]

        period.tap()
        app.buttons["Today, \(day) \(months[month - 1])"].tap()
        XCTAssertEqual(period.value as? String, "TODAY")

        // The picker opens on today. The calendar is turned back a month, and the 15th picked.
        period.tap()
        app.buttons["Select day"].tap()
        assertExists(app.buttons["Previous Month"], "The calendar opens")
        app.buttons["Previous Month"].tap()
        let fifteenth = app.datePickers.buttons.matching(NSPredicate(format: "label MATCHES %@", ".*\\b15\\b.*"))
            .allElementsBoundByIndex.first { $0.isHittable }
        try XCTUnwrap(fifteenth, "The calendar shows the 15th").tap()
        keepScreenshot(of: app, named: "period-sheet-day-picked")
        app.buttons["Show this day"].tap()
        XCTAssertEqual(period.value as? String, picked.uppercased())

        // The sheet names that day, and the picker opens on it: sent again as it is shown,
        // it is the same day.
        period.tap()
        let tile = app.buttons["Select day, \(picked)"]
        assertExists(tile, "The sheet names the picked day")
        XCTAssertTrue(tile.isSelected)
        tile.tap()
        assertExists(app.buttons["Show this day"], "The day picker opens")
        app.buttons["Show this day"].tap()
        XCTAssertEqual(period.value as? String, picked.uppercased())

        // The range opens on the day in effect at both ends.
        period.tap()
        button(app, startingWith: "Select range").tap()
        assertExists(app.buttons["Show this range"], "The range pickers open")
        app.buttons["Show this range"].tap()
        XCTAssertEqual(
            period.value as? String, "15 \u{2013} 15 \(pickedMonth.prefix(3)) \(pickedYear)".uppercased()
        )
    }

    @MainActor
    func testSearchAndPeriod() {
        let app = launch("-demo", "-tab", "transactions")
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())

        app.buttons["Period"].tap()
        button(app, startingWith: "Year, ").tap()
        XCTAssertEqual(app.buttons["Period"].value as? String, "YEAR \(year)")
        app.buttons["Previous period"].tap()
        XCTAssertEqual(app.buttons["Period"].value as? String, "YEAR \(year - 1)")
        // The Year tile names this year. The reports cover the last one, and the sheet marks
        // the tile that shows those days.
        app.buttons["Period"].tap()
        let thisYear = button(app, startingWith: "Year, ")
        assertExists(thisYear, "The sheet opens")
        XCTAssertEqual(thisYear.label, "Year, Year \(year)")
        XCTAssertFalse(thisYear.isSelected, "This year is not the period in effect")
        let range = button(app, startingWith: "Select range, ")
        XCTAssertEqual(range.label, "Select range, 1 Jan – 31 Dec \(year - 1)")
        XCTAssertTrue(range.isSelected, "The tile with the days in effect is marked")
        keepScreenshot(of: app, named: "period-sheet-stepped-year")
        app.buttons["Close"].tap()
        app.buttons["Next period"].tap()
        app.buttons["Period"].tap()
        XCTAssertTrue(button(app, startingWith: "Year, ").isSelected, "Back on this year, its tile is marked")
        app.buttons["Close"].tap()

        app.buttons["Period"].tap()
        app.buttons["All time"].tap()
        XCTAssertEqual(app.buttons["Period"].value as? String, "ALL TIME")

        app.buttons["Search"].tap()
        app.textFields["Note, category, or account"].typeText("dentist")
        assertExists(button(app, startingWith: "Expense, Health, Everyday card, Dentist"), "Search finds the note")
        XCTAssertFalse(button(app, startingWith: "Expense, Groceries").exists, "Other entries are filtered out")

        app.buttons["Settings"].tap()
        app.buttons["Delete all data"].tap()
        app.buttons["Delete everything"].tap()
        assertExists(app.buttons["Search"], "Reset closes Settings and search")
        XCTAssertFalse(app.textFields["Note, category, or account"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        assertExists(app.staticTexts["No entries in this period."], "The new ledger has no filter")
        app.buttons["Search"].tap()
        XCTAssertEqual(app.textFields["Note, category, or account"].value as? String, "Note, category, or account")
    }

    /// The mean brightness of an image, from 0 for black to 1 for white.
    static func brightness(of image: UIImage) -> Double {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let source = image.cgImage,
              let context = CGContext(
                  data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return 0.5 }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        var total = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            total += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
                + 0.0722 * Double(pixels[index + 2])
        }
        return total / Double(side * side) / 255
    }

    /// Opens every screen from the demo ledger and keeps a screenshot of each, in light and dark
    /// and with the system's largest text size requested.
    @MainActor
    func testEveryScreenOpens() {
        continueAfterFailure = true
        let screens: [(name: String, arguments: [String], marker: String)] = [
            ("accounts", ["-tab", "accounts"], "Everyday card"),
            ("categories", ["-tab", "categories"], "Expenses"),
            ("transactions", ["-tab", "transactions"], "Starting balance"),
            ("overview", ["-tab", "overview"], "Net change"),
            ("entry-picker", ["-tab", "transactions", "-show", "entry"], "EXPENSE"),
            ("entry-form", ["-tab", "transactions", "-show", "form"], "Category, Groceries"),
            ("transfer-form", ["-tab", "transactions", "-show", "transfer"], "Received amount"),
            ("period", ["-tab", "transactions", "-show", "period"], "Select range"),
            ("settings", ["-tab", "accounts", "-show", "settings"], "Default currency"),
        ]
        let variants: [(name: String, isDark: Bool, arguments: [String])] = [
            ("light", false, ["-appearance", "light"]),
            ("dark", true, ["-appearance", "dark"]),
            ("large-text", false, [
                "-appearance", "light",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            ]),
        ]

        for variant in variants {
            for screen in screens {
                let app = XCUIApplication()
                app.launchArguments = ["-demo"] + screen.arguments + variant.arguments
                app.launch()
                let marker = app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label CONTAINS %@", screen.marker)).firstMatch
                XCTAssertTrue(
                    marker.waitForExistence(timeout: 5),
                    "\(screen.name) shows \(screen.marker) in \(variant.name)"
                )
                let screenshot = app.screenshot()
                let brightness = FlowTests.brightness(of: screenshot.image)
                if variant.isDark {
                    XCTAssertLessThan(brightness, 0.35, "\(screen.name) is dark in \(variant.name)")
                } else {
                    XCTAssertGreaterThan(brightness, 0.65, "\(screen.name) is light in \(variant.name)")
                }
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = "\(screen.name)-\(variant.name)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
