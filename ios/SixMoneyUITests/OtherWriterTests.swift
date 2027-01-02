import LedgerCore
import LedgerStore
import OneMoneyCSV
import SQLite3
import UIKit
import XCTest

/// Holds a ledger file locked, as a writer does.
private final class FileLock {
    enum Kind: String {
        /// Against every other connection, as for the length of a commit. Reads by the app
        /// wait for it and then fail.
        case exclusive = "EXCLUSIVE"
        /// Against other writers, as while a change is being prepared. Commands from the
        /// app wait for it and then fail, and its reads go through.
        case write = "IMMEDIATE"
    }

    private var handle: OpaquePointer?

    init(path: String, _ kind: Kind = .exclusive) throws {
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(handle, "BEGIN \(kind.rawValue)", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close_v2(handle)
            handle = nil
            throw CocoaError(.fileLocking)
        }
    }

    func release() {
        sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
        sqlite3_close_v2(handle)
        handle = nil
    }

    deinit {
        release()
    }
}

/// Flows where the ledger file is written from outside the app: a second connection changes
/// it while the app has a form open, or fills it before the app starts. The app runs on a
/// scratch file in its temporary folder, which the test runner can reach in the Simulator only.
final class OtherWriterTests: XCTestCase {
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
    private func button(_ app: XCUIApplication, _ comparison: String, _ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label \(comparison) %@", text)).firstMatch
    }

    @MainActor
    private func assertExists(_ element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), message, file: file, line: line)
    }

    private func amount(_ text: String) throws -> Amount {
        try XCTUnwrap(Amount(text: text))
    }

    /// Where the app keeps the scratch ledger it was launched on.
    private func scratchPath(_ scratch: String) throws -> String {
        guard AppContainer.isVisible else {
            throw XCTSkip("The app's ledger file can be reached from the test runner only in the Simulator.")
        }
        let container = try XCTUnwrap(AppContainer.url, "The tested app's container was not found")
        let path = container.appendingPathComponent("tmp/scratch-\(scratch).sqlite").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "The app created its scratch ledger")
        return path
    }

    /// A second connection to the scratch ledger the app was launched on.
    private func otherConnection(to scratch: String) throws -> LedgerStore {
        try LedgerStore(path: try scratchPath(scratch), defaultCurrency: "USD")
    }

    /// Starts the app once, so that it creates its scratch ledger, and closes it again. What
    /// the test then writes through the returned connection is there when the app next opens.
    @MainActor
    private func emptyScratch() throws -> (name: String, store: LedgerStore) {
        let scratch = UUID().uuidString
        let app = launch(["-scratch", scratch])
        assertExists(app.staticTexts["No accounts yet"], "The first launch creates the ledger file")
        app.terminate()
        return (scratch, try otherConnection(to: scratch))
    }

    @MainActor
    private func text(_ parent: XCUIElement, startingWith prefix: String) -> XCUIElement {
        parent.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        for _ in 0..<4 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
    }

    @MainActor
    private func noteField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "entry-note").firstMatch
    }

    @MainActor
    private func type(_ keys: String, on app: XCUIApplication) {
        for key in keys {
            app.buttons[key == "," ? "Decimal separator" : String(key)].tap()
        }
    }

    /// Pastes `text` into a field through the edit menu, where a tap near its end puts the
    /// caret. The clipboard is the test runner's, and the Paste command is the app's.
    @MainActor
    private func paste(
        _ text: String, into field: XCUIElement, on app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        paste(items: [text], into: field, on: app, file: file, line: line)
    }

    /// Pastes a clipboard that holds each of `items` as a text of its own.
    @MainActor
    private func paste(
        items: [String], into field: XCUIElement, on app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        UIPasteboard.general.strings = items
        XCTAssertEqual(UIPasteboard.general.numberOfItems, items.count, "The clipboard holds each text as an item", file: file, line: line)
        let spot = field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let command = app.menuItems["Paste"]
        for _ in 0..<3 where !command.exists {
            spot.tap()
            _ = command.waitForExistence(timeout: 2)
        }
        assertExists(command, "The edit menu offers Paste", file: file, line: line)
        command.tap()
    }

    /// A wallet in dollars and one expense category, written through the other connection.
    private func walletAndFood(in other: LedgerStore) throws -> (wallet: UUID, food: UUID) {
        let wallet = try XCTUnwrap(try other.apply(.createAccount(
            AccountDraft(name: "Wallet", currency: "USD", icon: "banknote", color: "green")
        )))
        let food = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, name: "Food", icon: "cart", color: "sky")
        )))
        return (wallet, food)
    }

    /// A row and an editor both show a 5 USD expense when another connection makes it 750.
    /// Delete, from either, checked only that the entry was still there and removed the 750
    /// without showing it.
    @MainActor
    func testDeleteKeepsAnEntryThatAnotherWriterChanged() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)
        var draft = EntryDraft(kind: .expense, day: LedgerDay.today(), accountID: wallet, amount: Amount(5), categoryID: food)
        let entry = try XCTUnwrap(try other.apply(.recordEntry(draft)))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        let row = button(app, "BEGINSWITH", "Expense, Food, Wallet")
        assertExists(row, "The expense is listed")
        XCTAssertEqual(row.label, "Expense, Food, Wallet, \(minus)5\(gap)$")

        // From the row, which still shows the 5.
        draft.amount = Amount(750)
        try other.apply(.updateEntry(entry, draft))
        row.swipeLeft()
        let swiped = app.buttons["Delete"]
        if swiped.waitForExistence(timeout: 2) {
            swiped.tap()
        }
        let alert = app.alerts["That did not work"]
        assertExists(alert, "The app says that nothing was deleted")
        XCTAssertTrue(text(alert, startingWith: "This entry was changed somewhere else").exists)
        keepScreenshot(of: app, named: "row-delete-refused")
        alert.buttons["OK"].tap()
        assertExists(button(app, "BEGINSWITH", "Expense, Food, Wallet, \(minus)750"), "The row shows the entry as it is now")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entry(entry)?.postings[0].amount, Amount(-750), "The changed entry is kept")

        // From the editor, opened on the 750 and then passed by a 900.
        button(app, "BEGINSWITH", "Expense, Food, Wallet").tap()
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "750\(gap)$")
        draft.amount = Amount(900)
        try other.apply(.updateEntry(entry, draft))
        app.buttons["Delete entry"].tap()
        app.buttons["Delete"].tap()
        assertExists(
            text(app, startingWith: "This entry was changed somewhere else"), "The editor says why nothing was deleted"
        )
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "900\(gap)$", "The editor shows the entry as it is now")
        keepScreenshot(of: app, named: "entry-delete-refused")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entry(entry)?.postings[0].amount, Amount(-900), "The changed entry is kept")

        // What the editor shows now can be deleted.
        app.buttons["Delete entry"].tap()
        app.buttons["Delete"].tap()
        assertExists(app.staticTexts["No entries in this period."], "The entry is deleted")
        try other.refresh()
        XCTAssertNil(other.snapshot.entry(entry))
    }

    /// An account editor opens on a dollar account, and another connection makes it a euro
    /// account. Saving a new color here sent every field the editor held and put the dollars
    /// back. A category editor undid a rename the same way.
    @MainActor
    func testAccountAndCategoryEditorsKeepWhatAnotherWriterSaved() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)

        let app = launch(["-scratch", scratch, "-tab", "accounts"])
        button(app, "BEGINSWITH", "Wallet, ").tap()
        app.buttons["account-action-Edit"].tap()
        let currency = app.textFields["USD"]
        assertExists(currency, "The account form opens")
        XCTAssertEqual(currency.value as? String, "USD")
        try other.apply(.updateAccount(
            wallet, AccountDraft(name: "Wallet", currency: "EUR", icon: "banknote", color: "green")
        ))
        app.buttons["red"].tap()
        app.buttons["Save"].tap()
        assertExists(
            text(app, startingWith: "This account was changed somewhere else"), "The editor says why nothing was saved"
        )
        XCTAssertEqual(currency.value as? String, "EUR", "The editor shows the account as it is now")
        XCTAssertTrue(app.buttons["green"].isSelected, "Every field starts again from the account")
        keepScreenshot(of: app, named: "account-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.account(wallet)?.currency, "EUR", "The dollars were not put back")
        XCTAssertEqual(other.snapshot.account(wallet)?.color, "green")
        // The same change, made to the account as it is now, is saved beside the euros.
        app.buttons["red"].tap()
        app.buttons["Save"].tap()
        assertExists(element(app, labelled: "Wallet, 0\(gap)€, default account"), "The card shows the euro account")
        try other.refresh()
        XCTAssertEqual(other.snapshot.account(wallet)?.currency, "EUR")
        XCTAssertEqual(other.snapshot.account(wallet)?.color, "red")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()

        // The category editor, opened on Food before it is renamed elsewhere.
        app.buttons["Settings"].tap()
        // The tab bar under the sheet has a Categories button too.
        let link = app.buttons.matching(NSPredicate(format: "label == %@", "Categories")).allElementsBoundByIndex
            .first { $0.isHittable }
        try XCTUnwrap(link, "Settings lists the categories").tap()
        assertExists(button(app, "BEGINSWITH", "Food"), "The category is listed")
        button(app, "BEGINSWITH", "Food").tap()
        let name = app.textFields["Name"]
        assertExists(name, "The category form opens")
        XCTAssertEqual(name.value as? String, "Food")
        try other.apply(.updateCategory(food, CategoryDraft(kind: .expense, name: "Groceries", icon: "cart", color: "sky")))
        app.buttons["red"].tap()
        app.buttons["Save"].tap()
        assertExists(
            text(app, startingWith: "This category was changed somewhere else"), "The editor says why nothing was saved"
        )
        XCTAssertEqual(name.value as? String, "Groceries", "The editor shows the category as it is now")
        try other.refresh()
        XCTAssertEqual(other.snapshot.category(food)?.name, "Groceries", "The rename was not undone")
        XCTAssertEqual(other.snapshot.category(food)?.color, "sky")
        app.buttons["red"].tap()
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Groceries"), "The list shows the renamed category")
        try other.refresh()
        XCTAssertEqual(other.snapshot.category(food)?.name, "Groceries")
        XCTAssertEqual(other.snapshot.category(food)?.color, "red")
    }

    /// The Balance sheet opens at 100 USD, and another connection records an expense of 20.
    /// Save, with the field as it opened, sent the 100 as the real balance and posted an
    /// adjustment of +20 that undid the expense.
    @MainActor
    func testUntouchedBalanceFieldPostsNoCorrection() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)
        try other.apply(.setBalance(accountID: wallet, target: Amount(100), day: LedgerDay.today(), note: ""))

        let app = launch(["-scratch", scratch, "-tab", "accounts"])
        button(app, "BEGINSWITH", "Wallet, 100").tap()
        app.buttons["account-action-Balance"].tap()
        let field = app.textFields["Actual balance"]
        assertExists(field, "The Balance sheet opens")
        XCTAssertEqual(field.value as? String, "100")

        try other.apply(.recordEntry(
            EntryDraft(kind: .expense, day: LedgerDay.today(), accountID: wallet, amount: Amount(20), categoryID: food)
        ))
        app.buttons["Save"].tap()
        assertExists(
            app.staticTexts["The balance changed somewhere else while this was open. It is shown as it is now."],
            "Nothing was entered, so nothing is corrected"
        )
        XCTAssertEqual(field.value as? String, "80", "The field shows the balance the ledger holds now")
        keepScreenshot(of: app, named: "balance-untouched-after-another-writer")
        try other.refresh()
        XCTAssertEqual(other.snapshot.balance(of: wallet), Amount(80), "The expense stands")
        XCTAssertEqual(other.snapshot.entries.filter { $0.kind == .adjustment }.count, 1, "No correction was posted")
        // Saved again as it stands, the field has nothing to correct.
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["The balance already matches."], "The field repeats the ledger's balance")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entries.filter { $0.kind == .adjustment }.count, 1, "Still no correction")

        // A balance that is typed is a statement about the real account, and is corrected to.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "100")
        app.buttons["Save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "The sheet closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.balance(of: wallet), Amount(100))
        XCTAssertEqual(other.snapshot.entries.filter { $0.kind == .adjustment }.count, 2, "The typed balance is corrected to")
    }

    /// The Balance sheet opens at 0 USD. Another connection makes the balance 7 and then
    /// holds the file locked. Save, with the field as it opened, could not read the file,
    /// compared the field with the 0 it still had, and said that the balance already matched.
    ///
    /// The read waited for the lock on the main actor, and the app stood still for those
    /// seconds. It now waits off it: the sheet says that it is waiting, and answers while
    /// it does.
    @MainActor
    func testUnreadableLedgerConfirmsNoBalance() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, _) = try walletAndFood(in: other)

        let app = launch(["-scratch", scratch, "-tab", "accounts"])
        button(app, "BEGINSWITH", "Wallet, 0").tap()
        app.buttons["account-action-Balance"].tap()
        let field = app.textFields["Actual balance"]
        assertExists(field, "The Balance sheet opens")
        XCTAssertEqual(field.value as? String, "0")

        try other.apply(.setBalance(accountID: wallet, target: Amount(7), day: LedgerDay.today(), note: ""))
        let keyboard = app.keyboards.firstMatch
        assertExists(keyboard, "The field has the keyboard")
        let lock = try FileLock(path: try scratchPath(scratch))
        app.buttons["Save"].tap()
        // The app waits for the lock for some seconds before it gives up on the read. It
        // says so well before the wait is over, which a blocked main thread could not.
        let waiting = element(app, labelled: "Waiting for the ledger file")
        XCTAssertTrue(waiting.waitForExistence(timeout: 3), "The sheet says that it waits for the file")
        XCTAssertEqual(field.value as? String, "0", "The sheet answers while the read waits")
        // Nothing can be typed behind a balance that is already with the ledger.
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 2), "The keyboard is away while the sheet waits")
        keepScreenshot(of: app, named: "balance-waiting-for-the-ledger-file")
        XCTAssertTrue(
            app.staticTexts["The ledger could not be read, so this balance was not checked against it. Try again."]
                .waitForExistence(timeout: 30),
            "The sheet says that it could not check the balance"
        )
        XCTAssertFalse(app.staticTexts["The balance already matches."].exists, "Nothing is confirmed unread")
        XCTAssertFalse(waiting.exists, "The wait is over")
        XCTAssertEqual(field.value as? String, "0", "The field is as it was")
        assertExists(keyboard, "The sheet stays open and takes the keyboard back")
        keepScreenshot(of: app, named: "balance-ledger-unreadable")

        // Once the file can be read again, the same Save shows what it holds.
        lock.release()
        app.buttons["Save"].tap()
        assertExists(
            app.staticTexts["The balance changed somewhere else while this was open. It is shown as it is now."],
            "The field is brought up to date"
        )
        XCTAssertEqual(field.value as? String, "7")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entries.count, 1, "No correction was posted")
    }

    /// 500 is typed as the balance of a dollar account. Another connection makes the account
    /// yen and is still writing when Save is tapped, so the command fails and the app reads
    /// the file. The store then knew the yen, and the next Save sent the 500 as yen.
    @MainActor
    func testTypedBalanceDoesNotFollowItsAccountIntoAnotherCurrency() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, _) = try walletAndFood(in: other)
        // A yen rate makes sure a missing rate is not what stops a save below.
        try other.apply(.setRate(currency: "JPY", day: LedgerDay.today(), value: try amount("0.007")))

        let app = launch(["-scratch", scratch, "-tab", "accounts"])
        button(app, "BEGINSWITH", "Wallet, 0").tap()
        app.buttons["account-action-Balance"].tap()
        let field = app.textFields["Actual balance"]
        assertExists(field, "The Balance sheet opens")
        field.typeText(XCUIKeyboardKey.delete.rawValue + "500")
        XCTAssertEqual(field.value as? String, "500")
        assertExists(app.staticTexts["$"], "The balance is typed in dollars")

        try other.apply(.updateAccount(
            wallet, AccountDraft(name: "Wallet", currency: "JPY", icon: "banknote", color: "green")
        ))
        let lock = try FileLock(path: try scratchPath(scratch), .write)
        app.buttons["Save"].tap()
        // The command waits for the other writer and fails. The app then reads the file.
        let emptied = app.staticTexts["A currency changed while you were editing. Check the currencies and enter the amount again."]
        XCTAssertTrue(emptied.waitForExistence(timeout: 30), "The sheet says why the balance is gone")
        XCTAssertEqual(field.value as? String, "Actual balance", "The field is empty and shows its placeholder")
        assertExists(app.staticTexts["¥"], "The account reads in yen now")
        keepScreenshot(of: app, named: "balance-account-currency-changed")

        lock.release()
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter a number, such as 1250,50."], "There is no balance to save")
        try other.refresh()
        XCTAssertEqual(other.snapshot.account(wallet)?.currency, "JPY")
        XCTAssertEqual(other.snapshot.balance(of: wallet), .zero, "The dollars were not saved as yen")
        XCTAssertTrue(other.snapshot.entries.isEmpty)

        // Typed again beside the yen sign, the balance is saved in yen.
        field.typeText("70000")
        app.buttons["Save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "The sheet closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.balance(of: wallet), Amount(70000))
    }

    /// 10 is typed as the balance of a euro account in a ledger that reports in dollars.
    /// Another connection makes the default currency yen and is still writing when Save is
    /// tapped, so the command fails and the app reads the file. The store then knew the yen,
    /// and the next Save booked the 10 euros as an adjustment worth 1 600 yen.
    @MainActor
    func testTypedBalanceIsNotValuedInAnotherDefaultCurrency() throws {
        let (scratch, other) = try emptyScratch()
        let purse = try XCTUnwrap(try other.apply(.createAccount(
            AccountDraft(name: "Purse", currency: "EUR", icon: "banknote", color: "green")
        )))
        try other.apply(.setRate(currency: "EUR", day: LedgerDay.today(), value: try amount("1.1")))

        let app = launch(["-scratch", scratch, "-tab", "accounts"])
        button(app, "BEGINSWITH", "Purse, 0").tap()
        app.buttons["account-action-Balance"].tap()
        let field = app.textFields["Actual balance"]
        assertExists(field, "The Balance sheet opens")
        field.typeText(XCUIKeyboardKey.delete.rawValue + "10")
        XCTAssertEqual(field.value as? String, "10")

        // A rate in yen makes sure a missing rate is not what stops a save below.
        try other.apply(.setReportingCurrency("JPY"))
        try other.apply(.setRate(currency: "EUR", day: LedgerDay.today(), value: try amount("160")))
        let lock = try FileLock(path: try scratchPath(scratch), .write)
        app.buttons["Save"].tap()
        // The command waits for the other writer and fails. The app then reads the file.
        let emptied = app.staticTexts["A currency changed while you were editing. Check the currencies and enter the amount again."]
        XCTAssertTrue(emptied.waitForExistence(timeout: 30), "The sheet says why the balance is gone")
        XCTAssertEqual(field.value as? String, "Actual balance", "The field is empty and shows its placeholder")
        assertExists(app.staticTexts["€"], "The account still reads in euros")
        keepScreenshot(of: app, named: "balance-default-currency-changed")

        lock.release()
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter a number, such as 1250,50."], "There is no balance to save")
        try other.refresh()
        XCTAssertEqual(other.snapshot.reportingCurrency, "JPY")
        XCTAssertTrue(other.snapshot.entries.isEmpty, "Nothing was booked in yen unasked")

        // Typed again under yen, the balance is saved and valued in yen.
        field.typeText("10")
        app.buttons["Save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "The sheet closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.balance(of: purse), Amount(10))
        XCTAssertEqual(other.snapshot.entries.first?.reportingAmount, Amount(1600))
    }

    /// A 5 EUR expense has no rate to be valued at, and Save says so. Another connection
    /// then saves the rate. The form checked its draft against the ledger it had on screen
    /// and never read the file, so every further Save gave the same refusal. A subcategory
    /// that was archived and restored elsewhere stayed archived to the form in the same way.
    @MainActor
    func testSaveReadsTheFileBeforeRefusingAgain() throws {
        let (scratch, other) = try emptyScratch()
        let today = LedgerDay.today()
        _ = try other.apply(.createAccount(AccountDraft(name: "Pocket", currency: "EUR", icon: "banknote", color: "green")))
        let books = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, name: "Books", icon: "book", color: "sky")
        )))
        let print = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, parentID: books, name: "Print", icon: "book", color: "sky")
        )))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        app.buttons["Add entry"].tap()
        app.buttons["Books"].tap()
        app.buttons["Print"].tap()
        type("5", on: app)
        app.buttons["Save"].tap()
        let needsRate = app.staticTexts["Set an exchange rate for EUR in Settings first."]
        assertExists(needsRate, "Without a rate the expense cannot be valued")

        // The rate arrives and the subcategory is archived: one reason goes and another comes.
        try other.apply(.setRate(currency: "EUR", day: today, value: try amount("1.25")))
        try other.apply(.setCategoryArchived(print, true))
        app.buttons["Save"].tap()
        let archived = app.staticTexts["That category is archived. Choose another one, or restore it first."]
        assertExists(archived, "The form reads the file and gives the reason that holds now")
        XCTAssertFalse(needsRate.exists, "The rate is no longer what is missing")
        assertExists(app.buttons["Print, archived"], "The subcategory is shown as the file has it")
        keepScreenshot(of: app, named: "entry-refusal-after-reading-the-file")
        try other.refresh()
        XCTAssertTrue(other.snapshot.entries.isEmpty, "Nothing was saved yet")

        // Restored elsewhere, it takes the expense on the next Save.
        try other.apply(.setCategoryArchived(print, false))
        app.buttons["Save"].tap()
        assertExists(
            button(app, "BEGINSWITH", "Expense, Books (Print), Pocket, \(minus)5\(gap)€"),
            "The expense is saved once nothing stands in its way"
        )
        try other.refresh()
        XCTAssertEqual(other.snapshot.entries.map(\.categoryID), [print])
        XCTAssertEqual(other.snapshot.entries.map(\.reportingAmount), [try amount("-6.25")], "It is valued at the new rate")
    }

    /// The rate form opens on 1,25 $ for a euro, and another connection saves 2. Save, with
    /// the field as it opened, wrote the 1,25 back over the 2: 6 EUR and 10 USD went from
    /// 22 $ to 17,50 $ with nobody having seen the 2.
    @MainActor
    func testRateEditorDoesNotPutBackAnEarlierRate() throws {
        let (scratch, other) = try emptyScratch()
        let today = LedgerDay.today()
        for (name, currency, balance) in [("Pocket", "EUR", 6), ("Envelope", "USD", 10)] {
            let id = try XCTUnwrap(try other.apply(.createAccount(
                AccountDraft(name: name, currency: currency, icon: "banknote", color: "green")
            )))
            if currency == "EUR" {
                try other.apply(.setRate(currency: "EUR", day: today, value: try amount("1.25")))
            }
            try other.apply(.setBalance(accountID: id, target: Amount(balance), day: today, note: ""))
        }

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let rates = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Exchange rates")).firstMatch
        assertExists(rates, "Settings opens")
        rates.tap()
        let row = button(app, "BEGINSWITH", "1 EUR")
        assertExists(row, "The euro is listed")
        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The rate form opens")
        XCTAssertEqual(field.value as? String, "1,25")

        try other.apply(.setRate(currency: "EUR", day: today, value: Amount(2)))
        app.buttons["Save"].tap()
        // The whole sentence is longer than a query by identifier may be.
        let refusal = text(app, startingWith: "This rate was changed somewhere else while it was open here")
        assertExists(refusal, "The form says why nothing was saved")
        XCTAssertTrue(refusal.label.hasSuffix("Check it as it is now and make your change again."), refusal.label)
        XCTAssertEqual(field.value as? String, "2", "The field shows the rate the ledger holds now")
        keepScreenshot(of: app, named: "rate-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: today), Amount(2), "The newer rate stands")
        XCTAssertEqual(other.snapshot.holdings(on: today).total, Amount(22))

        // A rate entered over the one now shown is saved.
        field.typeText(",5")
        app.buttons["Save"].tap()
        assertExists(
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "1 EUR", "2,5\(gap)$")).firstMatch,
            "The list shows the rate that was saved"
        )
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: today), try amount("2.5"))
    }

    /// Settings shows USD as the default currency of a ledger with no movements. Another
    /// connection makes it JPY, and Save, with the field as it opened, put USD back.
    @MainActor
    func testCurrencyFieldDoesNotPutBackAnEarlierCurrency() throws {
        let (scratch, other) = try emptyScratch()
        XCTAssertEqual(other.snapshot.reportingCurrency, "USD")

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let row = button(app, "BEGINSWITH", "Default currency")
        assertExists(row, "Settings opens")
        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The currency field opens")
        XCTAssertEqual(field.value as? String, "USD")

        try other.apply(.setReportingCurrency("JPY"))
        app.buttons["Save"].tap()
        // The whole sentence is longer than a query by identifier may be.
        let refusal = text(app, startingWith: "The default currency was changed somewhere else")
        assertExists(refusal, "The form says why nothing was saved")
        XCTAssertTrue(refusal.label.hasSuffix("Check it as it is now and make your change again."), refusal.label)
        XCTAssertEqual(field.value as? String, "JPY", "The field shows the currency the ledger has now")
        keepScreenshot(of: app, named: "default-currency-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.reportingCurrency, "JPY", "The newer currency stands")

        // A currency entered over the one now shown is saved.
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "EUR")
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Default currency, EUR"), "Settings shows the saved currency")
        try other.refresh()
        XCTAssertEqual(other.snapshot.reportingCurrency, "EUR")
    }

    /// The rate form opens on the euro under dollars, and another connection makes the euro
    /// the default currency. The refused Save filled the form in again as euros per euro,
    /// and every Save after that said that EUR is not a currency code.
    @MainActor
    func testRateEditorHasNothingToSaveOnceItsCurrencyIsTheDefault() throws {
        let (scratch, other) = try emptyScratch()
        for (name, currency) in [("Pocket", "EUR"), ("Envelope", "USD")] {
            try other.apply(.createAccount(AccountDraft(name: name, currency: currency, icon: "banknote", color: "green")))
        }

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let rates = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Exchange rates")).firstMatch
        assertExists(rates, "Settings opens")
        rates.tap()
        let row = button(app, "BEGINSWITH", "1 EUR")
        assertExists(row, "The euro is listed")
        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The rate form opens")
        field.typeText("1,25")

        try other.apply(.setReportingCurrency("EUR"))
        app.buttons["Save"].tap()
        // The whole sentence is longer than a query by identifier may be.
        let notice = text(app, startingWith: "EUR is now the default currency, which needs no rate.")
        assertExists(notice, "The form says that its currency needs no rate")
        XCTAssertTrue(notice.label.hasSuffix("Nothing was saved."), notice.label)
        XCTAssertFalse(app.buttons["Save"].exists, "Nothing is left to save")
        XCTAssertFalse(field.exists, "No rate of the euro in itself is asked for")
        XCTAssertFalse(text(app, startingWith: "EUR is not a currency code").exists)
        keepScreenshot(of: app, named: "rate-editor-currency-became-default")
        try other.refresh()
        XCTAssertEqual(other.snapshot.reportingCurrency, "EUR", "The newer currency stands")
        XCTAssertTrue(other.snapshot.rates.isEmpty, "No rate was saved")

        // The list under the form asks for the dollar by now, which is foreign under euros.
        app.buttons["Close"].tap()
        assertExists(button(app, "BEGINSWITH", "1 USD"), "The dollar takes a rate now")
        XCTAssertFalse(button(app, "BEGINSWITH", "1 EUR").exists, "The euro takes none")
    }

    /// The currency field shows USD, and EUR is typed over it. Another connection records
    /// the ledger's first expense, so Save is refused. The field was then turned off with
    /// the refused EUR still in it, as if that were the currency the ledger keeps.
    @MainActor
    func testCurrencyFieldShowsTheKeptCurrencyOnceTheLedgerHasEntries() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let row = button(app, "BEGINSWITH", "Default currency")
        assertExists(row, "Settings opens")
        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The currency field opens")
        XCTAssertEqual(field.value as? String, "USD")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "EUR")
        XCTAssertEqual(field.value as? String, "EUR")

        try other.apply(.recordEntry(
            EntryDraft(kind: .expense, day: LedgerDay.today(), accountID: wallet, amount: Amount(5), categoryID: food)
        ))
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["This needs an empty ledger. Delete the data first."], "The field says why nothing was saved")
        XCTAssertEqual(field.value as? String, "USD", "The field shows the currency the ledger keeps")
        XCTAssertFalse(field.isEnabled, "The currency can no longer change")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        keepScreenshot(of: app, named: "default-currency-locked-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.reportingCurrency, "USD")
    }

    /// The account editor shows Pocket without the star, and another connection makes it
    /// the default account. Archive, from the editor as it was, archived Pocket and cleared
    /// the star it had just been given. Restore in the list, and Archive in a category
    /// editor, acted on a record that had been saved again in the same way.
    @MainActor
    func testArchiveAndRestoreKeepWhatAnotherWriterSaved() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)
        let pocket = try XCTUnwrap(try other.apply(.createAccount(
            AccountDraft(name: "Pocket", currency: "USD", icon: "banknote", color: "sky")
        )))
        XCTAssertEqual(other.snapshot.defaultAccount?.id, wallet)

        let app = launch(["-scratch", scratch, "-tab", "accounts"])
        button(app, "BEGINSWITH", "Pocket, ").tap()
        app.buttons["account-action-Edit"].tap()
        assertExists(app.textFields["Name"], "The account form opens")
        let archive = app.buttons["Archive account"]
        scroll(app, to: archive)
        assertExists(app.buttons["Make default account"], "The editor shows Pocket without the star")
        try other.apply(.setDefaultAccount(pocket))
        archive.tap()
        assertExists(
            text(app, startingWith: "This account was changed somewhere else"), "The editor says why nothing was archived"
        )
        XCTAssertFalse(app.buttons["Make default account"].exists, "The editor shows that Pocket has the star now")
        keepScreenshot(of: app, named: "account-archive-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.defaultAccount?.id, pocket, "The newer star stands")
        XCTAssertEqual(other.snapshot.account(pocket)?.isArchived, false, "Pocket was not archived")
        // Archive again, for the account as the editor shows it now.
        archive.tap()
        XCTAssertTrue(archive.waitForNonExistence(timeout: 5), "The editor closes")
        // The account's sheet is still up under the editor. A tap above it closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        assertExists(app.buttons["Archived (1)"], "The archived account moves out of the list")
        try other.refresh()
        XCTAssertEqual(other.snapshot.account(pocket)?.isArchived, true)
        XCTAssertNil(other.snapshot.defaultAccount, "Archiving the starred account clears the star, as it says")

        // The list offers to restore Pocket, and another connection renames it meanwhile.
        app.buttons["Archived (1)"].tap()
        assertExists(app.buttons["Restore Pocket"], "The archived account is listed")
        try other.apply(.updateAccount(
            pocket, AccountDraft(name: "Old pocket", currency: "USD", icon: "banknote", color: "sky")
        ))
        app.buttons["Restore Pocket"].tap()
        assertExists(app.alerts["That did not work"], "The list says that nothing was restored")
        XCTAssertTrue(
            text(app.alerts.firstMatch, startingWith: "This account was changed somewhere else").exists,
            "The alert says why"
        )
        app.alerts.buttons["OK"].tap()
        assertExists(app.buttons["Restore Old pocket"], "The row shows the account as it is now")
        try other.refresh()
        XCTAssertEqual(other.snapshot.account(pocket)?.isArchived, true, "Pocket stays archived")
        app.buttons["Restore Old pocket"].tap()
        assertExists(button(app, "BEGINSWITH", "Old pocket, "), "The account is back in the list")
        try other.refresh()
        XCTAssertEqual(other.snapshot.account(pocket)?.isArchived, false)

        // The category editor, opened on Food before it is renamed elsewhere.
        app.buttons["Settings"].tap()
        // The tab bar under the sheet has a Categories button too.
        let link = app.buttons.matching(NSPredicate(format: "label == %@", "Categories")).allElementsBoundByIndex
            .first { $0.isHittable }
        try XCTUnwrap(link, "Settings lists the categories").tap()
        assertExists(button(app, "BEGINSWITH", "Food"), "The category is listed")
        button(app, "BEGINSWITH", "Food").tap()
        let name = app.textFields["Name"]
        assertExists(name, "The category form opens")
        XCTAssertEqual(name.value as? String, "Food")
        let archiveCategory = app.buttons["Archive category"]
        scroll(app, to: archiveCategory)
        try other.apply(.updateCategory(food, CategoryDraft(kind: .expense, name: "Groceries", icon: "cart", color: "sky")))
        archiveCategory.tap()
        assertExists(
            text(app, startingWith: "This category was changed somewhere else"), "The editor says why nothing was archived"
        )
        keepScreenshot(of: app, named: "category-archive-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.category(food)?.isArchived, false, "The renamed category was not archived")
        XCTAssertEqual(other.snapshot.category(food)?.name, "Groceries")
        archiveCategory.tap()
        XCTAssertTrue(archiveCategory.waitForNonExistence(timeout: 5), "The editor closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.category(food)?.isArchived, true)
        XCTAssertEqual(other.snapshot.category(food)?.name, "Groceries", "The rename stands")
    }

    /// The account's sheet shows Tin, a euro account without the star, and another
    /// connection renames it and moves it to dollars. The star, tapped on the sheet as it
    /// was, made the changed account the default one, and every new entry then started on
    /// it. Make default account in the editor did the same under fields that still showed
    /// the earlier name.
    @MainActor
    func testStarNamesTheAccountItsScreenShows() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, _) = try walletAndFood(in: other)
        let tin = try XCTUnwrap(try other.apply(.createAccount(
            AccountDraft(name: "Tin", currency: "EUR", icon: "banknote", color: "sky")
        )))
        XCTAssertEqual(other.snapshot.defaultAccount?.id, wallet)

        let app = launch(["-scratch", scratch, "-tab", "accounts"])
        /// The one button of that label that can be tapped: a sheet under another one stays
        /// in the hierarchy.
        func hittable(_ label: String) -> XCUIElement? {
            app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
                .first { $0.isHittable }
        }
        button(app, "BEGINSWITH", "Tin, ").tap()
        let star = app.buttons["Make default account"]
        assertExists(star, "The sheet shows Tin without the star")
        assertExists(app.staticTexts["0\(gap)€"], "The sheet shows its balance in euros")
        try other.apply(.updateAccount(
            tin, AccountDraft(name: "Travel", currency: "USD", icon: "banknote", color: "sky")
        ))
        star.tap()
        let alert = app.alerts["That did not work"]
        assertExists(alert, "The sheet says that the star was not moved")
        XCTAssertTrue(
            text(alert, startingWith: "This account was changed somewhere else").exists, "The alert says why"
        )
        keepScreenshot(of: app, named: "account-star-changed-elsewhere")
        alert.buttons["OK"].tap()
        assertExists(app.staticTexts["Travel"], "The sheet shows the account as it is now")
        XCTAssertFalse(app.staticTexts["0\(gap)€"].exists, "Its balance no longer reads in euros")
        try other.refresh()
        XCTAssertEqual(other.snapshot.defaultAccount?.id, wallet, "The star stays where it was")
        // The star again, for the account as the sheet shows it now.
        star.tap()
        assertExists(app.buttons["Default account"], "The sheet shows the star")
        try other.refresh()
        XCTAssertEqual(other.snapshot.defaultAccount?.id, tin)
        // A tap above the sheet closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()

        // The editor, opened on Wallet before it is renamed elsewhere.
        button(app, "BEGINSWITH", "Wallet, ").tap()
        app.buttons["account-action-Edit"].tap()
        let name = app.textFields["Name"]
        assertExists(name, "The account form opens")
        XCTAssertEqual(name.value as? String, "Wallet")
        let archive = app.buttons["Archive account"]
        scroll(app, to: archive)
        try XCTUnwrap(hittable("Make default account"), "The editor offers the star").tap()
        // Wallet has the star now, by the editor's own command, and the editor closed.
        XCTAssertTrue(archive.waitForNonExistence(timeout: 5), "The editor closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.defaultAccount?.id, wallet)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()

        // Travel's editor shows it without the star, and another connection renames it.
        button(app, "BEGINSWITH", "Travel, ").tap()
        app.buttons["account-action-Edit"].tap()
        assertExists(name, "The account form opens")
        XCTAssertEqual(name.value as? String, "Travel")
        scroll(app, to: archive)
        try other.apply(.updateAccount(
            tin, AccountDraft(name: "Abroad", currency: "USD", icon: "banknote", color: "sky")
        ))
        try XCTUnwrap(hittable("Make default account"), "The editor offers the star").tap()
        assertExists(
            text(app, startingWith: "This account was changed somewhere else"), "The editor says why the star was not moved"
        )
        keepScreenshot(of: app, named: "account-editor-star-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.defaultAccount?.id, wallet, "The star stays where it was")
        // The fields start again from the account as it is, and the star is then for that.
        try XCTUnwrap(hittable("Make default account"), "The editor still offers the star").tap()
        XCTAssertTrue(archive.waitForNonExistence(timeout: 5), "The editor closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.defaultAccount?.id, tin)
        XCTAssertEqual(other.snapshot.account(tin)?.name, "Abroad", "The rename stands")
    }

    /// The category editor opens on Food. A subcategory is added from it while another
    /// connection renames Food to Groceries, and saving the subcategory reads the file
    /// again. The editor still showed Food, and Archive archived Groceries with no refusal:
    /// it named the revision in the snapshot, not the one its fields were filled in from.
    @MainActor
    func testArchiveNamesTheCategoryItsEditorShows() throws {
        let (scratch, other) = try emptyScratch()
        let (_, food) = try walletAndFood(in: other)

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        assertExists(button(app, "BEGINSWITH", "Default currency"), "Settings opens")
        // The tab bar under the sheet has a Categories button too.
        let link = app.buttons.matching(NSPredicate(format: "label == %@", "Categories")).allElementsBoundByIndex
            .first { $0.isHittable }
        try XCTUnwrap(link, "Settings lists the categories").tap()
        assertExists(button(app, "BEGINSWITH", "Food"), "The category is listed")
        button(app, "BEGINSWITH", "Food").tap()
        let name = app.textFields["Name"]
        assertExists(name, "The category form opens")
        XCTAssertEqual(name.value as? String, "Food")

        // A subcategory, saved from this editor after Food was renamed somewhere else.
        // The button can lie under the lower edge of the sheet and still count as in reach.
        let add = app.buttons["Add subcategory"]
        app.swipeUp()
        scroll(app, to: add)
        add.tap()
        assertExists(app.navigationBars["New subcategory"], "The subcategory form opens")
        try other.apply(.updateCategory(food, CategoryDraft(kind: .expense, name: "Groceries", icon: "cart", color: "sky")))
        let childName = try XCTUnwrap(
            app.textFields.matching(identifier: "Name").allElementsBoundByIndex.last { $0.isHittable },
            "The subcategory form has a name field"
        )
        childName.tap()
        childName.typeText("Fruit")
        try XCTUnwrap(
            app.buttons.matching(identifier: "Save").allElementsBoundByIndex.last { $0.isHittable },
            "The subcategory form has Save"
        ).tap()
        XCTAssertTrue(app.navigationBars["New subcategory"].waitForNonExistence(timeout: 5), "The subcategory is saved")
        assertExists(app.buttons["Fruit"], "The editor lists the new subcategory")

        let archive = app.buttons["Archive category"]
        scroll(app, to: archive)
        archive.tap()
        assertExists(
            text(app, startingWith: "This category was changed somewhere else"), "The editor says why nothing was archived"
        )
        try other.refresh()
        XCTAssertEqual(other.snapshot.category(food)?.isArchived, false, "The renamed category was not archived")
        XCTAssertEqual(other.snapshot.category(food)?.name, "Groceries")
        keepScreenshot(of: app, named: "category-archive-after-subcategory")
        for _ in 0..<4 where !(name.exists && name.isHittable) {
            app.swipeDown()
        }
        XCTAssertEqual(name.value as? String, "Groceries", "The editor shows the category as it is now")

        // Archive again, for the category as the editor shows it now.
        scroll(app, to: archive)
        archive.tap()
        XCTAssertTrue(archive.waitForNonExistence(timeout: 5), "The editor closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.category(food)?.isArchived, true)
        XCTAssertEqual(other.snapshot.subcategories(of: food, includeArchived: true).map(\.name), ["Fruit"])
    }

    /// The rate form opens on the euro under dollars, and 1,10 is typed. Another connection
    /// makes the yen the default currency and saves a euro rate of 150. Save is refused, and
    /// the form then took the 150 as seen while it emptied its field: 120 typed there
    /// replaced the 150 with no second refusal, and nobody here had been shown it.
    @MainActor
    func testRateEditorShowsTheQuoteHeldInANewDefaultCurrency() throws {
        let (scratch, other) = try emptyScratch()
        let today = LedgerDay.today()
        for (name, currency) in [("Pocket", "EUR"), ("Envelope", "USD")] {
            try other.apply(.createAccount(AccountDraft(name: name, currency: currency, icon: "banknote", color: "green")))
        }

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let rates = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Exchange rates")).firstMatch
        assertExists(rates, "Settings opens")
        rates.tap()
        let row = button(app, "BEGINSWITH", "1 EUR")
        assertExists(row, "The euro is listed")
        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The rate form opens")
        field.typeText("1,10")
        XCTAssertEqual(field.value as? String, "1,10")

        try other.apply(.setReportingCurrency("JPY"))
        try other.apply(.setRate(currency: "EUR", day: today, value: Amount(150)))
        app.buttons["Save"].tap()
        // The whole sentence is longer than a query by identifier may be.
        let refusal = text(app, startingWith: "The default currency was changed to JPY somewhere else while this rate was open")
        assertExists(refusal, "The form says why nothing was saved")
        XCTAssertTrue(
            refusal.label.hasSuffix("The field now shows the rate the ledger holds in JPY. Check it before you change it."),
            refusal.label
        )
        XCTAssertEqual(field.value as? String, "150", "The field shows the rate that the next Save replaces")
        assertExists(app.staticTexts["JPY"], "The field is in yen now")
        keepScreenshot(of: app, named: "rate-held-in-new-default-currency")
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: today), Amount(150), "The rate saved elsewhere stands")

        // A rate entered over the one now shown is saved.
        field.typeText(",5")
        app.buttons["Save"].tap()
        assertExists(
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "1 EUR", "150,5\(gap)¥")).firstMatch,
            "The list shows the rate that was saved"
        )
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: today), try amount("150.5"))
    }

    /// The ledger holds a euro rate and no account in euros, as after an import that
    /// converted a category amount recorded in euros. The list had a row for each currency
    /// an account is in, so that rate was on no screen and could not be changed.
    @MainActor
    func testRatesListAQuoteNoAccountUses() throws {
        let (scratch, other) = try emptyScratch()
        let today = LedgerDay.today()
        try other.apply(.createAccount(AccountDraft(name: "Envelope", currency: "USD", icon: "banknote", color: "green")))
        try other.apply(.setRate(currency: "EUR", day: today, value: try amount("1.1")))

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let rates = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Exchange rates")).firstMatch
        assertExists(rates, "Settings opens")
        XCTAssertTrue(rates.label.hasSuffix("1"), "Settings counts the stored rate: \(rates.label)")
        rates.tap()
        let row = button(app, "BEGINSWITH", "1 EUR")
        assertExists(row, "The euro is listed")
        XCTAssertTrue(row.label.contains("1,1\(gap)$"), row.label)
        XCTAssertTrue(row.label.contains("No account uses EUR."), row.label)
        keepScreenshot(of: app, named: "rate-without-an-account")

        // The row opens the rate, which can be changed like any other.
        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The rate form opens")
        XCTAssertEqual(field.value as? String, "1,1")
        field.typeText("5")
        app.buttons["Save"].tap()
        assertExists(
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "1 EUR", "1,15\(gap)$")).firstMatch,
            "The list shows the changed rate"
        )
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: today), try amount("1.15"))
    }

    /// 9 USD are sent to a euro account and nothing is entered as received, so Save refuses.
    /// Another connection then makes the unused euro account a dollar one. The next Save
    /// read the file after its refusal, checked the form again, and booked a transfer of
    /// 9 USD to 9 USD at that tap, in a form the screen had never shown.
    @MainActor
    func testTransferIsNotSavedInACurrencyItWasNotShownIn() throws {
        let (scratch, other) = try emptyScratch()
        _ = try other.apply(.createAccount(AccountDraft(name: "Wallet", currency: "USD", icon: "banknote", color: "green")))
        let tin = try XCTUnwrap(try other.apply(.createAccount(
            AccountDraft(name: "Tin", currency: "EUR", icon: "banknote", color: "blue")
        )))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        app.buttons["Add entry"].tap()
        app.buttons["TRANSFER"].tap()
        button(app, "BEGINSWITH", "Tin").tap()
        assertExists(app.buttons["Account, Wallet"], "The transfer leaves the first account")
        assertExists(app.buttons["Receiving account, Tin"], "It goes to the euro account")
        type("9", on: app)
        XCTAssertEqual(app.buttons["Sent amount"].value as? String, "9")
        XCTAssertEqual(app.buttons["Received amount"].value as? String, "0")
        let unreceived = app.staticTexts["Enter the amount the other account receives."]
        app.buttons["Save"].tap()
        assertExists(unreceived, "Two currencies need the amount that arrives")

        // The tin has no entries, so its currency can still change.
        try other.apply(.updateAccount(tin, AccountDraft(name: "Tin", currency: "USD", icon: "banknote", color: "blue")))
        app.buttons["Save"].tap()
        assertExists(
            app.staticTexts["A currency changed while you were editing. Check the currencies and enter the amount again."],
            "The form says why nothing was saved"
        )
        XCTAssertFalse(unreceived.exists, "The received amount is no longer what is missing")
        assertExists(app.staticTexts["entry-amount"], "One amount is left, for both accounts")
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "0\(gap)$", "It is asked for again in dollars")
        keepScreenshot(of: app, named: "transfer-currency-changed")
        try other.refresh()
        XCTAssertTrue(other.snapshot.entries.isEmpty, "Nothing was booked at that tap")

        // Entered again under the currencies the form shows now, it is saved.
        type("9", on: app)
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Transfer from Wallet to Tin, 9"), "The transfer is listed")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entries.map { $0.postings.map(\.amount) }, [[try amount("-9"), try amount("9")]])
    }

    /// An imported transfer sends 10 USD from the wallet and 9 USD arrive in the tin. With a
    /// euro account chosen to receive, then the tin as the source and the wallet to receive,
    /// the tin sent the wallet's 10 and the wallet was asked what arrives. With the tin
    /// chosen to receive again before the two change places, the tin is asked and the wallet
    /// receives its 10.
    @MainActor
    func testTransferAmountsStayWithTheirAccountsByWayOfAnotherCurrency() throws {
        let (scratch, other) = try emptyScratch()
        let lines = [
            "DATE,TYPE,FROM ACCOUNT,TO ACCOUNT / TO CATEGORY,AMOUNT,CURRENCY,AMOUNT 2,CURRENCY 2,TAGS,NOTES",
            "02.03.2024,Transfer,Stage wallet,Reserve tin,10,USD,9,USD,,",
            ",",
            "NAME,BALANCE,CURRENCY",
            "Stage wallet,40,USD",
            "Reserve tin,9,USD",
            "Tour purse,0,EUR",
        ]
        try other.apply(.importBatch(try ImportPlanner.plan(
            try LegacyExport(data: Data((lines.joined(separator: "\n") + "\n").utf8)),
            options: ImportOptions(
                reportingCurrency: "USD", cutoffDay: try XCTUnwrap(LedgerDay(iso: "2024-03-02")),
                rates: ["EUR": try amount("1.25")]
            )
        )))
        let wallet = try XCTUnwrap(other.snapshot.accounts.first { $0.name == "Stage wallet" }).id
        let tin = try XCTUnwrap(other.snapshot.accounts.first { $0.name == "Reserve tin" }).id

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        app.buttons["Period"].tap()
        app.buttons["All time"].tap()
        button(app, "BEGINSWITH", "Transfer from Stage wallet to Reserve tin").tap()
        let sent = app.buttons["Sent amount"]
        let received = app.buttons["Received amount"]
        assertExists(received, "The editor shows both amounts of the imported transfer")
        XCTAssertEqual([sent.value as? String, received.value as? String], ["10", "9"])

        // The euro account cannot receive the 9 dollars, and is asked what arrives.
        app.buttons["Receiving account, Reserve tin"].tap()
        button(app, "BEGINSWITH", "Tour purse").tap()
        assertExists(app.buttons["Receiving account, Tour purse"], "The transfer goes to the euro account")
        XCTAssertEqual([sent.value as? String, received.value as? String], ["10", "0"])
        // The 10 stays in its field beside the tin, and is still the wallet's.
        app.buttons["Account, Stage wallet"].tap()
        app.buttons["Reserve tin"].tap()
        assertExists(app.buttons["Account, Reserve tin"], "The tin sends")
        XCTAssertEqual([sent.value as? String, received.value as? String], ["10", "0"])
        // Back between its own two accounts, the other way round: the wallet receives its
        // 10, and the tin, whose 9 the euro account emptied, is asked what it sends.
        app.buttons["Receiving account, Tour purse"].tap()
        button(app, "BEGINSWITH", "Stage wallet").tap()
        assertExists(app.buttons["Receiving account, Stage wallet"], "The wallet receives")
        XCTAssertEqual(
            [sent.value as? String, received.value as? String], ["0", "10"], "Each amount is with its own account"
        )
        keepScreenshot(of: app, named: "transfer-amounts-by-way-of-another-currency")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter an amount greater than zero."], "The tin is asked what it sends")
        try other.refresh()
        XCTAssertEqual(
            other.snapshot.entries.map { $0.postings.map(\.amount) }, [[try amount("-10"), try amount("9")]],
            "Nothing was saved"
        )

        // The tin's amount entered again, the transfer is saved the other way round.
        sent.tap()
        type("9", on: app)
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Transfer from Reserve tin to Stage wallet"), "The transfer is listed")
        try other.refresh()
        let saved = try XCTUnwrap(other.snapshot.entries.first)
        XCTAssertEqual(saved.postings.map(\.accountID), [tin, wallet])
        XCTAssertEqual(saved.postings.map(\.amount), [try amount("-9"), try amount("10")])
    }

    /// `1` and `250` on two lines were pasted into the rate field. The field has one line,
    /// and the system put a space where the break was before the app read its text: `1 250`
    /// is how a grouped 1250 is written, and Save stored a rate of 1250. The Balance field
    /// took a pasted balance the same way.
    @MainActor
    func testPastedLinesAreNotJoinedIntoOneNumber() throws {
        let (scratch, other) = try emptyScratch()
        let today = LedgerDay.today()
        var pocket: UUID?
        for (name, currency) in [("Pocket", "EUR"), ("Envelope", "USD")] {
            let id = try other.apply(.createAccount(AccountDraft(name: name, currency: currency, icon: "banknote", color: "green")))
            pocket = pocket ?? id
        }
        let account = try XCTUnwrap(pocket)

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let rates = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Exchange rates")).firstMatch
        assertExists(rates, "Settings opens")
        rates.tap()
        let row = button(app, "BEGINSWITH", "1 EUR")
        assertExists(row, "The euro is listed")
        row.tap()
        let field = app.textFields.firstMatch
        assertExists(field, "The rate form opens")
        assertExists(app.keyboards.firstMatch, "The field takes the keyboard")
        XCTAssertEqual(field.value as? String, "0", "The field is empty: only its placeholder shows")

        paste("1\n250", into: field, on: app)
        let refusal = text(app, startingWith: "The text on the clipboard is more than one line")
        assertExists(refusal, "The form says why nothing was pasted")
        XCTAssertTrue(refusal.label.hasSuffix("Nothing was pasted."), refusal.label)
        XCTAssertEqual(field.value as? String, "0", "The two lines were not put in as 1 250")
        keepScreenshot(of: app, named: "rate-pasted-lines")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter a number, such as 1,25."], "An empty field is no rate")
        try other.refresh()
        XCTAssertTrue(other.snapshot.rates.isEmpty, "No rate was saved")

        // The same two numbers as two items of the clipboard. The field was handed them
        // joined into `1 250`, with no break left to refuse them by.
        field.typeText("7")
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 5), "The message goes with the next edit")
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(field.value as? String, "0", "The field is empty again")
        paste(items: ["1", "250"], into: field, on: app)
        assertExists(refusal, "The form says why nothing was pasted")
        XCTAssertEqual(field.value as? String, "0", "The two items were not put in as 1 250")
        keepScreenshot(of: app, named: "rate-pasted-items")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter a number, such as 1,25."], "An empty field is no rate")
        try other.refresh()
        XCTAssertTrue(other.snapshot.rates.isEmpty, "No rate was saved")
        // One number beside an item that holds nothing is one number.
        paste(items: ["7,5", ""], into: field, on: app)
        let single = NSPredicate(format: "value == %@", "7,5")
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation(for: single, evaluatedWith: field)], timeout: 5), .completed,
            "The one number is pasted: \((field.value as? String ?? "").debugDescription)"
        )
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 5), "Nothing says that nothing was pasted")
        for _ in 0..<3 {
            field.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        XCTAssertEqual(field.value as? String, "0", "The field is empty again")

        // One line copied with the break that ends it is one number, grouped or not. It
        // goes in, and the message about the paste before it goes away.
        paste("1\n250", into: field, on: app)
        assertExists(refusal, "The form says it again")
        paste("1 250,5\n", into: field, on: app)
        let pasted = NSPredicate(format: "value == %@", "1 250,5")
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation(for: pasted, evaluatedWith: field)], timeout: 5), .completed,
            "The line is pasted without its break: \((field.value as? String ?? "").debugDescription)"
        )
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 5), "Nothing says that nothing was pasted")
        app.buttons["Save"].tap()
        assertExists(
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "1 EUR", "1\(gap)250,5\(gap)$")).firstMatch,
            "The list shows the pasted rate"
        )
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: today), try amount("1250.5"))

        // The Balance field reads a pasted balance the same way.
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        button(app, "BEGINSWITH", "Pocket, ").tap()
        app.buttons["account-action-Balance"].tap()
        let balance = app.textFields["Actual balance"]
        assertExists(balance, "The Balance sheet opens")
        assertExists(app.keyboards.firstMatch, "The field takes the keyboard")
        XCTAssertEqual(balance.value as? String, "0")
        balance.typeText(XCUIKeyboardKey.delete.rawValue)
        paste("1\n250", into: balance, on: app)
        assertExists(text(app, startingWith: "The text on the clipboard is more than one line"), "The sheet says why nothing was pasted")
        XCTAssertEqual(balance.value as? String, "Actual balance", "The field is empty and shows its placeholder")
        keepScreenshot(of: app, named: "balance-pasted-lines")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter a number, such as 1250,50."], "An empty field is no balance")
        try other.refresh()
        XCTAssertTrue(other.snapshot.entries.isEmpty, "No correction was posted")
        XCTAssertEqual(other.snapshot.balance(of: account), .zero)
    }

    /// A transfer ran from an archived account to an active one, both named Pocket in USD.
    /// Both cards of its editor read `Pocket`, and choosing the active one as the source
    /// reversed the transfer with nothing on screen changing.
    @MainActor
    func testArchivedAccountIsToldApartFromItsActiveNamesake() throws {
        let (scratch, other) = try emptyScratch()
        var pockets: [UUID] = []
        for _ in 0..<2 {
            pockets.append(try XCTUnwrap(try other.apply(.createAccount(
                AccountDraft(name: "Pocket", currency: "USD", icon: "banknote", color: "green")
            ))))
        }
        let transfer = try XCTUnwrap(try other.apply(.recordEntry(EntryDraft(
            kind: .transfer, day: LedgerDay.today(), accountID: pockets[0], amount: Amount(5), counterAccountID: pockets[1]
        ))))
        try other.apply(.setAccountArchived(pockets[0], true))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        let row = button(app, "BEGINSWITH", "Transfer")
        assertExists(row, "The transfer is listed")
        row.tap()
        let source = button(app, "BEGINSWITH", "Account, ")
        let target = button(app, "BEGINSWITH", "Receiving account, ")
        assertExists(source, "The editor opens")
        XCTAssertEqual(source.label, "Account, Pocket (archived)", "The archived account says what it is")
        XCTAssertEqual(target.label, "Receiving account, Pocket")
        keepScreenshot(of: app, named: "transfer-archived-namesake")

        // The menu offers the active account. Choosing it as the source reverses the
        // transfer, and the cards show that.
        source.tap()
        app.buttons["Pocket"].tap()
        assertExists(app.buttons["Account, Pocket"], "The active account is the source now")
        XCTAssertEqual(target.label, "Receiving account, Pocket (archived)")
        keepScreenshot(of: app, named: "transfer-archived-namesake-reversed")
        app.buttons["Cancel"].tap()
        try other.refresh()
        let stored = try XCTUnwrap(other.snapshot.entry(transfer))
        XCTAssertEqual(stored.postings.map(\.accountID), pockets, "Nothing was saved, and the transfer is as it was")
        XCTAssertEqual(other.snapshot.accounts.map(\.name), ["Pocket", "Pocket"], "The stored names are as they were")
    }

    /// An account was named `All accounts`. The scope menu then listed that title twice, and
    /// the header read the same whichever of the two was chosen.
    @MainActor
    func testAccountNamedAllAccountsIsToldApartFromTheTotal() throws {
        let (scratch, other) = try emptyScratch()
        for (name, balance) in [("All accounts", 10), ("Card", 7)] {
            let id = try XCTUnwrap(try other.apply(.createAccount(
                AccountDraft(name: name, currency: "USD", icon: "banknote", color: "green")
            )))
            try other.apply(.setBalance(accountID: id, target: Amount(balance), day: LedgerDay.today(), note: ""))
        }

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        button(app, "BEGINSWITH", "All accounts, 17").tap()
        let account = app.buttons["All accounts (USD)"]
        assertExists(account, "The account takes its currency, so it does not read like the total")
        XCTAssertEqual(
            app.buttons.matching(NSPredicate(format: "label == %@", "All accounts")).count, 1,
            "One item stands for every account together"
        )
        keepScreenshot(of: app, named: "scope-menu-account-named-all-accounts")
        account.tap()
        assertExists(element(app, labelled: "All accounts (USD), 10\(gap)$"), "The header names the account as the menu did")
        keepScreenshot(of: app, named: "header-account-named-all-accounts")
        button(app, "BEGINSWITH", "All accounts (USD), 10").tap()
        app.buttons["All accounts"].tap()
        assertExists(element(app, labelled: "All accounts, 17\(gap)$"), "The total is back under its own title")

        // The name is the user's. The Accounts list shows it as it is stored.
        app.tabBars.buttons["Accounts"].tap()
        assertExists(button(app, "BEGINSWITH", "All accounts, 10"), "The account keeps its name in the list")
        try other.refresh()
        XCTAssertEqual(other.snapshot.accounts.map(\.name), ["All accounts", "Card"])
    }

    /// A category with spending this month is archived. Its tile stayed on the grid, looked
    /// and read like the others, and did nothing when it was tapped.
    @MainActor
    func testArchivedCategoryTileIsMarkedAndTurnedOff() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)
        let fun = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, name: "Fun", icon: "film", color: "pink")
        )))
        for (category, spent) in [(food, 5), (fun, 3)] {
            try other.apply(.recordEntry(EntryDraft(
                kind: .expense, day: LedgerDay.today(), accountID: wallet, amount: Amount(spent), categoryID: category
            )))
        }
        try other.apply(.setCategoryArchived(food, true))

        let app = launch(["-scratch", scratch, "-tab", "categories"])
        let archived = app.buttons["Food, archived, 5\(gap)$"]
        assertExists(archived, "The tile keeps its total and says that the category is archived")
        XCTAssertFalse(archived.isEnabled, "It starts no entry, and says so")
        let active = app.buttons["Fun, 3\(gap)$"]
        XCTAssertTrue(active.isEnabled, "An active category is as it was")
        keepScreenshot(of: app, named: "categories-archived-tile")
        active.tap()
        assertExists(app.staticTexts["entry-amount"], "An active category still starts an entry")
        assertExists(app.buttons["Category, Fun"], "In the category that was tapped")
    }

    /// A new expense is about to be filed under a subcategory when another connection
    /// archives it. The ledger checked only the kind of the category, and the expense went
    /// under a subcategory that no picker shows.
    @MainActor
    func testSubcategoryArchivedElsewhereTakesNoNewEntry() throws {
        let (scratch, other) = try emptyScratch()
        _ = try XCTUnwrap(try other.apply(.createAccount(
            AccountDraft(name: "Wallet", currency: "USD", icon: "banknote", color: "green")
        )))
        let books = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, name: "Books", icon: "book", color: "sky")
        )))
        let pocket = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, parentID: books, name: "Pocket", icon: "book", color: "sky")
        )))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        app.buttons["Add entry"].tap()
        app.buttons["Books"].tap()
        app.buttons["Pocket"].tap()
        type("5", on: app)
        try other.apply(.setCategoryArchived(pocket, true))
        app.buttons["Save"].tap()
        assertExists(
            app.staticTexts["That category is archived. Choose another one, or restore it first."],
            "The form says why nothing was saved"
        )
        let chip = app.buttons["Pocket, archived"]
        assertExists(chip, "The subcategory the form holds is shown as archived")
        XCTAssertTrue(chip.isSelected)
        keepScreenshot(of: app, named: "entry-subcategory-archived-elsewhere")
        try other.refresh()
        XCTAssertTrue(other.snapshot.entries.isEmpty, "Nothing was filed under the archived subcategory")

        // Let go of, it is no longer offered, and the expense goes to its parent.
        chip.tap()
        XCTAssertTrue(chip.waitForNonExistence(timeout: 5), "The archived subcategory is not offered again")
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Expense, Books, Wallet, \(minus)5"), "The expense is saved under the parent")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entries.map(\.categoryID), [books])
    }

    /// Two accounts were given one name and one currency. Both read `Cash (USD)` in every
    /// menu, and nothing showed which of them an entry would go to.
    @MainActor
    func testAccountsOfOneNameAndCurrencyAreNumbered() throws {
        let (scratch, other) = try emptyScratch()
        var accounts: [UUID] = []
        for balance in [10, 7] {
            let id = try XCTUnwrap(try other.apply(.createAccount(
                AccountDraft(name: "Cash", currency: "USD", icon: "banknote", color: "green")
            )))
            try other.apply(.setBalance(accountID: id, target: Amount(balance), day: LedgerDay.today(), note: ""))
            accounts.append(id)
        }
        let food = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, name: "Food", icon: "cart", color: "sky")
        )))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        button(app, "BEGINSWITH", "All accounts, ").tap()
        assertExists(app.buttons["Cash (USD) #1"], "The first of the two is numbered")
        assertExists(app.buttons["Cash (USD) #2"], "So is the second")
        keepScreenshot(of: app, named: "scope-menu-numbered-accounts")
        app.buttons["Cash (USD) #2"].tap()
        assertExists(element(app, labelled: "Cash (USD) #2, 7\(gap)$"), "The header names the account as the menu did")
        keepScreenshot(of: app, named: "header-numbered-account")
        button(app, "BEGINSWITH", "Cash (USD) #2, 7").tap()
        app.buttons["All accounts"].tap()

        // The entry form names the account it will use, and the one chosen from its menu.
        app.buttons["Add entry"].tap()
        app.buttons["Food"].tap()
        button(app, "BEGINSWITH", "Account, Cash (USD) #").tap()
        app.buttons["Cash (USD) #2"].tap()
        assertExists(app.buttons["Account, Cash (USD) #2"], "The card shows which of the two was chosen")
        keepScreenshot(of: app, named: "entry-numbered-account")
        type("3", on: app)
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Expense, Food, Cash, \(minus)3"), "The expense is saved")
        try other.refresh()
        let expense = try XCTUnwrap(other.snapshot.entries.first { $0.categoryID == food })
        XCTAssertEqual(expense.postings.map(\.accountID), [accounts[1]], "It went to the account the card named")

        // A transfer names both of its accounts.
        app.buttons["Add entry"].tap()
        app.buttons["TRANSFER"].tap()
        let destination = button(app, "BEGINSWITH", "Cash (USD) #")
        assertExists(destination, "The destination list numbers the account too")
        destination.tap()
        let source = button(app, "BEGINSWITH", "Account, Cash (USD) #")
        let target = button(app, "BEGINSWITH", "Receiving account, Cash (USD) #")
        assertExists(target, "The receiving card names its account")
        XCTAssertEqual(
            Set([source.label.suffix(2), target.label.suffix(2)]), ["#1", "#2"], "The two cards name the two accounts"
        )
        keepScreenshot(of: app, named: "transfer-numbered-accounts")
    }

    /// `first` and a line break, pasted before a note of `second`, came out as `firstsecond`
    /// with the keyboard gone: the pasted break was taken for the Return key.
    @MainActor
    func testPastedLineBreakStaysInTheNote() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)
        let entry = try XCTUnwrap(try other.apply(.recordEntry(EntryDraft(
            kind: .expense, day: LedgerDay.today(), accountID: wallet, amount: Amount(5), categoryID: food,
            note: "second"
        ))))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        button(app, "BEGINSWITH", "Expense, Food, Wallet").tap()
        let note = noteField(app)
        assertExists(note, "The editor opens")
        XCTAssertEqual(note.value as? String, "second")

        // The caret goes before the note, and the edit menu pastes there.
        UIPasteboard.general.string = "first\n"
        let start = note.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 1, dy: 0))
        start.tap()
        assertExists(app.keyboards.firstMatch, "The note takes the keyboard")
        let paste = app.menuItems["Paste"]
        for _ in 0..<3 where !paste.exists {
            start.tap()
            _ = paste.waitForExistence(timeout: 2)
        }
        assertExists(paste, "The edit menu offers Paste")
        paste.tap()
        let pasted = NSPredicate(format: "value == %@", "first\nsecond")
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation(for: pasted, evaluatedWith: note)], timeout: 5), .completed,
            "The pasted line keeps its break: \((note.value as? String ?? "").debugDescription)"
        )
        XCTAssertTrue(app.keyboards.firstMatch.exists, "A pasted break does not end the note")
        keepScreenshot(of: app, named: "entry-pasted-note")

        // The Return key still ends the note and adds nothing to it.
        note.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Return closes the keyboard")
        XCTAssertEqual(note.value as? String, "first\nsecond")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Delete entry"].waitForNonExistence(timeout: 5), "The editor closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entry(entry)?.note, "first\nsecond")
    }

    /// The clipboard holds one line break and nothing else, and it is pasted after a note of
    /// `first`. The text view told a paste from the Return key by a mark it kept for as long
    /// as its Paste command ran. The edit itself arrived after that, looked like the key,
    /// and closed the keyboard with nothing pasted.
    @MainActor
    func testPastedLineBreakOnItsOwnStaysInTheNote() throws {
        let (scratch, other) = try emptyScratch()
        let (wallet, food) = try walletAndFood(in: other)
        let entry = try XCTUnwrap(try other.apply(.recordEntry(EntryDraft(
            kind: .expense, day: LedgerDay.today(), accountID: wallet, amount: Amount(5), categoryID: food,
            note: "first"
        ))))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        button(app, "BEGINSWITH", "Expense, Food, Wallet").tap()
        let note = noteField(app)
        assertExists(note, "The editor opens")
        XCTAssertEqual(note.value as? String, "first")

        // The caret goes after the note, and the edit menu pastes there.
        UIPasteboard.general.string = "\n"
        let end = note.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        end.tap()
        let keyboard = app.keyboards.firstMatch
        assertExists(keyboard, "The note takes the keyboard")
        let paste = app.menuItems["Paste"]
        for _ in 0..<3 where !paste.exists {
            end.tap()
            _ = paste.waitForExistence(timeout: 2)
        }
        assertExists(paste, "The edit menu offers Paste")
        paste.tap()
        let pasted = NSPredicate(format: "value == %@", "first\n")
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation(for: pasted, evaluatedWith: note)], timeout: 5), .completed,
            "The pasted break is in the note: \((note.value as? String ?? "").debugDescription)"
        )
        XCTAssertTrue(keyboard.exists, "A pasted break does not end the note")
        note.typeText("second")
        XCTAssertEqual(note.value as? String, "first\nsecond")
        keepScreenshot(of: app, named: "entry-pasted-line-break")

        // The key on the keyboard still ends the note and adds nothing to it.
        let done = keyboard.buttons.matching(NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", "done", "done")).firstMatch
        assertExists(done, "The keyboard has its Done key")
        done.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "The key closes the keyboard")
        XCTAssertEqual(note.value as? String, "first\nsecond")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Delete entry"].waitForNonExistence(timeout: 5), "The editor closes")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entry(entry)?.note, "first\nsecond")
    }

    /// The import screen opens on an empty ledger that reports in USD. Its file holds one
    /// transfer and no closing balances, so nothing in it proposes a currency and the field
    /// starts from the ledger's. Another connection then makes that JPY. Import, with the
    /// field as it opened, made it USD again, and the transfer it brought kept Settings from
    /// changing it back.
    @MainActor
    func testImportDoesNotPutBackAnEarlierDefaultCurrency() throws {
        let (scratch, other) = try emptyScratch()
        XCTAssertEqual(other.snapshot.reportingCurrency, "USD")

        let app = launch(["-scratch", scratch, "-importFile", Fixture.url("legacy-transfers.csv").path])
        let field = app.textFields["import-currency"]
        assertExists(field, "The import screen shows the file")
        XCTAssertEqual(field.value as? String, "USD", "The field starts from the ledger's currency")
        let importButton = app.buttons["Import"]
        for _ in 0..<4 where !(importButton.exists && importButton.isHittable) {
            app.swipeUp()
        }

        // The other writer is still at work when Import is tapped, so the command fails and
        // the app reads the file. Its store knows the yen from then on, and only the screen
        // remembers that its USD came from the ledger as it was.
        try other.apply(.setReportingCurrency("JPY"))
        let lock = try FileLock(path: try scratchPath(scratch), .write)
        importButton.tap()
        XCTAssertTrue(
            text(app, startingWith: "The ledger file could not be updated").waitForExistence(timeout: 30),
            "The import says that the file was busy"
        )
        lock.release()
        XCTAssertEqual(field.value as? String, "USD", "The field is as it opened")

        importButton.tap()
        let refusal = text(app, startingWith: "The default currency was changed to JPY somewhere else")
        assertExists(refusal, "The import says why nothing was saved")
        XCTAssertFalse(app.staticTexts["Imported 1 entries"].exists, "Nothing was imported")
        XCTAssertEqual(field.value as? String, "JPY", "The field shows the currency the ledger has now")
        keepScreenshot(of: app, named: "import-default-currency-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.reportingCurrency, "JPY", "The newer currency stands")
        XCTAssertTrue(other.snapshot.acceptsImport, "The ledger is still empty")

        // Import again, with the yen on screen, goes through under them.
        importButton.tap()
        assertExists(app.staticTexts["Imported 1 entries"], "The import reports what it saved")
        try other.refresh()
        XCTAssertEqual(other.snapshot.reportingCurrency, "JPY")
        XCTAssertEqual(other.snapshot.entries.count, 1)
    }

    /// The import screen asks for a euro rate and shows none that the ledger holds. Another
    /// connection saves 2 for the balance day while the screen is open, and Import replaced
    /// it with the 1,25 typed here: an empty ledger still takes a rate, and nobody had seen
    /// the 2.
    @MainActor
    func testImportDoesNotReplaceARateSavedElsewhereUnseen() throws {
        let (scratch, other) = try emptyScratch()
        let cutoff = try XCTUnwrap(LedgerDay(iso: "2024-03-02"))

        let app = launch(["-scratch", scratch, "-importFile", Fixture.url("legacy-ledger.csv").path])
        let rate = app.textFields["import-rate-EUR"]
        assertExists(rate, "A rate is asked for the foreign currency")
        rate.tap()
        rate.typeText("1.25")
        let importButton = app.buttons["Import"]
        scroll(app, to: importButton)
        assertExists(app.staticTexts["Total on 2 March 2024, 17,50\(gap)$"], "The file's latest day is the balance day")

        try other.apply(.setRate(currency: "EUR", day: cutoff, value: Amount(2)))
        XCTAssertTrue(other.snapshot.acceptsImport, "A rate alone leaves the ledger empty")
        importButton.tap()
        let refusal = text(app, startingWith: "The ledger already holds a rate saved somewhere else: 1 EUR = 2\(gap)$ from 2 March 2024.")
        assertExists(refusal, "The import names the rate it would replace")
        XCTAssertTrue(refusal.label.hasSuffix("so nothing was imported yet. Check the rates, then import again."), refusal.label)
        XCTAssertFalse(app.staticTexts["Imported 4 entries"].exists, "Nothing was imported")
        XCTAssertEqual(rate.value as? String, "1.25", "The typed rate stays, to be confirmed")
        keepScreenshot(of: app, named: "import-rate-saved-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: cutoff), Amount(2), "The newer rate stands")
        XCTAssertTrue(other.snapshot.acceptsImport, "The ledger is still empty")

        // Import again, with the ledger's rate named on screen, replaces it.
        importButton.tap()
        assertExists(app.staticTexts["Imported 4 entries"], "The import reports what it saved")
        try other.refresh()
        XCTAssertEqual(other.snapshot.rate(for: "EUR", on: cutoff), try amount("1.25"))
        XCTAssertEqual(other.snapshot.entries.count, 4)
    }

    /// Another connection raises a 5 USD expense to 18 USD while its editor is open. Saving
    /// the editor, even with nothing changed in it, used to put the 5 back. Then the other
    /// connection deletes the entry: the refused delete used to leave the row, the old
    /// balance and the editor on screen.
    @MainActor
    func testEditorDoesNotOverwriteOrOutliveWhatAnotherWriterDid() throws {
        let (scratch, other) = try emptyScratch()
        let wallet = try XCTUnwrap(try other.apply(.createAccount(
            AccountDraft(name: "Wallet", currency: "USD", icon: "banknote", color: "green")
        )))
        let food = try XCTUnwrap(try other.apply(.createCategory(
            CategoryDraft(kind: .expense, name: "Food", icon: "cart", color: "sky")
        )))
        let draft = EntryDraft(kind: .expense, day: LedgerDay.today(), accountID: wallet, amount: Amount(5), categoryID: food)
        let entry = try XCTUnwrap(try other.apply(.recordEntry(draft)))

        let app = launch(["-scratch", scratch])
        let row = button(app, "BEGINSWITH", "Expense, Food, Wallet")
        assertExists(row, "The expense is listed")
        XCTAssertEqual(row.label, "Expense, Food, Wallet, \(minus)5\(gap)$")
        row.tap()
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "5\(gap)$")

        var raised = draft
        raised.amount = Amount(18)
        try other.apply(.updateEntry(entry, raised))

        // The editor still holds the 5. Its Save is refused, and it starts again from the 18.
        app.buttons["Save"].tap()
        assertExists(
            text(app, startingWith: "This entry was changed somewhere else"), "The editor says why nothing was saved"
        )
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "18\(gap)$", "The editor shows the entry as it is now")
        keepScreenshot(of: app, named: "entry-changed-elsewhere")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entry(entry)?.postings[0].amount, Amount(-18), "The 5 was not put back")

        // A note added to the entry as it is now is saved beside the 18. Return ends the note.
        let note = noteField(app)
        note.tap()
        note.typeText("market\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Return closes the keyboard")
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Expense, Food, Wallet, market, \(minus)18"), "The edit is saved")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entry(entry)?.note, "market")
        XCTAssertEqual(other.snapshot.entry(entry)?.postings[0].amount, Amount(-18))

        // Deleted elsewhere while its editor is open again.
        button(app, "BEGINSWITH", "Expense, Food, Wallet").tap()
        assertExists(app.buttons["Delete entry"], "The editor opens")
        try other.apply(.deleteEntry(entry))
        app.buttons["Delete entry"].tap()
        app.buttons["Delete"].tap()
        let alert = app.alerts["That did not work"]
        assertExists(alert, "The app says that the entry is gone")
        XCTAssertTrue(alert.staticTexts["That entry no longer exists."].exists)
        keepScreenshot(of: app, named: "entry-deleted-elsewhere")
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["Delete entry"].waitForNonExistence(timeout: 5), "The editor is closed")
        assertExists(app.staticTexts["No entries in this period."], "The deleted row is gone")
        assertExists(element(app, labelled: "Ending balance, 0\(gap)$"), "The balance follows the file")
    }

    /// While a ledger has no movements another writer can change its default currency. A 5 EUR
    /// expense typed to be valued in dollars used to be saved valued in yen, once a command
    /// that had nothing to do with it refreshed the app.
    @MainActor
    func testPendingExpenseIsNotValuedInAnotherDefaultCurrency() throws {
        let (scratch, other) = try emptyScratch()
        let today = LedgerDay.today()
        _ = try other.apply(.createAccount(AccountDraft(name: "Pocket", currency: "EUR", icon: "banknote", color: "green")))
        _ = try other.apply(.createCategory(CategoryDraft(kind: .expense, name: "Food", icon: "cart", color: "sky")))
        try other.apply(.setRate(currency: "EUR", day: today, value: try amount("1.1")))

        let app = launch(["-scratch", scratch])
        app.buttons["Add entry"].tap()
        app.buttons["Food"].tap()
        app.buttons["5"].tap()
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "5\(gap)€")

        // A yen rate makes sure a missing rate is not what stops the save below.
        try other.apply(.setReportingCurrency("JPY"))
        try other.apply(.setRate(currency: "EUR", day: today, value: Amount(160)))

        // Adding a category from the open entry sheet refreshes the app.
        app.buttons["Category, Food"].tap()
        app.buttons["New category"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Fun")
        app.buttons["Save"].tap()
        app.buttons["Fun"].tap()

        // The account still reads in euros. The 5 was entered to be valued in dollars.
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "0\(gap)€", "The pending amount is gone")
        assertExists(
            app.staticTexts["A currency changed while you were editing. Check the currencies and enter the amount again."],
            "The form explains the empty amount"
        )
        keepScreenshot(of: app, named: "entry-default-currency-changed")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter an amount greater than zero."], "There is nothing to save")
        try other.refresh()
        XCTAssertTrue(other.snapshot.entries.isEmpty, "Nothing was booked")

        // Entered again, it is valued in the currency the ledger has now.
        app.buttons["6"].tap()
        app.buttons["Save"].tap()
        assertExists(button(app, "BEGINSWITH", "Expense, Fun, Pocket, \(minus)6\(gap)€"), "The new amount is saved")
        try other.refresh()
        XCTAssertEqual(other.snapshot.entries.map(\.reportingAmount), [Amount(-960)])
    }

    /// Another connection resets the ledger and fills it again. The copy is taken from the
    /// file, so Export used to hand over a ledger the app had never shown.
    @MainActor
    func testExportOfALedgerResetElsewhereIsRefused() throws {
        let (scratch, other) = try emptyScratch()
        _ = try other.apply(.createAccount(AccountDraft(name: "Original", currency: "USD", icon: "banknote", color: "green")))

        let app = launch(["-scratch", scratch, "-tab", "accounts", "-show", "settings"])
        let export = app.buttons["Export a copy of the ledger"]
        assertExists(export, "Settings is open")
        try other.apply(.deleteAllData)
        _ = try other.apply(.createAccount(AccountDraft(name: "Replacement", currency: "USD", icon: "banknote", color: "green")))

        export.tap()
        let alert = app.alerts["That did not work"]
        assertExists(alert, "The app says that the ledger was reset")
        XCTAssertTrue(text(alert, startingWith: "The ledger was reset from somewhere else").exists)
        XCTAssertFalse(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "6Money-")).firstMatch.exists,
            "No file reaches the share sheet"
        )
        alert.buttons["OK"].tap()
        XCTAssertTrue(export.waitForNonExistence(timeout: 5), "Settings closed with the ledger it was opened on")
        assertExists(button(app, "BEGINSWITH", "Replacement, 0\(gap)$"), "The ledger in the file is shown")
        XCTAssertFalse(button(app, "BEGINSWITH", "Original").exists)
        let staged = try XCTUnwrap(AppContainer.url).appendingPathComponent("tmp/Export").path
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: staged)) ?? [], [], "The refused copy is removed")
    }

    /// The parser fixture's note holds a line break. Every key typed into it used to count as
    /// Return: the break was replaced, the keyboard closed, and one character was saved.
    @MainActor
    func testTypingIntoAnImportedNoteKeepsItsLineBreak() throws {
        let scratch = UUID().uuidString
        let app = launch(["-scratch", scratch, "-importFile", Fixture.url("legacy-parser-cases.csv").path])
        let rate = app.textFields["import-rate-EUR"]
        assertExists(rate, "A rate is asked for the foreign currency")
        rate.tap()
        rate.typeText("1.1")
        let commit = app.buttons["Import"]
        if !commit.isHittable {
            app.swipeUp()
        }
        commit.tap()
        assertExists(app.staticTexts["Imported 3 entries"], "The import reports what it saved")
        app.buttons["Done"].tap()

        app.tabBars.buttons["Transactions"].tap()
        app.buttons["Period"].tap()
        app.buttons["All time"].tap()
        let expense = button(app, "BEGINSWITH", "Expense, Set supplies (Props), Stage wallet")
        assertExists(expense, "The imported expense is listed")
        expense.tap()

        let imported = "  keep \"both\"\nlines  "
        let note = noteField(app)
        assertExists(note, "The editor opens")
        XCTAssertEqual(note.value as? String, imported, "The note is shown as imported")
        note.tap()
        note.typeText("ABCD")
        let typed = try XCTUnwrap(note.value as? String)
        XCTAssertEqual(typed.count, imported.count + 4, "Every typed character is in the note: \(typed.debugDescription)")
        XCTAssertTrue(typed.contains("ABCD") && typed.contains("\n"), "The line break stays: \(typed.debugDescription)")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "The keyboard stays up while typing")
        keepScreenshot(of: app, named: "entry-multiline-note")

        // Return ends the note and adds nothing to it.
        note.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Return closes the keyboard")
        XCTAssertEqual(note.value as? String, typed)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Delete entry"].waitForNonExistence(timeout: 5), "The editor closes")

        // One expense holds the edited note, still on two lines. Its twin is as imported.
        let other = try otherConnection(to: scratch)
        let notes = other.snapshot.entries.filter { $0.kind == .expense }.map(\.note)
        XCTAssertEqual(notes.filter { $0 == imported }.count, 1)
        let edited = try XCTUnwrap(notes.first { $0.contains("ABCD") })
        XCTAssertEqual(
            edited.replacingOccurrences(of: "ABCD", with: "").trimmingCharacters(in: .whitespaces),
            "keep \"both\"\nlines", "Only the four letters were added: \(edited.debugDescription)"
        )
    }

    /// An import can leave two accounts of one name, an income and an expense of zero, and an
    /// entry in a subcategory that is archived later. Each used to read like something else.
    @MainActor
    func testSameNamesZeroAmountsAndAnArchivedSubcategoryAreToldApart() throws {
        let (scratch, other) = try emptyScratch()
        let lines = [
            "DATE,TYPE,FROM ACCOUNT,TO ACCOUNT / TO CATEGORY,AMOUNT,CURRENCY,AMOUNT 2,CURRENCY 2,TAGS,NOTES",
            "03.03.2024,Income,Cash,Tickets,0,USD,0,USD,,",
            "03.03.2024,Expense,Cash,Props,0,EUR,0,EUR,,",
            "02.03.2024,Expense,Cash,Books (Print),3,USD,3,USD,,",
            "02.03.2024,Expense,Cash,Books (Pocket),2,USD,2,USD,,",
            ",",
            "NAME,BALANCE,CURRENCY",
            "Cash,10,USD",
            "Cash,4,EUR",
            "Card,1,USD",
        ]
        let batch = try ImportPlanner.plan(
            try LegacyExport(data: Data((lines.joined(separator: "\n") + "\n").utf8)),
            options: ImportOptions(
                reportingCurrency: "USD", cutoffDay: try XCTUnwrap(LedgerDay(iso: "2024-03-03")),
                rates: ["EUR": try amount("1.25")]
            )
        )
        try other.apply(.importBatch(batch))
        let print = try XCTUnwrap(other.snapshot.categories.first { $0.name == "Print" })
        try other.apply(.setCategoryArchived(print.id, true))

        let app = launch(["-scratch", scratch, "-tab", "transactions"])
        app.buttons["Period"].tap()
        app.buttons["All time"].tap()

        // A zero is signed by its kind, so the two rows do not differ by color alone.
        let income = button(app, "BEGINSWITH", "Income, Tickets, Cash")
        assertExists(income, "The zero income is listed")
        XCTAssertEqual(income.label, "Income, Tickets, Cash, +0\(gap)$")
        XCTAssertEqual(button(app, "BEGINSWITH", "Expense, Props, Cash").label, "Expense, Props, Cash, \(minus)0\(gap)€")
        assertExists(app.staticTexts["+0\(gap)$"], "The sign is on screen")
        assertExists(app.staticTexts["\(minus)0\(gap)€"], "The sign is on screen")
        keepScreenshot(of: app, named: "transactions-zero-amounts")

        // The scope menu names the currency of the two accounts that share a name.
        button(app, "BEGINSWITH", "All accounts, ").tap()
        assertExists(app.buttons["Cash (USD)"], "The dollar account is named apart")
        assertExists(app.buttons["Cash (EUR)"], "So is the euro account")
        XCTAssertTrue(app.buttons["Card"].exists, "A name of its own stays as it is")
        keepScreenshot(of: app, named: "scope-menu-same-names")
        app.buttons["Cash (EUR)"].tap()
        assertExists(element(app, labelled: "Cash (EUR), 4\(gap)€"), "The header names the account as the menu did")
        button(app, "BEGINSWITH", "Cash (EUR), 4").tap()
        app.buttons["All accounts"].tap()

        // The entry filed under the archived subcategory shows it, marked and selected.
        button(app, "BEGINSWITH", "Expense, Books (Print), Cash").tap()
        assertExists(app.buttons["Category, Books"], "The editor opens on the parent category")
        let chip = app.buttons["Print, archived"]
        assertExists(chip, "The archived subcategory is shown")
        XCTAssertTrue(chip.isSelected, "It is the one the entry is filed under")
        XCTAssertTrue(app.buttons["Pocket"].exists, "The active subcategory is offered beside it")
        keepScreenshot(of: app, named: "entry-archived-subcategory")

        // The account card of the form and its menu tell the two accounts apart too.
        app.buttons["Account, Cash (USD)"].tap()
        assertExists(app.buttons["Cash (EUR)"], "The account menu names the currency")
        app.buttons["Cash (USD)"].tap()
        app.buttons["Cancel"].tap()

        // An entry filed elsewhere and a new entry are not offered the archived subcategory.
        button(app, "BEGINSWITH", "Expense, Books (Pocket), Cash").tap()
        assertExists(app.buttons["Category, Books"], "The other editor opens")
        XCTAssertFalse(app.buttons["Print, archived"].exists)
        app.buttons["Cancel"].tap()
        app.buttons["Add entry"].tap()
        app.buttons["Books"].tap()
        assertExists(app.buttons["Pocket"], "The new entry is offered the active subcategory")
        XCTAssertFalse(app.buttons["Print, archived"].exists)
    }

    /// 5 typed as dollars used to be saved as 5 yen: another writer changed the account's
    /// currency, and a command that had nothing to do with the entry refreshed the app.
    @MainActor
    func testTypedAmountDoesNotFollowItsAccountIntoAnotherCurrency() throws {
        let scratch = UUID().uuidString
        let app = launch(["-scratch", scratch])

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
        app.buttons["5"].tap()
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "5\(gap)$")

        // The account has no entries yet, so its currency can still change. A yen rate makes
        // sure a missing rate is not what stops the save below.
        let other = try otherConnection(to: scratch)
        let wallet = try XCTUnwrap(other.snapshot.accounts.first)
        try other.apply(.updateAccount(
            wallet.id, AccountDraft(name: wallet.name, currency: "JPY", icon: wallet.icon, color: wallet.color)
        ))
        try other.apply(.setRate(currency: "JPY", day: LedgerDay.today(), value: try amount("0.01")))

        // Adding a category from the open entry sheet refreshes the app.
        app.buttons["Category, Food"].tap()
        app.buttons["New category"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Fun")
        app.buttons["Save"].tap()
        app.buttons["Fun"].tap()

        // The 5 was dollars, so it is gone, and the form says why.
        XCTAssertEqual(app.staticTexts["entry-amount"].label, "0\(gap)¥", "The dollar amount is not shown as yen")
        assertExists(
            app.staticTexts["A currency changed while you were editing. Check the currencies and enter the amount again."],
            "The form explains the empty amount"
        )
        keepScreenshot(of: app, named: "entry-currency-changed")
        app.buttons["Save"].tap()
        assertExists(app.staticTexts["Enter an amount greater than zero."], "There is nothing to save")
        app.buttons["Cancel"].tap()
        assertExists(app.staticTexts["No entries in this period."], "Nothing was booked")
        try other.refresh()
        XCTAssertTrue(other.snapshot.entries.isEmpty, "The file holds no entry either")
    }

    /// Resetting the ledger and importing the same file again gives the new entries the IDs
    /// of the old ones. The first Save from an editor of the old ledger was refused, and the
    /// second used to overwrite the new ledger's entry with the old draft.
    @MainActor
    func testEditorOfAReplacedLedgerClosesWithoutSaving() throws {
        let scratch = UUID().uuidString
        let file = Fixture.url("legacy-ledger.csv")
        let app = launch(["-scratch", scratch, "-importFile", file.path])
        let rate = app.textFields["import-rate-EUR"]
        assertExists(rate, "A rate is asked for the foreign currency")
        rate.tap()
        rate.typeText("1.25")
        let commit = app.buttons["Import"]
        if !commit.isHittable {
            app.swipeUp()
        }
        commit.tap()
        assertExists(app.staticTexts["Imported 4 entries"], "The import reports what it saved")
        app.buttons["Done"].tap()

        app.tabBars.buttons["Transactions"].tap()
        let expense = button(app, "BEGINSWITH", "Expense, Sample books (Print), Pocket EUR")
        assertExists(expense, "The imported expense is listed")
        expense.tap()
        app.buttons["Clear"].tap()
        app.buttons["2"].tap()

        let other = try otherConnection(to: scratch)
        let batch = try ImportPlanner.plan(
            try LegacyExport(data: try Data(contentsOf: file)),
            options: ImportOptions(
                reportingCurrency: "USD", cutoffDay: try XCTUnwrap(LedgerDay(iso: "2024-03-02")),
                rates: ["EUR": try amount("1.25")]
            )
        )
        try other.apply(.deleteAllData)
        try other.apply(.importBatch(batch))

        // The save is refused, and the editor goes with the ledger it was opened on.
        app.buttons["Save"].tap()
        let alert = app.alerts["That did not work"]
        assertExists(alert, "The app says that the ledger was reset")
        keepScreenshot(of: app, named: "ledger-replaced")
        XCTAssertTrue(
            alert.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH %@", "The ledger was reset from somewhere else")
            ).firstMatch.exists
        )
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["Delete entry"].waitForNonExistence(timeout: 5), "The editor is closed")
        XCTAssertFalse(app.buttons["Save"].exists, "There is no Save left to tap a second time")
        assertExists(expense, "The new ledger's entries are listed")
        try other.refresh()
        XCTAssertEqual(
            other.snapshot.entries.filter { $0.kind == .expense }.map(\.postings[0].amount.text), ["-3", "-3"],
            "The old draft did not reach the new ledger"
        )

        // An editor opened on the new ledger saves as usual.
        expense.tap()
        app.buttons["Clear"].tap()
        app.buttons["2"].tap()
        app.buttons["Save"].tap()
        assertExists(button(app, "CONTAINS", "\(minus)2\(gap)€"), "The new ledger takes an edit of its own")
    }

    /// Two incomes of 1 EUR at 1,004 USD. On the second day the balance starts at 1,004 and
    /// ends at 2,008, which show as 1 and 2,01 around a change of 1 with no cent to spare.
    @MainActor
    func testPeriodBalancesNameWhatRoundingLeavesOver() throws {
        let scratch = UUID().uuidString
        var app = launch(["-scratch", scratch])
        assertExists(app.staticTexts["No accounts yet"], "The first launch creates the ledger file")
        app.terminate()

        let today = LedgerDay.today()
        let store = try otherConnection(to: scratch)
        let pocket = try XCTUnwrap(try store.apply(.createAccount(
            AccountDraft(name: "Pocket", currency: "EUR", icon: "banknote", color: "green")
        )))
        let pay = try XCTUnwrap(try store.apply(.createCategory(
            CategoryDraft(kind: .income, name: "Pay", icon: "banknote", color: "mint")
        )))
        try store.apply(.setRate(currency: "EUR", day: today.adding(days: -7), value: try amount("1.004")))
        for daysAgo in [1, 0] {
            try store.apply(.recordEntry(EntryDraft(
                kind: .income, day: today.adding(days: -daysAgo), accountID: pocket, amount: Amount(1), categoryID: pay
            )))
        }

        app = launch(["-scratch", scratch, "-tab", "overview"])
        app.buttons["Period"].tap()
        button(app, "BEGINSWITH", "Today, ").tap()
        assertExists(element(app, labelled: "Starting balance, 1\(gap)$"), "The day starts at 1,004")
        assertExists(element(app, labelled: "Net change, 1\(gap)$"), "It adds 1,004")
        assertExists(element(app, labelled: "Ending balance, 2,01\(gap)$"), "It ends at 2,008")
        assertExists(element(app, labelled: "Rounding, +0,01\(gap)$"), "The cent between them is named")
        keepScreenshot(of: app, named: "overview-rounding")

        app.tabBars.buttons["Transactions"].tap()
        assertExists(element(app, labelled: "Starting balance, 1\(gap)$"), "The cards show the same balances")
        assertExists(element(app, labelled: "Ending balance, 2,01\(gap)$"), "The cards show the same balances")
        assertExists(element(app, labelled: "Rounding, +0,01\(gap)$"), "The cards name the cent too")
        keepScreenshot(of: app, named: "transactions-rounding")
    }
}
