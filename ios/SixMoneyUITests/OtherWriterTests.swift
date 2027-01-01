import LedgerCore
import LedgerStore
import OneMoneyCSV
import XCTest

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

    /// A second connection to the scratch ledger the app was launched on.
    private func otherConnection(to scratch: String) throws -> LedgerStore {
        guard AppContainer.isVisible else {
            throw XCTSkip("The app's ledger file can be reached from the test runner only in the Simulator.")
        }
        let container = try XCTUnwrap(AppContainer.url, "The tested app's container was not found")
        let path = container.appendingPathComponent("tmp/scratch-\(scratch).sqlite").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "The app created its scratch ledger")
        return try LedgerStore(path: path, defaultCurrency: "USD")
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
    private func noteField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "entry-note").firstMatch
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
        assertExists(element(app, labelled: "Cash, 4\(gap)€"), "The menu item opens the account it named")
        button(app, "BEGINSWITH", "Cash, 4").tap()
        app.buttons["All accounts"].tap()

        // The entry filed under the archived subcategory shows it, marked and selected.
        button(app, "BEGINSWITH", "Expense, Books (Print), Cash").tap()
        assertExists(app.buttons["Category, Books"], "The editor opens on the parent category")
        let chip = app.buttons["Print, archived"]
        assertExists(chip, "The archived subcategory is shown")
        XCTAssertTrue(chip.isSelected, "It is the one the entry is filed under")
        XCTAssertTrue(app.buttons["Pocket"].exists, "The active subcategory is offered beside it")
        keepScreenshot(of: app, named: "entry-archived-subcategory")

        // The account menu of the form tells the two accounts apart too.
        app.buttons["Account, Cash"].tap()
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
