import Foundation
import LedgerCore
import Testing
@testable import LedgerStore

/// A ledger file in a private temporary folder, removed when the test ends.
final class TemporaryLedger {
    let folder: URL
    var path: String { folder.appendingPathComponent("ledger.sqlite").path }

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sixmoney-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    func open() throws -> LedgerStore {
        try LedgerStore(path: path, defaultCurrency: "USD")
    }
}

func amount(_ text: String) -> Amount {
    Amount(text: text)!
}

func day(_ iso: String) -> LedgerDay {
    LedgerDay(iso: iso)!
}

func newStore() throws -> LedgerStore {
    try LedgerStore(path: ":memory:", defaultCurrency: "USD")
}

func addAccount(_ store: LedgerStore, _ name: String, _ currency: String) throws -> UUID {
    try #require(try store.apply(.createAccount(
        AccountDraft(name: name, currency: currency, icon: "banknote", color: "green")
    )))
}

func addCategory(_ store: LedgerStore, _ kind: CategoryKind, _ name: String, parent: UUID? = nil) throws -> UUID {
    try #require(try store.apply(.createCategory(
        CategoryDraft(kind: kind, parentID: parent, name: name, icon: "book", color: "blue")
    )))
}

/// What a background thread found, for the test that started it.
final class FirstFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var first: String?
    private var finished = false

    func record(_ message: String) {
        lock.withLock { first = first ?? message }
    }

    func finish() {
        lock.withLock { finished = true }
    }

    var message: String? { lock.withLock { first } }
    var isFinished: Bool { lock.withLock { finished } }
}

@Suite struct LedgerStoreTests {
    @Test func savedExpenseSurvivesReopen() throws {
        let ledger = try TemporaryLedger()
        var store: LedgerStore? = try ledger.open()
        let accountID = try addAccount(try #require(store), "Envelope", "USD")
        let categoryID = try addCategory(try #require(store), .expense, "Books")
        let entryID = try #require(try store?.apply(.recordEntry(EntryDraft(
            kind: .expense, day: day("2024-03-02"), accountID: accountID, amount: amount("12.50"),
            categoryID: categoryID, note: "  sample  "
        ))))
        store = nil

        let snapshot = try ledger.open().snapshot
        #expect(snapshot.balance(of: accountID).text == "-12.5")
        let entry = try #require(snapshot.entry(entryID))
        #expect(entry.kind == .expense)
        #expect(entry.note == "sample")
        #expect(entry.reportingAmount.text == "-12.5")
        #expect(entry.sequence == 0)
        #expect(entry.revision == 1)
        #expect(snapshot.account(accountID)?.isDefault == true)
        #expect(snapshot.reportingCurrency == "USD")
    }

    @Test func transferMovesBothLegsTogether() throws {
        let store = try newStore()
        let usd = try addAccount(store, "Envelope", "USD")
        let eur = try addAccount(store, "Pocket", "EUR")
        let transfer = EntryDraft(
            kind: .transfer, day: day("2024-03-02"), accountID: usd, amount: amount("10"),
            counterAccountID: eur
        )
        #expect(throws: LedgerError.counterAmountRequired) {
            try store.apply(.recordEntry(transfer))
        }
        #expect(store.snapshot.entries.isEmpty)

        var complete = transfer
        complete.counterAmount = amount("8")
        let id = try #require(try store.apply(.recordEntry(complete)))
        #expect(store.snapshot.balance(of: usd).text == "-10")
        #expect(store.snapshot.balance(of: eur).text == "8")
        #expect(store.snapshot.entry(id)?.reportingAmount.isZero == true)

        try store.apply(.deleteEntry(id))
        #expect(store.snapshot.balance(of: usd).isZero)
        #expect(store.snapshot.balance(of: eur).isZero)
        #expect(try store.tombstones("entry") == [id.uuidString.lowercased()])
    }

    /// A command could name a second amount for a new transfer inside one currency. Ten
    /// dollars left one account and fifty arrived in the other: the accounts held 40 USD
    /// more, and the net change, which counts a transfer as nothing, stayed where it was.
    @Test func newTransferWithinOneCurrencyMovesOneAmount() throws {
        let store = try newStore()
        let envelope = try addAccount(store, "Envelope", "USD")
        let tin = try addAccount(store, "Tin", "USD")
        let pocket = try addAccount(store, "Pocket", "EUR")
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-01"), value: amount("1.25")))
        let settings = PeriodSettings()
        var draft = EntryDraft(
            kind: .transfer, day: day("2024-03-02"), accountID: envelope, amount: amount("10"),
            counterAccountID: tin, counterAmount: amount("50")
        )
        #expect(throws: LedgerError.transferAmountsDiffer) { try store.apply(.recordEntry(draft)) }
        draft.counterAmount = amount("9.99")
        #expect(throws: LedgerError.transferAmountsDiffer) { try store.apply(.recordEntry(draft)) }
        #expect(store.snapshot.entries.isEmpty)
        #expect(try store.changeSequence() == 4)

        // The same amount named twice is one amount, and so is one named once.
        draft.counterAmount = amount("10")
        let id = try #require(try store.apply(.recordEntry(draft)))
        draft.counterAmount = nil
        try store.apply(.recordEntry(draft))
        #expect(store.snapshot.balance(of: envelope).text == "-20")
        #expect(store.snapshot.balance(of: tin).text == "20")
        #expect(store.snapshot.holdings(on: day("2024-03-02")).total.isZero)
        #expect(store.snapshot.summary(of: .allTime, scope: .all, settings: settings).net.isZero)

        // An edit is held to it too: this transfer never had two amounts to keep.
        draft.counterAmount = amount("50")
        #expect(throws: LedgerError.transferAmountsDiffer) { try store.apply(.updateEntry(id, draft)) }
        #expect(store.snapshot.entry(id)?.postings.map(\.amount.text) == ["-10", "10"])

        // Between two currencies each side has its own amount, as before.
        draft.counterAccountID = pocket
        draft.counterAmount = amount("8")
        try store.apply(.updateEntry(id, draft))
        #expect(store.snapshot.entry(id)?.postings.map(\.amount.text) == ["-10", "8"])
        // Back inside one currency, the 8 that was euros is not taken for dollars.
        draft.counterAccountID = tin
        #expect(throws: LedgerError.transferAmountsDiffer) { try store.apply(.updateEntry(id, draft)) }
    }

    @Test func foreignEntryNeedsARateAndBooksAtIt() throws {
        let store = try newStore()
        let eur = try addAccount(store, "Pocket", "EUR")
        let category = try addCategory(store, .expense, "Books")
        let draft = EntryDraft(
            kind: .expense, day: day("2024-03-03"), accountID: eur, amount: amount("5"), categoryID: category
        )
        #expect(throws: LedgerError.missingRate("EUR")) {
            try store.apply(.recordEntry(draft))
        }

        try store.apply(.setRate(currency: "EUR", day: day("2024-03-02"), value: amount("1.25")))
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-04"), value: amount("1.40")))
        let id = try #require(try store.apply(.recordEntry(draft)))
        #expect(store.snapshot.entry(id)?.reportingAmount.text == "-6.25")

        // A changed note keeps the booked value. A changed amount is valued again.
        var edited = draft
        edited.note = "paperback"
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-03"), value: amount("1.30")))
        try store.apply(.updateEntry(id, edited))
        #expect(store.snapshot.entry(id)?.reportingAmount.text == "-6.25")
        #expect(store.snapshot.entry(id)?.revision == 2)
        edited.amount = amount("10")
        try store.apply(.updateEntry(id, edited))
        #expect(store.snapshot.entry(id)?.reportingAmount.text == "-13")
    }

    @Test func balanceActionPostsTheDifference() throws {
        let store = try newStore()
        let account = try addAccount(store, "Envelope", "USD")
        let id = try #require(try store.apply(.setBalance(
            accountID: account, target: amount("40"), day: day("2024-03-02"), note: ""
        )))
        let entry = try #require(store.snapshot.entry(id))
        #expect(entry.kind == .adjustment)
        #expect(entry.origin == .manual)
        #expect(entry.postings == [Posting(accountID: account, amount: amount("40"))])
        #expect(throws: LedgerError.nothingToAdjust) {
            try store.apply(.setBalance(accountID: account, target: amount("40"), day: day("2024-03-02"), note: ""))
        }
    }

    @Test func sequencesAndMovesBetweenDays() throws {
        let store = try newStore()
        let account = try addAccount(store, "Envelope", "USD")
        let category = try addCategory(store, .income, "Pay")
        func draft(_ iso: String, _ text: String) -> EntryDraft {
            EntryDraft(kind: .income, day: day(iso), accountID: account, amount: amount(text), categoryID: category)
        }
        let first = try #require(try store.apply(.recordEntry(draft("2024-03-01", "1"))))
        let second = try #require(try store.apply(.recordEntry(draft("2024-03-01", "2"))))
        let third = try #require(try store.apply(.recordEntry(draft("2024-03-02", "3"))))
        #expect(store.snapshot.entries.map(\.id) == [third, second, first])

        try store.apply(.updateEntry(first, draft("2024-03-02", "1")))
        #expect(store.snapshot.entries.map(\.id) == [first, third, second])
        #expect(store.snapshot.entry(first)?.sequence == 1)
        #expect(store.snapshot.balance(of: account, through: day("2024-03-01")).text == "2")
        #expect(store.snapshot.balance(of: account).text == "6")
    }

    @Test func accountAndCategoryRules() throws {
        let store = try newStore()
        let first = try addAccount(store, "Envelope", "USD")
        let second = try addAccount(store, "Tin", "EUR")
        #expect(throws: LedgerError.emptyName) {
            try store.apply(.createAccount(AccountDraft(name: "  ", currency: "USD", icon: "x", color: "red")))
        }
        #expect(throws: LedgerError.invalidCurrency("usd")) {
            try store.apply(.createAccount(AccountDraft(name: "Bad", currency: "usd", icon: "x", color: "red")))
        }

        // Only one account carries the star.
        #expect(store.snapshot.defaultAccount?.id == first)
        try store.apply(.setDefaultAccount(second))
        #expect(store.snapshot.accounts.filter(\.isDefault).map(\.id) == [second])
        try store.apply(.setAccountArchived(second, true))
        #expect(store.snapshot.defaultAccount == nil)

        // The currency can change until the first posting locks it.
        let renamed = AccountDraft(name: "Envelope", currency: "GBP", icon: "banknote", color: "green")
        try store.apply(.updateAccount(first, renamed))
        #expect(store.snapshot.account(first)?.currency == "GBP")
        try store.apply(.updateAccount(first, AccountDraft(name: "Envelope", currency: "USD", icon: "banknote", color: "green")))
        try store.apply(.setBalance(accountID: first, target: amount("1"), day: day("2024-03-02"), note: ""))
        #expect(throws: LedgerError.currencyLocked) {
            try store.apply(.updateAccount(first, renamed))
        }

        let parent = try addCategory(store, .expense, "Travel")
        let child = try addCategory(store, .expense, "Hotels", parent: parent)
        #expect(store.snapshot.categoryLabel(child) == "Travel (Hotels)")
        #expect(store.snapshot.rootCategory(of: child)?.id == parent)
        #expect(throws: LedgerError.subcategoryNeedsTopLevelParent) {
            try store.apply(.createCategory(CategoryDraft(kind: .expense, parentID: child, name: "Deep", icon: "x", color: "red")))
        }
        #expect(throws: LedgerError.categoryKindMismatch) {
            try store.apply(.createCategory(CategoryDraft(kind: .income, parentID: parent, name: "Odd", icon: "x", color: "red")))
        }
    }

    @Test func aStaleStarCannotMakeAnArchivedAccountTheDefault() throws {
        let ledger = try TemporaryLedger()
        let writer = try ledger.open()
        let first = try addAccount(writer, "Envelope", "USD")
        let second = try addAccount(writer, "Tin", "USD")
        let stale = try ledger.open()
        try writer.apply(.setAccountArchived(second, true))
        let before = try writer.changeSequence()
        #expect(throws: LedgerError.accountArchived) { try stale.apply(.setDefaultAccount(second)) }
        #expect(throws: LedgerError.accountArchived) { try writer.apply(.setDefaultAccount(second)) }
        #expect(try writer.changeSequence() == before)
        #expect(try ledger.open().snapshot.defaultAccount?.id == first)
        _ = try addAccount(writer, "Jar", "USD")
        try writer.apply(.setAccountArchived(second, false))
        #expect(writer.snapshot.accounts.filter(\.isDefault).map(\.id) == [first])
    }

    /// An account's sheet shows Tin in euros, and another connection renames the account and
    /// moves it to dollars. The star, tapped on the sheet as it was, checked only that the
    /// account was active: every new entry then started on an account that nobody had seen
    /// there as it is.
    @Test func staleStarLeavesANewerAccountWithoutIt() throws {
        let ledger = try TemporaryLedger()
        let sheet = try ledger.open()
        let envelope = try addAccount(sheet, "Envelope", "USD")
        let tin = try addAccount(sheet, "Tin", "EUR")
        // What the sheet shows from the moment it opens.
        let shown = try #require(sheet.snapshot.account(tin))
        #expect(!shown.isDefault)
        #expect(sheet.snapshot.defaultAccount?.id == envelope)

        let other = try ledger.open()
        try other.apply(.updateAccount(tin, AccountDraft(name: "Travel", currency: "USD", icon: "banknote", color: "green")))
        let saved = try other.changeSequence()

        // The store has not read the change, and names the revision it last published.
        #expect(throws: LedgerError.accountChanged) { try sheet.apply(.setDefaultAccount(tin)) }
        #expect(throws: LedgerError.accountChanged) { try sheet.apply(.setDefaultAccount(tin, revision: shown.revision)) }
        // A command about something else brings it up to date. The sheet still shows the
        // first revision, and only what the star names tells that.
        _ = try addCategory(sheet, .expense, "Books")
        #expect(sheet.snapshot.account(tin)?.name == "Travel")
        #expect(throws: LedgerError.accountChanged) { try sheet.apply(.setDefaultAccount(tin, revision: shown.revision)) }
        #expect(throws: LedgerError.accountChanged) { try sheet.apply(.setDefaultAccount(tin, revision: 99)) }
        #expect(try other.changeSequence() == saved + 1)
        var kept = try ledger.open().snapshot
        #expect(kept.defaultAccount?.id == envelope, "The star stays where it was")
        #expect(kept.account(tin)?.revision == shown.revision + 1)
        #expect(kept.account(envelope)?.revision == 1)

        // From the account as it is, the star moves, and both accounts are saved again.
        let current = try #require(kept.account(tin)).revision
        try sheet.apply(.setDefaultAccount(tin, revision: current))
        kept = try ledger.open().snapshot
        #expect(kept.accounts.filter(\.isDefault).map(\.id) == [tin])
        #expect(kept.account(tin)?.revision == current + 1)
        #expect(kept.account(envelope)?.revision == 2)
        // The star it has already is named in the same way, and changes nothing.
        #expect(throws: LedgerError.accountChanged) { try sheet.apply(.setDefaultAccount(tin, revision: current)) }
        try sheet.apply(.setDefaultAccount(tin, revision: current + 1))
        kept = try ledger.open().snapshot
        #expect(kept.accounts.filter(\.isDefault).map(\.id) == [tin])
        #expect(kept.account(tin)?.revision == current + 1)

        // An archived account is refused as one, whichever revision the star names.
        try other.refresh()
        try other.apply(.setAccountArchived(envelope, true))
        #expect(throws: LedgerError.accountArchived) { try sheet.apply(.setDefaultAccount(envelope, revision: 2)) }
        #expect(throws: LedgerError.accountArchived) { try sheet.apply(.setDefaultAccount(envelope)) }
    }

    @Test func failedCommandLeavesNoTrace() throws {
        let store = try newStore()
        let before = try store.changeSequence()
        #expect(throws: LedgerError.unknownAccount) {
            try store.apply(.recordEntry(EntryDraft(
                kind: .income, day: day("2024-03-02"), accountID: UUID(), amount: amount("1")
            )))
        }
        #expect(try store.changeSequence() == before)

        let account = try addAccount(store, "Envelope", "USD")
        #expect(try store.changeSequence() == before + 1)
        let ledgerID = store.snapshot.ledgerID
        try store.apply(.deleteAllData)
        #expect(store.snapshot.accounts.isEmpty)
        #expect(store.snapshot.account(account) == nil)
        #expect(store.snapshot.ledgerID != ledgerID)
    }

    /// A balance and a rate with 19 fraction digits each make a value of 38. Adding a second
    /// account to it used to stop the app, at every launch, once the rate was saved.
    @Test func longValuationsSumAfterReopen() throws {
        let ledger = try TemporaryLedger()
        var store: LedgerStore? = try ledger.open()
        let eur = try addAccount(try #require(store), "Pocket", "EUR")
        let usd = try addAccount(try #require(store), "Envelope", "USD")
        let long = amount("1.0000000000000000001")
        try store?.apply(.setRate(currency: "EUR", day: day("2024-03-01"), value: long))
        try store?.apply(.setBalance(accountID: eur, target: long, day: day("2024-03-02"), note: ""))
        try store?.apply(.setBalance(accountID: usd, target: amount("10"), day: day("2024-03-02"), note: ""))
        store = nil

        let snapshot = try ledger.open().snapshot
        #expect(snapshot.holdings().total.text == "11.00000000000000000020000000000000000001")
        #expect(snapshot.holdings().missingRates.isEmpty)
        let summary = snapshot.summary(of: .allTime, scope: .all, settings: PeriodSettings())
        #expect(summary.adjustments.text == "11.00000000000000000020000000000000000001")
        #expect(summary.ending == summary.adjustments)
    }

    @Test func reportingCurrencyChangeLeavesOldRatesBehind() throws {
        let store = try newStore()
        let eur = try addAccount(store, "Pocket", "EUR")
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-01"), value: amount("1.25")))
        #expect(store.snapshot.rate(for: "EUR")?.text == "1.25")

        // The quote was USD per EUR. It must not be read as JPY per EUR.
        try store.apply(.setReportingCurrency("JPY"))
        #expect(store.snapshot.reportingCurrency == "JPY")
        #expect(store.snapshot.rates.isEmpty)
        #expect(store.snapshot.rate(for: "EUR") == nil)
        #expect(throws: LedgerError.missingRate("EUR")) {
            try store.apply(.setBalance(accountID: eur, target: amount("10"), day: day("2024-03-02"), note: ""))
        }

        // Back in USD the original quote is still there, and each currency keeps its own.
        try store.apply(.setReportingCurrency("USD"))
        #expect(store.snapshot.rates == [Rate(currency: "EUR", day: day("2024-03-01"), value: amount("1.25"))])
        try store.apply(.setReportingCurrency("JPY"))
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-01"), value: amount("160")))
        let id = try #require(try store.apply(.setBalance(
            accountID: eur, target: amount("10"), day: day("2024-03-02"), note: ""
        )))
        #expect(store.snapshot.entry(id)?.reportingAmount.text == "1600")
        #expect(throws: LedgerError.ledgerNotEmpty) {
            try store.apply(.setReportingCurrency("USD"))
        }
    }

    @Test func currencyLockOutlivesTheEntryThatSetIt() throws {
        let ledger = try TemporaryLedger()
        var store: LedgerStore? = try ledger.open()
        let first = try addAccount(try #require(store), "Envelope", "USD")
        let second = try addAccount(try #require(store), "Tin", "USD")
        let third = try addAccount(try #require(store), "Jar", "USD")
        let category = try addCategory(try #require(store), .expense, "Books")
        #expect(store?.snapshot.account(first)?.isCurrencyLocked == false)

        let draft = EntryDraft(
            kind: .expense, day: day("2024-03-02"), accountID: first, amount: amount("5"), categoryID: category
        )
        let deleted = try #require(try store?.apply(.recordEntry(draft)))
        #expect(store?.snapshot.account(first)?.isCurrencyLocked == true)
        #expect(store?.snapshot.account(first)?.revision == 2)
        try store?.apply(.deleteEntry(deleted))

        // Moving the only entry to another account locks that one and leaves this one locked.
        var onSecond = draft
        onSecond.accountID = second
        let moved = try #require(try store?.apply(.recordEntry(onSecond)))
        var onThird = onSecond
        onThird.accountID = third
        try store?.apply(.updateEntry(moved, onThird))
        store = nil

        let reopened = try ledger.open()
        #expect(reopened.snapshot.balance(of: first).isZero)
        #expect(reopened.snapshot.balance(of: second).isZero)
        for id in [first, second, third] {
            let account = try #require(reopened.snapshot.account(id))
            #expect(account.isCurrencyLocked)
            #expect(throws: LedgerError.currencyLocked) {
                try reopened.apply(.updateAccount(id, AccountDraft(name: account.name, currency: "GBP", icon: "bag", color: "red")))
            }
            // Everything else about the account can still change.
            try reopened.apply(.updateAccount(id, AccountDraft(name: account.name + " 2", currency: "USD", icon: "bag", color: "red")))
        }
    }

    /// SQLite takes the two stores' writes in turn. Each must work from the balance the file
    /// holds at that moment, not from what it read when it opened.
    @Test func secondStoreOnTheSameFileSeesCommittedWrites() throws {
        let ledger = try TemporaryLedger()
        let first = try ledger.open()
        let account = try addAccount(first, "Envelope", "USD")
        let second = try ledger.open()

        try first.apply(.setBalance(accountID: account, target: amount("100"), day: day("2024-03-02"), note: ""))
        #expect(throws: LedgerError.nothingToAdjust) {
            try second.apply(.setBalance(accountID: account, target: amount("100"), day: day("2024-03-02"), note: ""))
        }
        try second.apply(.setBalance(accountID: account, target: amount("130"), day: day("2024-03-02"), note: ""))
        #expect(second.snapshot.balance(of: account).text == "130")
        #expect(second.snapshot.entries.map(\.postings[0].amount.text) == ["30", "100"])
        #expect(second.snapshot.entries.map(\.sequence) == [1, 0])

        // The first store catches up on its next command.
        try first.apply(.setBalance(accountID: account, target: amount("130.5"), day: day("2024-03-02"), note: ""))
        #expect(first.snapshot.balance(of: account).text == "130.5")
        #expect(first.snapshot.changeSequence == (try first.changeSequence()))

        // A reset by one starts a new ledger. The other takes no command, not even one that
        // names no record, until its caller has refreshed and seen it.
        try second.apply(.deleteAllData)
        #expect(throws: LedgerError.ledgerReplaced) {
            try first.apply(.setBalance(accountID: account, target: amount("1"), day: day("2024-03-02"), note: ""))
        }
        #expect(throws: LedgerError.ledgerReplaced) { try addAccount(first, "Envelope", "USD") }
        #expect(first.snapshot.account(account) != nil)
        try first.refresh()
        #expect(first.snapshot.accounts.isEmpty)
        #expect(throws: LedgerError.unknownAccount) {
            try first.apply(.setBalance(accountID: account, target: amount("1"), day: day("2024-03-02"), note: ""))
        }
        let again = try addAccount(first, "Envelope", "USD")
        #expect(first.snapshot.accounts.map(\.id) == [again])
        #expect(first.snapshot.ledgerID == (try ledger.open().snapshot.ledgerID))
    }

    @Test func staleQuoteCannotChangeItsReportingCurrency() throws {
        let ledger = try TemporaryLedger()
        let writer = try ledger.open()
        let account = try addAccount(writer, "Coin purse", "EUR")
        let stale = try ledger.open()
        let date = day("2024-03-02")
        let quote = LedgerCommand.setRate(currency: "EUR", day: date, value: amount("1.10"))
        try writer.apply(.setReportingCurrency("JPY"))
        try writer.apply(.setRate(currency: "EUR", day: date, value: Amount(160)))
        let before = try writer.changeSequence()
        #expect(throws: LedgerError.currencyChanged) { try stale.apply(quote) }
        #expect(throws: LedgerError.currencyChanged) {
            try stale.apply(.setBalance(accountID: account, target: Amount(10), day: date, note: ""))
        }
        #expect(stale.snapshot.reportingCurrency == "USD")
        #expect(try writer.changeSequence() == before)
        try stale.refresh()
        #expect(stale.snapshot.reportingCurrency == "JPY")
        #expect(stale.snapshot.rate(for: "EUR") == Amount(160))
        try stale.apply(.setRate(currency: "EUR", day: date, value: Amount(165)))
        #expect(try ledger.open().snapshot.rate(for: "EUR") == Amount(165))
    }

    /// A rate editor opens for the euro under USD, with no quote, and 1.10 is typed. Another
    /// connection makes JPY the default currency, and an unrelated command brings the
    /// editor's store up to date. Neither currency has a quote for the euro, so nothing
    /// looked changed, and Save stored 1.10 yen for a euro.
    @Test func rateTypedUnderOneDefaultCurrencyIsNotSavedUnderAnother() throws {
        let ledger = try TemporaryLedger()
        let writer = try ledger.open()
        _ = try addAccount(writer, "Pocket", "EUR")
        let editor = try ledger.open()
        let date = day("2024-03-02")
        // What the rate form holds from the moment it opens.
        let seen = editor.snapshot.quote(for: "EUR", on: date)
        let target = editor.snapshot.reportingCurrency
        #expect(seen == nil)
        #expect(target == "USD")
        let typed = LedgerCommand.setRate(
            currency: "EUR", day: date, value: amount("1.10"), replacing: .quote(seen, in: target)
        )

        try writer.apply(.setReportingCurrency("JPY"))
        _ = try addCategory(editor, .expense, "Books")
        #expect(editor.snapshot.reportingCurrency == "JPY")
        #expect(editor.snapshot.quote(for: "EUR", on: date) == nil)
        let before = try writer.changeSequence()
        #expect(throws: LedgerError.currencyChanged) { try editor.apply(typed) }
        #expect(try writer.changeSequence() == before)
        #expect(try ledger.open().snapshot.rate(for: "EUR", on: date) == nil)

        // A store that has not read the change refuses the same command.
        let unread = try ledger.open()
        try writer.apply(.setReportingCurrency("CHF"))
        #expect(throws: LedgerError.currencyChanged) {
            try unread.apply(.setRate(currency: "EUR", day: date, value: Amount(160), replacing: .quote(nil, in: "JPY")))
        }
        // Entered under the currency the ledger has now, the rate is saved in it.
        try editor.refresh()
        try editor.apply(.setRate(currency: "EUR", day: date, value: amount("0.95"), replacing: .quote(nil, in: "CHF")))
        let saved = try ledger.open().snapshot
        #expect(saved.reportingCurrency == "CHF")
        #expect(saved.rate(for: "EUR", on: date) == amount("0.95"))
    }

    /// Settings opens on USD while the ledger has no movements. Another connection makes
    /// the default currency JPY, and the first editor saves the USD it opened with. That
    /// put USD back, with nobody having seen the JPY.
    @Test func staleDefaultCurrencyIsNotPutBack() throws {
        let ledger = try TemporaryLedger()
        let editor = try ledger.open()
        // What the currency field holds from the moment it opens.
        let opened = editor.snapshot.reportingCurrency
        #expect(opened == "USD")
        let writer = try ledger.open()
        try writer.apply(.setReportingCurrency("JPY"))
        let saved = try writer.changeSequence()

        // Named, or taken from what the store last published, the replaced currency is USD.
        #expect(throws: LedgerError.reportingCurrencyChanged) {
            try editor.apply(.setReportingCurrency("USD", replacing: opened))
        }
        #expect(throws: LedgerError.reportingCurrencyChanged) { try editor.apply(.setReportingCurrency("USD")) }
        #expect(throws: LedgerError.reportingCurrencyChanged) { try editor.apply(.setReportingCurrency("EUR")) }
        // A command about something else brings the store up to date. The field the save
        // comes from still shows USD, and is still refused.
        _ = try addCategory(editor, .expense, "Books")
        #expect(editor.snapshot.reportingCurrency == "JPY")
        #expect(throws: LedgerError.reportingCurrencyChanged) {
            try editor.apply(.setReportingCurrency("USD", replacing: opened))
        }
        #expect(try writer.changeSequence() == saved + 1)
        #expect(try ledger.open().snapshot.reportingCurrency == "JPY")
        #expect(try ledger.open().preferences(changedAfter: 0).map(\.value) == ["JPY"])

        // A code that is no currency is refused as that, whatever it would replace.
        #expect(throws: LedgerError.invalidCurrency("usd")) {
            try editor.apply(.setReportingCurrency("usd", replacing: opened))
        }
        // The field as it is now, showing JPY, can be changed.
        try editor.apply(.setReportingCurrency("EUR", replacing: "JPY"))
        #expect(try ledger.open().snapshot.reportingCurrency == "EUR")
        // And one that repeats the currency it opened on is accepted and leaves its marker.
        let marker = try editor.preferences(changedAfter: 0)
        try editor.apply(.setReportingCurrency("EUR", replacing: "EUR"))
        #expect(try editor.preferences(changedAfter: 0) == marker)

        // With movements in the ledger a stale field is told that it is stale first.
        let account = try addAccount(writer, "Wallet", "EUR")
        try writer.apply(.setBalance(accountID: account, target: Amount(5), day: day("2024-03-02"), note: ""))
        #expect(throws: LedgerError.reportingCurrencyChanged) {
            try writer.apply(.setReportingCurrency("USD", replacing: "JPY"))
        }
        #expect(throws: LedgerError.ledgerNotEmpty) {
            try writer.apply(.setReportingCurrency("USD", replacing: "EUR"))
        }
    }

    /// Two connections on one file. A rate editor opens on 1.25 USD per EUR, the other
    /// connection saves 2, and the editor then saves the 1.25 it opened with. That replaced
    /// the 2 unseen, and the holdings went from 22 USD back to 17.50.
    @Test func staleRateDoesNotPutBackAnEarlierQuote() throws {
        let ledger = try TemporaryLedger()
        let writer = try ledger.open()
        let pocket = try addAccount(writer, "Pocket", "EUR")
        let envelope = try addAccount(writer, "Envelope", "USD")
        _ = try addAccount(writer, "Purse", "GBP")
        let date = day("2024-03-02")
        func quote(_ value: String, on day: LedgerDay = date, replacing: ReplacedQuote = .published) -> LedgerCommand {
            .setRate(currency: "EUR", day: day, value: amount(value), replacing: replacing)
        }
        try writer.apply(quote("1.25"))
        try writer.apply(.setBalance(accountID: pocket, target: amount("6"), day: date, note: ""))
        try writer.apply(.setBalance(accountID: envelope, target: amount("10"), day: date, note: ""))
        func holdings() throws -> String {
            try ledger.open().snapshot.holdings(on: date).total.text
        }
        #expect(try holdings() == "17.5")

        let stale = try ledger.open()
        // What a rate editor holds from the moment it opens.
        let opened = stale.snapshot.quote(for: "EUR", on: date)
        #expect(opened == Rate(currency: "EUR", day: date, value: amount("1.25")))
        try writer.apply(quote("2"))
        #expect(try holdings() == "22")
        let saved = try writer.changeSequence()

        // The stale store has not read the file since, so the quote it last published is the
        // one the rate was entered over, named or not. Another value fares no better.
        #expect(throws: LedgerError.rateChanged) { try stale.apply(quote("1.25")) }
        #expect(throws: LedgerError.rateChanged) { try stale.apply(quote("1.25", replacing: .quote(opened, in: "USD"))) }
        #expect(throws: LedgerError.rateChanged) { try stale.apply(quote("1.3", replacing: .quote(opened, in: "USD"))) }
        #expect(try writer.changeSequence() == saved)
        #expect(try holdings() == "22")

        // A command that has nothing to do with rates brings the store up to date. The
        // editor is still open on the first quote, and its rate is still refused.
        _ = try addCategory(stale, .expense, "Food")
        #expect(stale.snapshot.rate(for: "EUR", on: date)?.text == "2")
        #expect(throws: LedgerError.rateChanged) { try stale.apply(quote("1.25", replacing: .quote(opened, in: "USD"))) }
        #expect(try holdings() == "22")

        // A rate entered over the quote as it is now is saved.
        try stale.apply(quote("2.1", replacing: .quote(stale.snapshot.quote(for: "EUR", on: date), in: "USD")))
        #expect(try holdings() == "22.6")

        // A later day has no quote of its own. The one in effect there is the same one, so
        // a rate for that day is entered over it, and the first such rate counts as well.
        let later = day("2024-03-05")
        #expect(throws: LedgerError.rateChanged) { try writer.apply(quote("2.2", on: later)) }
        try writer.refresh()
        try writer.apply(quote("2.2", on: later))
        #expect(throws: LedgerError.rateChanged) { try stale.apply(quote("2.3", on: later)) }
        #expect(try ledger.open().snapshot.rates.filter { $0.currency == "EUR" }.map(\.value.text) == ["2.1", "2.2"])
        // It leaves the day before it alone: the rate there is still entered over 2.1.
        try stale.apply(quote("2.15", replacing: .quote(Rate(currency: "EUR", day: date, value: amount("2.1")), in: "USD")))

        // An editor that opened on no rate at all is refused once there is one.
        try stale.refresh()
        let pound: (String, ReplacedQuote) -> LedgerCommand = {
            .setRate(currency: "GBP", day: date, value: amount($0), replacing: $1)
        }
        #expect(stale.snapshot.quote(for: "GBP", on: date) == nil)
        try writer.apply(pound("1.5", .published))
        #expect(throws: LedgerError.rateChanged) { try stale.apply(pound("1.4", .quote(nil, in: "USD"))) }
        #expect(throws: LedgerError.rateChanged) { try stale.apply(pound("1.4", .published)) }
        #expect(try ledger.open().snapshot.rate(for: "GBP", on: date)?.text == "1.5")
    }

    /// Two connections on one file. The first opens a 5 USD expense for editing, the second
    /// makes it 18 USD, and the first then saves a note. The draft still carried the 5 and
    /// silently put it back.
    @Test func staleEditDoesNotPutBackAnEarlierAmount() throws {
        let ledger = try TemporaryLedger()
        let first = try ledger.open()
        let account = try addAccount(first, "Wallet", "USD")
        let category = try addCategory(first, .expense, "Books")
        let original = EntryDraft(
            kind: .expense, day: day("2024-03-02"), accountID: account, amount: amount("5"), categoryID: category
        )
        let id = try #require(try first.apply(.recordEntry(original)))
        // What an editor holds from the moment it opens.
        let opened = try #require(first.snapshot.entry(id)).revision

        let second = try ledger.open()
        var raised = original
        raised.amount = amount("18")
        try second.apply(.updateEntry(id, raised, revision: opened))
        let saved = try second.changeSequence()

        var noted = original
        noted.note = "paperback"
        // The first store has not read the file since, so the revision it last published is
        // the one the draft was made from, named or not.
        #expect(throws: LedgerError.entryChanged) { try first.apply(.updateEntry(id, noted)) }
        #expect(throws: LedgerError.entryChanged) { try first.apply(.updateEntry(id, noted, revision: opened)) }
        #expect(try second.changeSequence() == saved)

        // A command that has nothing to do with the entry brings the store up to date. The
        // editor is still open on the first revision, and its draft is still refused.
        _ = try addCategory(first, .expense, "Food")
        #expect(first.snapshot.entry(id)?.postings[0].amount.text == "-18")
        #expect(throws: LedgerError.entryChanged) { try first.apply(.updateEntry(id, noted, revision: opened)) }
        #expect(try second.changeSequence() == saved + 1)
        let kept = try #require(try ledger.open().snapshot.entry(id))
        #expect(kept.postings[0].amount.text == "-18")
        #expect(kept.reportingAmount.text == "-18")
        #expect(kept.note == "")
        #expect(kept.revision == opened + 1)

        // A draft made from the entry as it is now is saved.
        var renoted = raised
        renoted.note = "paperback"
        try first.apply(.updateEntry(id, renoted, revision: kept.revision))
        #expect(first.snapshot.entry(id)?.postings[0].amount.text == "-18")
        #expect(first.snapshot.entry(id)?.note == "paperback")
        #expect(first.snapshot.entry(id)?.revision == opened + 2)
        // A revision the entry never had is no better than a stale one.
        #expect(throws: LedgerError.entryChanged) { try first.apply(.updateEntry(id, noted, revision: opened + 9)) }
    }

    /// Another writer resets the ledger and fills it again. The copy is taken from the file,
    /// so the stale store used to hand over a ledger its screens had never shown.
    @Test func exportOfAReplacedLedgerIsRefusedAndRemoved() throws {
        let ledger = try TemporaryLedger()
        let shown = try ledger.open()
        _ = try addAccount(shown, "Original", "USD")
        let copy = ledger.folder.appendingPathComponent("copy.sqlite").path

        let other = try ledger.open()
        try other.apply(.deleteAllData)
        _ = try addAccount(other, "Replacement", "USD")
        #expect(try !shown.isCurrent())
        #expect(throws: LedgerError.ledgerReplaced) { try shown.exportCopy(to: copy) }
        #expect(!FileManager.default.fileExists(atPath: copy))
        #expect(shown.snapshot.accounts.map(\.name) == ["Original"])

        // Once its caller has seen the new ledger, the store exports it.
        try shown.refresh()
        #expect(try shown.isCurrent())
        try shown.exportCopy(to: copy)
        let exported = try LedgerStore(path: copy).snapshot
        #expect(exported.ledgerID == shown.snapshot.ledgerID)
        #expect(exported.accounts.map(\.name) == ["Replacement"])

        // A later command by the other writer keeps the ledger, so the export goes through.
        // The store is behind until it reads the file again.
        _ = try addAccount(other, "Spare", "USD")
        #expect(try !shown.isCurrent())
        let later = ledger.folder.appendingPathComponent("later.sqlite").path
        try shown.exportCopy(to: later)
        #expect(try LedgerStore(path: later).snapshot.accounts.map(\.name) == ["Replacement", "Spare"])
    }

    @Test func staleAmountsCannotFollowAnAccountToAnotherCurrency() throws {
        let ledger = try TemporaryLedger()
        let writer = try ledger.open()
        let changed = try addAccount(writer, "Jar", "USD")
        let other = try addAccount(writer, "Envelope", "USD")
        let category = try addCategory(writer, .expense, "Books")
        let date = day("2024-03-02")
        let original = EntryDraft(kind: .expense, day: date, accountID: other, amount: Amount(5), categoryID: category)
        let entry = try #require(try writer.apply(.recordEntry(original)))
        let stale = try ledger.open()
        var moved = original
        moved.accountID = changed
        let transfer = EntryDraft(
            kind: .transfer, day: date, accountID: other, amount: Amount(5),
            counterAccountID: changed, counterAmount: Amount(5)
        )
        var reverse = transfer
        reverse.accountID = changed
        reverse.counterAccountID = other
        try writer.apply(.updateAccount(changed, AccountDraft(name: "Jar", currency: "JPY", icon: "bag", color: "red")))
        try writer.apply(.setRate(currency: "JPY", day: date, value: amount("0.007")))
        let before = try writer.changeSequence()
        let commands: [LedgerCommand] = [
            .recordEntry(moved), .updateEntry(entry, moved), .recordEntry(transfer),
            .recordEntry(reverse), .updateEntry(entry, transfer),
            .setBalance(accountID: changed, target: Amount(5), day: date, note: ""),
        ]
        for command in commands {
            #expect(throws: LedgerError.currencyChanged) { try stale.apply(command) }
        }
        #expect(try writer.changeSequence() == before)
        let reopened = try ledger.open().snapshot
        #expect(reopened.entries.count == 1)
        #expect(reopened.entry(entry)?.accountID == other)
        #expect(reopened.account(changed)?.isCurrencyLocked == false)

        // An independent draft on the unchanged account is safe and picks up the new state.
        try stale.apply(.recordEntry(original))
        #expect(stale.snapshot.balance(of: other) == Amount(-10))
        #expect(stale.snapshot.account(changed)?.currency == "JPY")
    }

    /// The balance that is typed has the input limit. The difference the ledger works out
    /// from it can be one digit longer, and was refused as if it had been typed.
    @Test func balanceLimitAppliesToTheTypedBalance() throws {
        let ledger = try TemporaryLedger()
        var store: LedgerStore? = try ledger.open()
        let account = try addAccount(try #require(store), "Envelope", "USD")
        let most = "999999999999999"
        try store?.apply(.setBalance(accountID: account, target: amount("-" + most), day: day("2024-03-01"), note: ""))
        let id = try #require(try store?.apply(.setBalance(
            accountID: account, target: amount(most), day: day("2024-03-02"), note: ""
        )))
        #expect(store?.snapshot.entry(id)?.postings[0].amount.text == "1999999999999998")
        #expect(store?.snapshot.balance(of: account).text == most)
        #expect(throws: LedgerError.amountOutOfBounds) {
            try store?.apply(.setBalance(accountID: account, target: amount("1000000000000000"), day: day("2024-03-02"), note: ""))
        }
        #expect(throws: LedgerError.amountOutOfBounds) {
            try store?.apply(.setBalance(accountID: account, target: amount("0.00000000000000000001"), day: day("2024-03-02"), note: ""))
        }

        // The long adjustment loads again and can still have its day and note changed.
        store = nil
        let reopened = try ledger.open()
        let entry = try #require(reopened.snapshot.entry(id))
        try reopened.apply(.updateEntry(id, EntryDraft(
            kind: .adjustment, day: day("2024-03-03"), accountID: account, amount: entry.postings[0].amount,
            note: "counted again"
        )))
        #expect(reopened.snapshot.entry(id)?.note == "counted again")
        #expect(reopened.snapshot.balance(of: account).text == most)
        // An amount that is typed keeps its limit.
        let category = try addCategory(reopened, .expense, "Books")
        #expect(throws: LedgerError.amountOutOfBounds) {
            try reopened.apply(.recordEntry(EntryDraft(
                kind: .expense, day: day("2024-03-03"), accountID: account, amount: amount("1999999999999998"),
                categoryID: category
            )))
        }
    }

    /// The form keeps an adjustment's amount fixed, and the store used to take whatever a
    /// command said: an edit turned a correction of +9 into −7.
    @Test func balanceAdjustmentKeepsItsAccountAndAmount() throws {
        let ledger = try TemporaryLedger()
        let store = try ledger.open()
        let account = try addAccount(store, "Envelope", "USD")
        let other = try addAccount(store, "Tin", "USD")
        let books = try addCategory(store, .expense, "Books")
        let pay = try addCategory(store, .income, "Pay")
        let id = try #require(try store.apply(.setBalance(
            accountID: account, target: amount("9"), day: day("2024-03-02"), note: ""
        )))
        let posted = [Posting(accountID: account, amount: amount("9"))]
        let before = try store.changeSequence()
        func edit(_ change: (inout EntryDraft) -> Void) -> EntryDraft {
            var draft = EntryDraft(kind: .adjustment, day: day("2024-03-02"), accountID: account, amount: amount("9"))
            change(&draft)
            return draft
        }

        let refused = [
            edit { $0.amount = amount("-7") },
            edit { $0.amount = amount("9.01") },
            edit { $0.accountID = other },
            edit { $0.kind = .income; $0.categoryID = pay },
            edit { $0.kind = .expense; $0.categoryID = books },
            edit { $0.kind = .transfer; $0.counterAccountID = other },
        ]
        for draft in refused {
            #expect(throws: LedgerError.adjustmentIsFixed) { try store.apply(.updateEntry(id, draft)) }
        }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.entry(id)?.postings == posted)
        #expect(store.snapshot.entry(id)?.revision == 1)
        #expect(store.snapshot.balance(of: account).text == "9")

        // No other entry turns into an adjustment, and none is recorded with a typed amount.
        let expense = try #require(try store.apply(.recordEntry(EntryDraft(
            kind: .expense, day: day("2024-03-02"), accountID: account, amount: amount("2"), categoryID: books
        ))))
        #expect(throws: LedgerError.adjustmentIsFixed) {
            try store.apply(.updateEntry(expense, EntryDraft(
                kind: .adjustment, day: day("2024-03-02"), accountID: account, amount: amount("-2")
            )))
        }
        #expect(throws: LedgerError.adjustmentIsFixed) {
            try store.apply(.recordEntry(edit { $0.amount = amount("5") }))
        }
        #expect(store.snapshot.entry(expense)?.kind == .expense)
        #expect(store.snapshot.entries.count == 2)

        // Its day and note still change, and a command cannot relabel where it came from.
        try store.apply(.updateEntry(id, edit {
            $0.day = day("2024-03-01")
            $0.note = "counted twice"
            $0.origin = .snapshot
        }))
        let entry = try #require(try ledger.open().snapshot.entry(id))
        #expect(entry.day == day("2024-03-01"))
        #expect(entry.note == "counted twice")
        #expect(entry.postings == posted)
        #expect(entry.origin == .manual)
        #expect(entry.revision == 2)
        #expect(store.snapshot.balance(of: account).text == "7")
    }

    /// A holding is valued with the quote in effect on its day. The first quote of all used
    /// to stand in when there was none yet, also one dated in the future.
    @Test func quoteDatedLaterDoesNotValueEarlierHoldings() throws {
        let store = try newStore()
        let pocket = try addAccount(store, "Pocket", "EUR")
        let pay = try addCategory(store, .income, "Pay")
        try store.apply(.setRate(currency: "EUR", day: day("2099-03-02"), value: amount("1.2")))

        // An entry dated before every quote is still booked, at the earliest one.
        let id = try #require(try store.apply(.recordEntry(EntryDraft(
            kind: .income, day: day("2024-03-02"), accountID: pocket, amount: amount("10"), categoryID: pay
        ))))
        #expect(store.snapshot.entry(id)?.reportingAmount.text == "12")
        #expect(store.snapshot.bookingRate(for: "EUR", on: day("2024-03-02"))?.text == "1.2")

        // What the account holds before that day has no rate, and says so.
        #expect(store.snapshot.rate(for: "EUR", on: day("2024-03-02")) == nil)
        #expect(store.snapshot.rate(for: "EUR", on: day("2099-03-01")) == nil)
        #expect(store.snapshot.holdings(on: day("2024-03-02")).missingRates == ["EUR"])
        #expect(store.snapshot.holdings(on: day("2024-03-02")).total.isZero)
        #expect(store.snapshot.holdings(on: day("2099-03-02")).missingRates.isEmpty)
        #expect(store.snapshot.holdings(on: day("2099-03-02")).total.text == "12")
        #expect(store.snapshot.upcomingRate(for: "EUR", after: day("2024-03-02"))?.day == day("2099-03-02"))
        #expect(store.snapshot.upcomingRate(for: "EUR", after: day("2099-03-02")) == nil)

        // A rate for the day itself values the holding, and the later quote stays for later.
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-02"), value: amount("1.25")))
        #expect(store.snapshot.holdings(on: day("2024-03-02")).total.text == "12.5")
        #expect(store.snapshot.holdings(on: day("2099-03-02")).total.text == "12")
        #expect(store.snapshot.foreignCurrencies == ["EUR"])
    }

    /// Reports roll a subcategory up one level. A batch that nested deeper, or made a
    /// category its own parent, was saved, and its entries then counted toward no category.
    @Test func importedSubcategoryNeedsATopLevelParent() throws {
        let store = try newStore()
        let before = try store.changeSequence()
        let account = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        func category(_ name: String, _ position: Int, parent: UUID? = nil, id: UUID = UUID()) -> LedgerCore.Category {
            LedgerCore.Category(
                id: id, kind: .expense, parentID: parent, name: name, icon: "book", color: "blue", position: position
            )
        }
        func batch(_ categories: [LedgerCore.Category]) -> ImportBatch {
            ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
                accounts: [account], categories: categories, entries: [],
                openings: [ImportedOpening(id: UUID(), accountID: account.id, amount: .zero)],
                reportingOpening: nil, rates: [], rows: [], closings: []
            )
        }
        let books = category("Books", 0)
        let print = category("Print", 1, parent: books.id)
        let pocket = category("Pocket", 2, parent: print.id)
        let ownID = UUID()
        let (oneID, twoID) = (UUID(), UUID())
        let nested: [[LedgerCore.Category]] = [
            [books, print, pocket],
            [pocket, print, books],
            [category("Loop", 0, parent: ownID, id: ownID)],
            [category("One", 0, parent: twoID, id: oneID), category("Two", 1, parent: oneID, id: twoID)],
        ]
        let refusal = LedgerError.invalidImport("A subcategory sits under another subcategory.")
        for categories in nested {
            #expect(throws: refusal) { try batch(categories).validate() }
            #expect(throws: refusal) { try store.apply(.importBatch(batch(categories))) }
        }
        #expect(throws: LedgerError.invalidImport("A subcategory has no parent of its kind.")) {
            try batch([category("Orphan", 0, parent: UUID())]).validate()
        }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.acceptsImport)
        #expect(store.snapshot.categories.isEmpty)

        // Two levels still go in.
        try store.apply(.importBatch(batch([books, print])))
        #expect(store.snapshot.categories.map(\.name) == ["Books", "Print"])
        #expect(store.snapshot.rootCategory(of: print.id)?.id == books.id)
    }

    /// Recharge, Withdraw, and Transfer were closed to an archived account. Balance was not,
    /// and its adjustment changed a balance that the total leaves out.
    @Test func archivedAccountTakesNoNewPostings() throws {
        let store = try newStore()
        let open = try addAccount(store, "Envelope", "USD")
        let closed = try addAccount(store, "Old tin", "USD")
        let category = try addCategory(store, .expense, "Books")
        let expense = EntryDraft(
            kind: .expense, day: day("2024-03-01"), accountID: closed, amount: amount("5"), categoryID: category
        )
        let old = try #require(try store.apply(.recordEntry(expense)))
        let transfer = EntryDraft(
            kind: .transfer, day: day("2024-03-01"), accountID: closed, amount: amount("2"), counterAccountID: open
        )
        let moved = try #require(try store.apply(.recordEntry(transfer)))
        try store.apply(.setAccountArchived(closed, true))
        let before = try store.changeSequence()

        #expect(throws: LedgerError.accountArchived) {
            try store.apply(.setBalance(accountID: closed, target: amount("100"), day: day("2024-03-02"), note: ""))
        }
        // The same answer when the balance already matches: nothing is posted either way.
        #expect(throws: LedgerError.accountArchived) {
            try store.apply(.setBalance(accountID: closed, target: amount("-7"), day: day("2024-03-02"), note: ""))
        }
        #expect(throws: LedgerError.accountArchived) { try store.apply(.recordEntry(expense)) }
        #expect(throws: LedgerError.accountArchived) { try store.apply(.recordEntry(transfer)) }
        var incoming = transfer
        (incoming.accountID, incoming.counterAccountID) = (open, closed)
        #expect(throws: LedgerError.accountArchived) { try store.apply(.recordEntry(incoming)) }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.balance(of: closed).text == "-7")

        // Its history stays editable: amount, note, day, and the direction of a transfer.
        var edited = expense
        edited.amount = amount("6")
        edited.note = "second hand"
        edited.day = day("2024-02-28")
        try store.apply(.updateEntry(old, edited))
        try store.apply(.updateEntry(moved, incoming))
        #expect(store.snapshot.balance(of: closed).text == "-4")
        // An entry can leave the account, and then it cannot come back.
        edited.accountID = open
        try store.apply(.updateEntry(old, edited))
        edited.accountID = closed
        #expect(throws: LedgerError.accountArchived) { try store.apply(.updateEntry(old, edited)) }

        // Restored, the account takes entries again.
        try store.apply(.setAccountArchived(closed, false))
        try store.apply(.setBalance(accountID: closed, target: amount("100"), day: day("2024-03-02"), note: ""))
        #expect(store.snapshot.balance(of: closed).text == "100")
    }

    /// The change sequence counted a currency change and no record kept it, so after the next
    /// command nothing showed that the currency had changed.
    @Test func reportingCurrencyChangeKeepsItsOwnMarker() throws {
        let ledger = try TemporaryLedger()
        var store: LedgerStore? = try ledger.open()
        #expect(try store?.preferences(changedAfter: 0) == [])
        #expect(try store?.preferences(changedAfter: -1) == [
            PreferenceChange(key: "reporting_currency", value: "USD", revision: 1, changeSequence: 0),
        ])

        _ = try addAccount(try #require(store), "Envelope", "USD")
        try store?.apply(.setReportingCurrency("JPY"))
        _ = try addAccount(try #require(store), "Tin", "EUR")
        // Saving the same currency again is a command and not a change.
        try store?.apply(.setReportingCurrency("JPY"))
        store = nil

        let reopened = try ledger.open()
        let changed = PreferenceChange(key: "reporting_currency", value: "JPY", revision: 2, changeSequence: 2)
        #expect(try reopened.changeSequence() == 4)
        #expect(try reopened.preferences(changedAfter: 1) == [changed])
        #expect(try reopened.preferences(changedAfter: 2) == [])

        // A reset starts the new ledger's count again, with the currency as its first state.
        try reopened.apply(.deleteAllData)
        #expect(try reopened.preferences(changedAfter: -1) == [
            PreferenceChange(key: "reporting_currency", value: "JPY", revision: 1, changeSequence: 0),
        ])

        // An import that sets the currency marks it under the import's change.
        let account = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        func batch(_ currency: String) -> ImportBatch {
            ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: currency,
                accounts: [account], categories: [], entries: [],
                openings: [ImportedOpening(id: UUID(), accountID: account.id, amount: .zero)],
                reportingOpening: nil, rates: [], rows: [], closings: []
            )
        }
        try reopened.apply(.importBatch(batch("USD")))
        #expect(try ledger.open().preferences(changedAfter: 0) == [
            PreferenceChange(key: "reporting_currency", value: "USD", revision: 2, changeSequence: 1),
        ])
        // One that confirms the currency already set changes nothing about it.
        try reopened.apply(.deleteAllData)
        try reopened.apply(.importBatch(batch("USD")))
        #expect(try reopened.preferences(changedAfter: 0) == [])
    }

    /// Text went to SQLite and came back as a C string, which ends at the first NUL. A note of
    /// `start`, NUL, `end` came back as `start`.
    @Test func textKeepsAnEmbeddedNul() throws {
        let ledger = try TemporaryLedger()
        var store: LedgerStore? = try ledger.open()
        let name = "Tin\u{0}box"
        let note = "start\u{0}end \u{0}"
        let account = try #require(try store?.apply(.createAccount(
            AccountDraft(name: name, currency: "USD", icon: "bag", color: "red")
        )))
        let category = try addCategory(try #require(store), .expense, "Books\u{0}")
        let id = try #require(try store?.apply(.recordEntry(EntryDraft(
            kind: .expense, day: day("2024-03-02"), accountID: account, amount: amount("5"),
            categoryID: category, note: note
        ))))
        #expect(store?.snapshot.entry(id)?.note == note)
        store = nil

        let snapshot = try ledger.open().snapshot
        #expect(snapshot.account(account)?.name == name)
        #expect(snapshot.category(category)?.name == "Books\u{0}")
        #expect(snapshot.entry(id)?.note == note)
        #expect(snapshot.entry(id)?.note.utf8.count == 11)
        #expect(snapshot.entry(id)?.tags == "")
        #expect(snapshot.dayGroups(in: .allTime, scope: .all, settings: PeriodSettings(), matching: "END").count == 1)
    }

    /// The first read ran its queries one by one, so a commit by another connection could
    /// land between the postings and the entries, and the snapshot then mixed two states.
    @Test func openingReadsOneCommittedState() throws {
        let ledger = try TemporaryLedger()
        let path = ledger.path
        let setup = try ledger.open()
        let account = try addAccount(setup, "Envelope", "USD")
        let category = try addCategory(setup, .expense, "Books")
        @Sendable func draft(_ text: String) -> EntryDraft {
            EntryDraft(kind: .expense, day: day("2024-03-02"), accountID: account, amount: amount(text), categoryID: category)
        }
        var ids: [UUID] = []
        for _ in 0..<60 {
            ids.append(try #require(try setup.apply(.recordEntry(draft("1")))))
        }

        // One thread keeps changing every expense: its posting and its reporting amount move
        // together in one command. The other keeps opening the file.
        let failure = FirstFailure()
        let writer = Thread { [ids] in
            do {
                let store = try LedgerStore(path: path, defaultCurrency: "USD")
                for round in 2..<8 {
                    for id in ids {
                        try store.apply(.updateEntry(id, draft("\(round)")))
                    }
                }
            } catch {
                failure.record("writer: \(error)")
            }
            failure.finish()
        }
        writer.start()

        var opened = 0
        while !failure.isFinished {
            let snapshot = try LedgerStore(path: path, defaultCurrency: "USD").snapshot
            opened += 1
            for entry in snapshot.entries where entry.postings[0].amount != entry.reportingAmount {
                failure.record("posting \(entry.postings[0].amount) beside reporting amount \(entry.reportingAmount)")
            }
            if snapshot.balance(of: account) != snapshot.summary(of: .allTime, scope: .all, settings: PeriodSettings()).ending {
                failure.record("the account balance and the recorded balance differ")
            }
        }
        #expect(failure.message == nil)
        #expect(opened > 0)
        #expect(try ledger.open().snapshot.balance(of: account).text == "-420")
    }

    @Test func rejectedImportLeavesTheLedgerAsItWas() throws {
        let ledger = try TemporaryLedger()
        let store = try ledger.open()
        let before = try store.changeSequence()
        let account = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        func batch(entries: [Entry], accounts: [Account]? = nil) -> ImportBatch {
            ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
                accounts: accounts ?? [account], categories: [], entries: entries,
                openings: [ImportedOpening(id: UUID(), accountID: account.id, amount: .zero)],
                reportingOpening: nil, rates: [], rows: [], closings: []
            )
        }
        func adjustment(_ sequence: Int, postings: [Posting]) -> Entry {
            Entry(
                id: UUID(), day: day("2024-03-01"), sequence: sequence, kind: .adjustment, postings: postings,
                reportingAmount: amount("1"), origin: .snapshot
            )
        }
        let posting = Posting(accountID: account.id, amount: amount("1"))

        // An entry with no postings could be saved by version 1 and then never loaded again.
        #expect(throws: LedgerError.invalidImport("An entry has the wrong number of postings.")) {
            try store.apply(.importBatch(batch(entries: [adjustment(0, postings: [])])))
        }
        // An empty batch would only leave a receipt behind.
        #expect(throws: LedgerError.invalidImport("The file has no accounts or transactions.")) {
            try store.apply(.importBatch(batch(entries: [], accounts: [])))
        }
        // A public batch must observe the same star rules as an account command.
        var starred = account
        starred.isDefault = true
        var another = starred
        another.id = UUID()
        #expect(throws: LedgerError.invalidImport("Only one active account can be the default.")) {
            try store.apply(.importBatch(batch(entries: [], accounts: [starred, another])))
        }
        starred.isArchived = true
        #expect(throws: LedgerError.invalidImport("Only one active account can be the default.")) {
            try store.apply(.importBatch(batch(entries: [], accounts: [starred])))
        }
        // A batch that passes the checks and then breaks a table rule rolls back whole.
        #expect(throws: SQLiteError.self) {
            try store.apply(.importBatch(batch(entries: [
                adjustment(0, postings: [posting]), adjustment(0, postings: [posting]),
            ])))
        }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.acceptsImport)
        #expect(store.snapshot.accounts.isEmpty)
        #expect(try ledger.open().snapshot.acceptsImport)

        // The ledger is still usable, and a sound batch goes in once.
        let good = batch(entries: [adjustment(0, postings: [posting])])
        try store.apply(.importBatch(good))
        #expect(store.snapshot.balance(of: account.id).text == "1")
        #expect(store.snapshot.account(account.id)?.isCurrencyLocked == true)
        #expect(store.snapshot.hasImportReceipt)
        #expect(throws: LedgerError.ledgerNotEmpty) {
            try store.apply(.importBatch(batch(entries: [])))
        }
    }

    /// A batch is a value with public fields, so the store checks what the planner promises.
    /// A 16-digit expense used to be committed, and then not even its note could be changed.
    @Test func importedAmountsKeepToTheInputBounds() throws {
        let store = try newStore()
        let before = try store.changeSequence()
        let tin = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        let jar = Account(id: UUID(), name: "Jar", currency: "USD", icon: "bag", color: "red", position: 1)
        let books = LedgerCore.Category(id: UUID(), kind: .expense, name: "Books", icon: "book", color: "blue", position: 0)
        let pay = LedgerCore.Category(id: UUID(), kind: .income, name: "Pay", icon: "book", color: "blue", position: 1)
        func batch(_ entries: [Entry]) -> ImportBatch {
            ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
                accounts: [tin, jar], categories: [books, pay], entries: entries,
                openings: [tin, jar].map { ImportedOpening(id: UUID(), accountID: $0.id, amount: .zero) },
                reportingOpening: nil, rates: [], rows: [], closings: []
            )
        }
        func entry(_ kind: EntryKind, _ amounts: [String], sequence: Int = 0) -> Entry {
            let accounts = [tin.id, jar.id]
            return Entry(
                id: UUID(), day: day("2024-03-01"), sequence: sequence, kind: kind,
                postings: amounts.enumerated().map { Posting(accountID: accounts[$0.offset], amount: amount($0.element)) },
                categoryID: kind == .expense ? books.id : kind == .income ? pay.id : nil,
                reportingAmount: kind == .expense || kind == .income ? amount(amounts[0]) : .zero,
                origin: kind == .adjustment ? .snapshot : nil
            )
        }
        let widest = String(repeating: "9", count: 15)
        let tooWide = "1" + String(repeating: "0", count: 15)
        let tooFine = "0." + String(repeating: "0", count: 19) + "1"
        let refused: [Entry] = [
            entry(.expense, ["-" + tooWide]), entry(.income, [tooWide]), entry(.expense, ["-" + tooFine]),
            entry(.transfer, ["-" + tooWide, "1"]), entry(.transfer, ["-1", tooWide]), entry(.transfer, ["-1", tooFine]),
        ]
        for entry in refused {
            #expect(throws: LedgerError.invalidImport("An entry has an amount with too many digits.")) {
                try store.apply(.importBatch(batch([entry])))
            }
        }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.acceptsImport)

        // The widest amounts the form takes go in. So do an adjustment and a value in the
        // default currency of any length: the ledger works those out, and nobody types them.
        let expense = entry(.expense, ["-" + widest], sequence: 0)
        var valued = entry(.income, [widest], sequence: 1)
        valued.reportingAmount = amount(tooWide + "0")
        let adjustment = entry(.adjustment, [tooWide], sequence: 2)
        let transfer = entry(.transfer, ["-" + widest, widest], sequence: 3)
        try store.apply(.importBatch(batch([expense, valued, adjustment, transfer])))
        #expect(store.snapshot.entries.count == 4)

        // What was committed can be saved again: a note on the expense and on the transfer.
        try store.apply(.updateEntry(expense.id, EntryDraft(
            kind: .expense, day: day("2024-03-01"), accountID: tin.id, amount: amount(widest),
            categoryID: books.id, note: "first edition"
        )))
        try store.apply(.updateEntry(transfer.id, EntryDraft(
            kind: .transfer, day: day("2024-03-01"), accountID: tin.id, amount: amount(widest),
            counterAccountID: jar.id, note: "moved"
        )))
        #expect(store.snapshot.entry(expense.id)?.note == "first edition")
        #expect(store.snapshot.entry(expense.id)?.postings[0].amount.text == "-" + widest)
        #expect(store.snapshot.entry(transfer.id)?.note == "moved")
    }

    /// The batch check looked at an adjustment's category and nothing else. One with no
    /// origin, one valued against its own direction and one of zero were all committed, and
    /// the ledger then refused to save the zero one again, even for a new note.
    @Test func importedAdjustmentIsHeldToTheLedgersOwnRules() throws {
        let store = try newStore()
        let tin = Account(id: UUID(), name: "Tin", currency: "EUR", icon: "bag", color: "red", position: 0)
        let books = LedgerCore.Category(id: UUID(), kind: .expense, name: "Books", icon: "book", color: "blue", position: 0)
        func batch(_ entries: [Entry]) -> ImportBatch {
            ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
                accounts: [tin], categories: [books], entries: entries,
                openings: [ImportedOpening(id: UUID(), accountID: tin.id, amount: .zero)],
                reportingOpening: nil, rates: [], rows: [], closings: []
            )
        }
        func adjustment(_ native: String, value: String, origin: AdjustmentOrigin? = .snapshot, sequence: Int = 0) -> Entry {
            Entry(
                id: UUID(), day: day("2024-03-01"), sequence: sequence, kind: .adjustment,
                postings: [Posting(accountID: tin.id, amount: amount(native))],
                reportingAmount: amount(value), origin: origin
            )
        }
        let expense = Entry(
            id: UUID(), day: day("2024-03-01"), sequence: 0, kind: .expense,
            postings: [Posting(accountID: tin.id, amount: amount("-4"))], categoryID: books.id,
            reportingAmount: amount("-5"), origin: .manual
        )
        let refused: [(Entry, String)] = [
            (adjustment("2", value: "2.5", origin: nil), "A balance adjustment does not say where it comes from."),
            (adjustment("0", value: "0"), "A balance adjustment moves nothing."),
            (adjustment("0", value: "2.5"), "A balance adjustment moves nothing."),
            (adjustment("2", value: "-2.5"), "A balance adjustment has a value in the wrong direction."),
            (adjustment("-2", value: "2.5"), "A balance adjustment has a value in the wrong direction."),
            (expense, "Only a balance adjustment has an origin."),
        ]
        for (entry, reason) in refused {
            #expect(throws: LedgerError.invalidImport(reason)) { try store.apply(.importBatch(batch([entry]))) }
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)

        // Either direction goes in with a value that points the same way, or with none.
        let up = adjustment("2", value: "2.5", sequence: 0)
        let down = adjustment("-3", value: "-3.75", origin: .funding, sequence: 1)
        let unvalued = adjustment("5", value: "0", sequence: 2)
        try store.apply(.importBatch(batch([up, down, unvalued])))
        #expect(store.snapshot.balance(of: tin.id).text == "4")

        // What was committed can be saved again: a new day and note on each of them.
        for entry in [up, down, unvalued] {
            try store.apply(.updateEntry(entry.id, EntryDraft(
                kind: .adjustment, day: day("2024-02-28"), accountID: tin.id, amount: entry.postings[0].amount,
                note: "counted"
            )))
            let saved = try #require(store.snapshot.entry(entry.id))
            #expect(saved.note == "counted")
            #expect(saved.postings == entry.postings)
            #expect(saved.reportingAmount == entry.reportingAmount)
            #expect(saved.origin == entry.origin)
        }
    }

    /// The openings are worked out from the movements through the cutoff day. A batch whose
    /// day was moved to before one of its entries used to pass the check and commit.
    @Test func importedEntriesAndValuesKeepToTheCutoffDay() throws {
        let store = try newStore()
        let before = try store.changeSequence()
        let tin = Account(id: UUID(), name: "Tin", currency: "EUR", icon: "bag", color: "red", position: 0)
        let books = LedgerCore.Category(id: UUID(), kind: .expense, name: "Books", icon: "book", color: "blue", position: 0)
        let expense = Entry(
            id: UUID(), day: day("2024-03-02"), sequence: 0, kind: .expense,
            postings: [Posting(accountID: tin.id, amount: amount("-4"))], categoryID: books.id,
            reportingAmount: amount("-5")
        )
        let sound = ImportBatch(
            receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
            accounts: [tin], categories: [books], entries: [expense],
            openings: [ImportedOpening(id: UUID(), accountID: tin.id, amount: amount("10"))],
            reportingOpening: ReportingOpening(
                id: UUID(), currency: "USD", amount: amount("12.5"), cutoffDay: day("2024-03-02"),
                cutoffValue: amount("7.5"), method: .rates
            ),
            rates: [Rate(currency: "EUR", day: day("2024-03-02"), value: amount("1.25"))], rows: [],
            closings: [ReceiptClosing(ordinal: 0, name: "Tin", balance: amount("6"), currency: "EUR", accountID: tin.id)]
        )

        var early = sound
        early.cutoffDay = day("2024-03-01")
        #expect(throws: LedgerError.invalidImport("An entry is dated after the day of the closing balances.")) {
            try store.apply(.importBatch(early))
        }
        // With no entry in the way, the values still have to be of the batch's day.
        early.entries = []
        #expect(throws: LedgerError.invalidImport("The opening value is for another day than the closing balances.")) {
            try store.apply(.importBatch(early))
        }
        early.reportingOpening?.cutoffDay = day("2024-03-01")
        #expect(throws: LedgerError.invalidImport("An exchange rate is for another day than the closing balances.")) {
            try store.apply(.importBatch(early))
        }
        var late = sound
        late.reportingOpening?.cutoffDay = day("2024-03-03")
        #expect(throws: LedgerError.invalidImport("The opening value is for another day than the closing balances.")) {
            try store.apply(.importBatch(late))
        }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.acceptsImport)

        // An entry on the cutoff day itself belongs to the import.
        try store.apply(.importBatch(sound))
        #expect(store.snapshot.balance(of: tin.id).text == "6")
        #expect(store.snapshot.reportingOpening?.cutoffDay == day("2024-03-02"))
        #expect(store.snapshot.reportingOpening?.method == .rates)
    }

    /// The way an opening value was arrived at decides how an import checks it. A file that
    /// names a way this version does not know is not opened as if it had been checked.
    @Test func openingValueOfAnUnknownMethodIsNotRead() throws {
        let ledger = try TemporaryLedger()
        let tin = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        var batch = ImportBatch(
            receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
            accounts: [tin], categories: [], entries: [],
            openings: [ImportedOpening(id: UUID(), accountID: tin.id, amount: amount("7"))],
            reportingOpening: ReportingOpening(
                id: UUID(), currency: "USD", amount: amount("7"), cutoffDay: day("2024-03-02"),
                cutoffValue: amount("7"), method: .rates
            ),
            rates: [], rows: [],
            closings: [ReceiptClosing(ordinal: 0, name: "Tin", balance: amount("7"), currency: "USD", accountID: tin.id)]
        )
        // A supplied total is the other way this version knows, with or without balances.
        batch.reportingOpening?.method = .total
        try batch.validate()
        batch.closings = []
        try batch.validate()
        try ledger.open().apply(.importBatch(batch))
        #expect(try ledger.open().snapshot.reportingOpening?.method == .total)

        let database = try SQLiteDatabase(path: ledger.path)
        try database.run("UPDATE reporting_opening SET method = 'estimate'")
        #expect(throws: SQLiteError.self) { try ledger.open() }
        try database.run("UPDATE reporting_opening SET method = 'rates'")
        #expect(try ledger.open().snapshot.reportingOpening?.method == .rates)
    }

    /// An import tells names apart that differ only in the space around them. Saving a new
    /// icon for the padded one used to trim its name, which renamed it into the other.
    @Test func appearanceEditKeepsAnImportedNameAsItIs() throws {
        let store = try newStore()
        let padded = Account(id: UUID(), name: " Coins ", currency: "USD", icon: "bag", color: "red", position: 0)
        let plain = Account(id: UUID(), name: "Coins", currency: "USD", icon: "bag", color: "red", position: 1)
        let props = LedgerCore.Category(id: UUID(), kind: .expense, name: "Props\u{00A0}", icon: "book", color: "blue", position: 0)
        try store.apply(.importBatch(ImportBatch(
            receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
            accounts: [padded, plain], categories: [props], entries: [],
            openings: [padded, plain].map { ImportedOpening(id: UUID(), accountID: $0.id, amount: .zero) },
            reportingOpening: nil, rates: [], rows: [], closings: []
        )))

        try store.apply(.updateAccount(
            padded.id, AccountDraft(name: " Coins ", currency: "USD", icon: "star", color: "blue")
        ))
        try store.apply(.updateCategory(
            props.id, CategoryDraft(kind: .expense, name: "Props\u{00A0}", icon: "star", color: "green")
        ))
        #expect(store.snapshot.account(padded.id)?.name == " Coins ")
        #expect(store.snapshot.account(padded.id)?.icon == "star")
        #expect(store.snapshot.account(padded.id)?.revision == 2)
        #expect(store.snapshot.category(props.id)?.name == "Props\u{00A0}")
        #expect(store.snapshot.category(props.id)?.color == "green")
        #expect(store.snapshot.accounts.map(\.name) == [" Coins ", "Coins"])

        // A name the draft does change is a typed one, and is trimmed as before.
        try store.apply(.updateAccount(
            padded.id, AccountDraft(name: " Coins  ", currency: "USD", icon: "star", color: "blue")
        ))
        #expect(store.snapshot.account(padded.id)?.name == "Coins")
        try store.apply(.updateCategory(
            props.id, CategoryDraft(kind: .expense, name: " Props ", icon: "star", color: "green")
        ))
        #expect(store.snapshot.category(props.id)?.name == "Props")
        // Nothing but space is still no name, also where the stored name is just that.
        #expect(throws: LedgerError.emptyName) {
            try store.apply(.updateAccount(padded.id, AccountDraft(name: "  ", currency: "USD", icon: "star", color: "blue")))
        }
    }

    /// Two connections on one file. The first shows a 5 USD expense, the second makes it
    /// 750 USD, and the first then deletes what it shows. The delete only checked that the
    /// entry existed, and removed the 750 unseen.
    @Test func staleDeleteLeavesANewerEntryInPlace() throws {
        let ledger = try TemporaryLedger()
        let first = try ledger.open()
        let account = try addAccount(first, "Wallet", "USD")
        let category = try addCategory(first, .expense, "Books")
        let original = EntryDraft(
            kind: .expense, day: day("2024-03-02"), accountID: account, amount: amount("5"), categoryID: category
        )
        let id = try #require(try first.apply(.recordEntry(original)))
        // What a row or an editor holds from the moment it shows the entry.
        let shown = try #require(first.snapshot.entry(id)).revision

        let second = try ledger.open()
        var raised = original
        raised.amount = amount("750")
        try second.apply(.updateEntry(id, raised, revision: shown))
        let saved = try second.changeSequence()

        // Named, or taken from what the store last published, the revision is the 5 USD one.
        #expect(throws: LedgerError.entryChanged) { try first.apply(.deleteEntry(id)) }
        #expect(throws: LedgerError.entryChanged) { try first.apply(.deleteEntry(id, revision: shown)) }
        // A command about something else brings the store up to date. The row the delete
        // comes from still shows the first revision, and is still refused.
        _ = try addCategory(first, .expense, "Food")
        #expect(throws: LedgerError.entryChanged) { try first.apply(.deleteEntry(id, revision: shown)) }
        #expect(throws: LedgerError.entryChanged) { try first.apply(.deleteEntry(id, revision: shown + 9)) }
        #expect(try second.changeSequence() == saved + 1)
        #expect(try first.tombstones("entry").isEmpty)
        let kept = try #require(try ledger.open().snapshot.entry(id))
        #expect(kept.postings[0].amount.text == "-750")
        #expect(kept.revision == shown + 1)

        // The entry as it is now is deleted, with its marker.
        try first.apply(.deleteEntry(id, revision: kept.revision))
        #expect(first.snapshot.entry(id) == nil)
        #expect(first.snapshot.balance(of: account).isZero)
        #expect(try first.tombstones("entry") == [id.uuidString.lowercased()])
        #expect(throws: LedgerError.unknownEntry) { try second.apply(.deleteEntry(id, revision: kept.revision)) }
    }

    /// A batch brought an entry at the largest revision there is. SQLite adds one to it in
    /// floating point and reads the sum back as the same number, so an edit left the
    /// revision where it was, and a delete that named the revision from before the edit
    /// removed the edited entry.
    @Test func everyChangeAdvancesARevisionOrIsRefused() throws {
        let tin = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        let books = LedgerCore.Category(id: UUID(), kind: .expense, name: "Books", icon: "book", color: "blue", position: 0)
        let expense = Entry(
            id: UUID(), day: day("2024-03-01"), sequence: 0, kind: .expense,
            postings: [Posting(accountID: tin.id, amount: amount("-5"))], categoryID: books.id,
            reportingAmount: amount("-5")
        )
        func batch(_ change: (inout ImportBatch) -> Void = { _ in }) -> ImportBatch {
            var batch = ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
                accounts: [tin], categories: [books], entries: [expense],
                openings: [ImportedOpening(id: UUID(), accountID: tin.id, amount: .zero)],
                reportingOpening: nil, rates: [], rows: [], closings: []
            )
            change(&batch)
            return batch
        }
        let ledger = try TemporaryLedger()
        let store = try ledger.open()
        let unrevised = LedgerError.invalidImport("An imported record does not start at its first revision.")
        #expect(throws: unrevised) { try store.apply(.importBatch(batch { $0.entries[0].revision = .max })) }
        #expect(throws: unrevised) { try store.apply(.importBatch(batch { $0.entries[0].revision = 0 })) }
        #expect(throws: unrevised) { try store.apply(.importBatch(batch { $0.accounts[0].revision = .max })) }
        #expect(throws: unrevised) { try store.apply(.importBatch(batch { $0.categories[0].revision = 2 })) }
        #expect(try store.changeSequence() == 0)
        try store.apply(.importBatch(batch()))
        #expect(store.snapshot.entry(expense.id)?.revision == 1)

        // A file from elsewhere can still hold such a revision. A change that cannot
        // advance it is refused whole, and the record stays as it was.
        do {
            let database = try SQLiteDatabase(path: ledger.path)
            try database.execute(
                """
                UPDATE entry SET revision = 9223372036854775807;
                UPDATE account SET revision = 9223372036854775807;
                UPDATE category SET revision = 9223372036854775807;
                UPDATE meta SET value = CAST(value AS INTEGER) + 1 WHERE key = 'change_seq';
                """
            )
        }
        try store.refresh()
        let shown = try #require(store.snapshot.entry(expense.id)).revision
        #expect(shown == .max)
        let before = try store.changeSequence()
        var raised = EntryDraft(
            kind: .expense, day: expense.day, accountID: tin.id, amount: amount("750"), categoryID: books.id
        )
        #expect(throws: SQLiteError.self) { try store.apply(.updateEntry(expense.id, raised, revision: shown)) }
        #expect(throws: SQLiteError.self) { try store.apply(.setAccountArchived(tin.id, true)) }
        #expect(throws: SQLiteError.self) { try store.apply(.setDefaultAccount(tin.id)) }
        #expect(throws: SQLiteError.self) { try store.apply(.setCategoryArchived(books.id, true)) }
        #expect(throws: SQLiteError.self) {
            try store.apply(.updateCategory(books.id, CategoryDraft(kind: .expense, name: "Print", icon: "book", color: "blue")))
        }
        #expect(try store.changeSequence() == before)
        let kept = try ledger.open().snapshot
        #expect(kept.entry(expense.id)?.postings[0].amount.text == "-5")
        #expect(kept.accounts.map(\.isArchived) == [false])
        #expect(kept.accounts.map(\.isDefault) == [false])
        #expect(kept.categories.map(\.name) == ["Books"])

        // Every revision the ledger gives out itself moves on with each change.
        let fresh = try newStore()
        let wallet = try addAccount(fresh, "Wallet", "USD")
        let food = try addCategory(fresh, .expense, "Food")
        raised.accountID = wallet
        raised.categoryID = food
        let id = try #require(try fresh.apply(.recordEntry(raised)))
        for step in 1...3 {
            #expect(fresh.snapshot.entry(id)?.revision == step)
            raised.amount = Amount(step)
            try fresh.apply(.updateEntry(id, raised))
        }
        #expect(fresh.snapshot.entry(id)?.revision == 4)
        #expect(throws: LedgerError.entryChanged) { try fresh.apply(.deleteEntry(id, revision: 3)) }
    }

    /// A batch brought an account at the largest position there is. The next account is
    /// placed one after the last, and that sum stopped the app.
    @Test func importedOrderStaysWithinTheImport() throws {
        let tin = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        let jar = Account(id: UUID(), name: "Jar", currency: "USD", icon: "bag", color: "red", position: 1)
        let books = LedgerCore.Category(id: UUID(), kind: .expense, name: "Books", icon: "book", color: "blue", position: 0)
        func expense(_ sequence: Int) -> Entry {
            Entry(
                id: UUID(), day: day("2024-03-01"), sequence: sequence, kind: .expense,
                postings: [Posting(accountID: tin.id, amount: amount("-5"))], categoryID: books.id,
                reportingAmount: amount("-5")
            )
        }
        func batch(_ change: (inout ImportBatch) -> Void = { _ in }) -> ImportBatch {
            var batch = ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
                accounts: [tin, jar], categories: [books], entries: [expense(1), expense(0)],
                openings: [tin, jar].map { ImportedOpening(id: UUID(), accountID: $0.id, amount: .zero) },
                reportingOpening: nil, rates: [], rows: [], closings: []
            )
            change(&batch)
            return batch
        }
        let ledger = try TemporaryLedger()
        let store = try ledger.open()
        let misplaced = LedgerError.invalidImport("An imported record has a place in the order that is outside the import.")
        #expect(throws: misplaced) { try store.apply(.importBatch(batch { $0.accounts[1].position = .max })) }
        #expect(throws: misplaced) { try store.apply(.importBatch(batch { $0.accounts[1].position = 2 })) }
        #expect(throws: misplaced) { try store.apply(.importBatch(batch { $0.accounts[0].position = -1 })) }
        #expect(throws: misplaced) { try store.apply(.importBatch(batch { $0.categories[0].position = .max })) }
        #expect(throws: misplaced) { try store.apply(.importBatch(batch { $0.categories[0].position = 1 })) }
        #expect(throws: misplaced) { try store.apply(.importBatch(batch { $0.entries[0].sequence = .max })) }
        #expect(throws: misplaced) { try store.apply(.importBatch(batch { $0.entries[1].sequence = -1 })) }
        #expect(try store.changeSequence() == 0)

        // As it is, the batch goes in, and new records follow the imported ones.
        try store.apply(.importBatch(batch()))
        let purse = try addAccount(store, "Purse", "USD")
        let food = try addCategory(store, .expense, "Food")
        let draft = EntryDraft(kind: .expense, day: day("2024-03-01"), accountID: purse, amount: Amount(2), categoryID: food)
        let added = try #require(try store.apply(.recordEntry(draft)))
        #expect(store.snapshot.account(purse)?.position == 2)
        #expect(store.snapshot.categories.first { $0.id == food }?.position == 1)
        #expect(store.snapshot.entry(added)?.sequence == 2)

        // A file from elsewhere that holds the last place there is: the next record gets an
        // error, and the ledger goes on.
        do {
            let database = try SQLiteDatabase(path: ledger.path)
            try database.execute(
                """
                UPDATE account SET position = 9223372036854775807 WHERE name = 'Purse';
                UPDATE category SET position = 9223372036854775807 WHERE name = 'Food';
                UPDATE entry SET seq = 9223372036854775807 WHERE seq = 2;
                UPDATE meta SET value = CAST(value AS INTEGER) + 1 WHERE key = 'change_seq';
                """
            )
        }
        try store.refresh()
        let before = try store.changeSequence()
        #expect(throws: LedgerError.orderExhausted) { _ = try addAccount(store, "Pouch", "USD") }
        #expect(throws: LedgerError.orderExhausted) { _ = try addCategory(store, .expense, "Travel") }
        #expect(throws: LedgerError.orderExhausted) { try store.apply(.recordEntry(draft)) }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.accounts.count == 3)
        // Another day has room, and so does an entry that stays on its day.
        var later = draft
        later.day = day("2024-03-02")
        _ = try store.apply(.recordEntry(later))
        later.day = day("2024-03-01")
        later.amount = Amount(3)
        try store.apply(.updateEntry(added, later))
        #expect(store.snapshot.entry(added)?.postings[0].amount.text == "-3")
    }

    /// An account editor opened on a USD account saves a new icon after another connection
    /// made the account EUR. Its draft repeats every field, and it put USD back. A color-only
    /// edit of a category undid a rename the same way.
    @Test func staleAccountAndCategoryEditsKeepNewerFields() throws {
        let ledger = try TemporaryLedger()
        let editor = try ledger.open()
        let account = try addAccount(editor, "Wallet", "USD")
        let category = try addCategory(editor, .expense, "Books")
        // What the two editors hold from the moment they open.
        let openedAccount = try #require(editor.snapshot.account(account)).revision
        let openedCategory = try #require(editor.snapshot.category(category)).revision

        let other = try ledger.open()
        try other.apply(.updateAccount(
            account, AccountDraft(name: "Wallet", currency: "EUR", icon: "banknote", color: "green")
        ))
        try other.apply(.updateCategory(
            category, CategoryDraft(kind: .expense, name: "Reading", icon: "book", color: "blue")
        ))
        let saved = try other.changeSequence()

        let newIcon = AccountDraft(name: "Wallet", currency: "USD", icon: "star", color: "green")
        let newColor = CategoryDraft(kind: .expense, name: "Books", icon: "book", color: "red")
        #expect(throws: LedgerError.accountChanged) { try editor.apply(.updateAccount(account, newIcon)) }
        #expect(throws: LedgerError.accountChanged) {
            try editor.apply(.updateAccount(account, newIcon, revision: openedAccount))
        }
        #expect(throws: LedgerError.categoryChanged) { try editor.apply(.updateCategory(category, newColor)) }
        #expect(throws: LedgerError.categoryChanged) {
            try editor.apply(.updateCategory(category, newColor, revision: openedCategory))
        }
        // A command about something else brings the store up to date. The editors are still
        // open on the first revisions, and their drafts are still refused.
        _ = try addCategory(editor, .income, "Pay")
        #expect(throws: LedgerError.accountChanged) {
            try editor.apply(.updateAccount(account, newIcon, revision: openedAccount))
        }
        #expect(throws: LedgerError.categoryChanged) {
            try editor.apply(.updateCategory(category, newColor, revision: openedCategory))
        }
        #expect(throws: LedgerError.accountChanged) { try editor.apply(.updateAccount(account, newIcon, revision: 99)) }
        #expect(try other.changeSequence() == saved + 1)
        let kept = try ledger.open().snapshot
        #expect(kept.account(account)?.currency == "EUR")
        #expect(kept.account(account)?.icon == "banknote")
        #expect(kept.category(category)?.name == "Reading")
        #expect(kept.category(category)?.color == "blue")

        // Started again from the records as they are, the same two changes go on top.
        let currentAccount = try #require(kept.account(account))
        let currentCategory = try #require(kept.category(category))
        try editor.apply(.updateAccount(
            account,
            AccountDraft(name: currentAccount.name, currency: currentAccount.currency, icon: "star", color: currentAccount.color),
            revision: currentAccount.revision
        ))
        try editor.apply(.updateCategory(
            category,
            CategoryDraft(kind: .expense, name: currentCategory.name, icon: currentCategory.icon, color: "red"),
            revision: currentCategory.revision
        ))
        let merged = try ledger.open().snapshot
        #expect(merged.account(account)?.currency == "EUR")
        #expect(merged.account(account)?.icon == "star")
        #expect(merged.category(category)?.name == "Reading")
        #expect(merged.category(category)?.color == "red")
    }

    /// An account editor shows Tin without a star, and another connection stars it. Archive,
    /// from the editor as it was, checked only that the account was there: Tin was archived
    /// and its new star cleared with it, and the ledger was left with no default account.
    /// A category was archived and restored from a stale editor in the same way.
    @Test func staleArchiveLeavesANewerAccountOrCategoryAsItIs() throws {
        let ledger = try TemporaryLedger()
        let editor = try ledger.open()
        let envelope = try addAccount(editor, "Envelope", "USD")
        let tin = try addAccount(editor, "Tin", "USD")
        let books = try addCategory(editor, .expense, "Books")
        // What the two editors show from the moment they open.
        let shownTin = try #require(editor.snapshot.account(tin))
        let shownBooks = try #require(editor.snapshot.category(books))
        #expect(!shownTin.isDefault)

        let other = try ledger.open()
        try other.apply(.setDefaultAccount(tin))
        try other.apply(.updateCategory(books, CategoryDraft(kind: .expense, name: "Reading", icon: "book", color: "blue")))
        let saved = try other.changeSequence()

        // The store has not read the change, and names the revisions it last published.
        #expect(throws: LedgerError.accountChanged) { try editor.apply(.setAccountArchived(tin, true)) }
        #expect(throws: LedgerError.categoryChanged) { try editor.apply(.setCategoryArchived(books, true)) }
        // A command about something else brings it up to date. The editors still show the
        // first revisions, and only what they name tells that.
        _ = try addCategory(editor, .income, "Pay")
        #expect(editor.snapshot.account(tin)?.isDefault == true)
        #expect(throws: LedgerError.accountChanged) {
            try editor.apply(.setAccountArchived(tin, true, revision: shownTin.revision))
        }
        #expect(throws: LedgerError.categoryChanged) {
            try editor.apply(.setCategoryArchived(books, true, revision: shownBooks.revision))
        }
        #expect(throws: LedgerError.accountChanged) { try editor.apply(.setAccountArchived(tin, true, revision: 99)) }
        #expect(try other.changeSequence() == saved + 1)
        var kept = try ledger.open().snapshot
        #expect(kept.defaultAccount?.id == tin, "The newer star stands")
        #expect(kept.account(tin)?.isArchived == false)
        #expect(kept.category(books)?.isArchived == false)
        // Moving the star changed the account it left as well, so a screen that still shows
        // Envelope with the star does not archive it as the default account either.
        #expect(throws: LedgerError.accountChanged) { try editor.apply(.setAccountArchived(envelope, true, revision: 1)) }

        // From the records as they are, the same actions go through. Archiving the starred
        // account clears the star, as it says.
        try editor.apply(.setAccountArchived(tin, true, revision: try #require(kept.account(tin)).revision))
        try editor.apply(.setCategoryArchived(books, true, revision: try #require(kept.category(books)).revision))
        kept = try ledger.open().snapshot
        #expect(kept.account(tin)?.isArchived == true)
        #expect(kept.defaultAccount == nil)
        #expect(kept.category(books)?.isArchived == true)
        #expect(kept.category(books)?.name == "Reading")

        // Restoring names a revision in the same way.
        let archivedTin = try #require(kept.account(tin)).revision
        let archivedBooks = try #require(kept.category(books)).revision
        try other.refresh()
        try other.apply(.updateAccount(tin, AccountDraft(name: "Old tin", currency: "USD", icon: "banknote", color: "green")))
        try other.apply(.setCategoryArchived(books, false))
        #expect(throws: LedgerError.accountChanged) {
            try editor.apply(.setAccountArchived(tin, false, revision: archivedTin))
        }
        #expect(throws: LedgerError.categoryChanged) {
            try editor.apply(.setCategoryArchived(books, true, revision: archivedBooks))
        }
        kept = try ledger.open().snapshot
        #expect(kept.account(tin)?.isArchived == true)
        #expect(kept.category(books)?.isArchived == false)
    }

    /// Another writer archives a subcategory while a new expense form still holds it. The
    /// ledger checked the category's kind and not its archive state, and filed the expense
    /// under a category that no picker shows.
    @Test func archivedCategoryTakesNoNewEntries() throws {
        let ledger = try TemporaryLedger()
        let form = try ledger.open()
        let account = try addAccount(form, "Wallet", "USD")
        let books = try addCategory(form, .expense, "Books")
        let print = try addCategory(form, .expense, "Print", parent: books)
        let pocket = try addCategory(form, .expense, "Pocket", parent: books)
        let travel = try addCategory(form, .expense, "Travel")
        func expense(_ category: UUID, _ text: String = "5") -> EntryDraft {
            EntryDraft(
                kind: .expense, day: day("2024-03-02"), accountID: account, amount: amount(text), categoryID: category
            )
        }
        let filed = try #require(try form.apply(.recordEntry(expense(print))))
        let elsewhere = try #require(try form.apply(.recordEntry(expense(travel))))

        let other = try ledger.open()
        try other.apply(.setCategoryArchived(print, true))
        let before = try other.changeSequence()
        #expect(throws: LedgerError.categoryArchived) { try form.apply(.recordEntry(expense(print))) }
        #expect(throws: LedgerError.categoryArchived) { try form.apply(.updateEntry(elsewhere, expense(print))) }
        #expect(try other.changeSequence() == before)
        #expect(try ledger.open().snapshot.entries.count == 2)

        // The entry already filed there stays through an edit. Once it has left, it cannot
        // come back.
        try form.apply(.updateEntry(filed, expense(print, "6")))
        #expect(form.snapshot.entry(filed)?.categoryID == print)
        #expect(form.snapshot.entry(filed)?.postings[0].amount.text == "-6")
        try form.apply(.updateEntry(filed, expense(pocket, "6")))
        #expect(throws: LedgerError.categoryArchived) { try form.apply(.updateEntry(filed, expense(print, "6"))) }

        // An archived parent closes its subcategories with it. What is filed there stays.
        try other.apply(.setCategoryArchived(books, true))
        #expect(throws: LedgerError.categoryArchived) { try form.apply(.recordEntry(expense(books))) }
        #expect(throws: LedgerError.categoryArchived) { try form.apply(.recordEntry(expense(pocket))) }
        #expect(throws: LedgerError.categoryArchived) { try form.apply(.updateEntry(filed, expense(books, "6"))) }
        try form.apply(.updateEntry(filed, expense(pocket, "7")))
        #expect(form.snapshot.entry(filed)?.categoryID == pocket)

        // Restored, each takes entries again.
        try other.apply(.setCategoryArchived(books, false))
        try form.apply(.recordEntry(expense(pocket)))
        #expect(throws: LedgerError.categoryArchived) { try form.apply(.recordEntry(expense(print))) }
        try other.apply(.setCategoryArchived(print, false))
        try form.apply(.recordEntry(expense(print)))
        #expect(form.snapshot.entries.count == 4)
    }

    /// The store took any text as a new ledger's currency. With `usd`, a USD account needed
    /// a rate against `usd`, also after the file was reopened.
    @Test func newLedgerNeedsAValidDefaultCurrency() throws {
        for code in ["usd", "US", "", "DOLLARS", "U$D"] {
            #expect(throws: LedgerError.invalidCurrency(code)) {
                try LedgerStore(path: ":memory:", defaultCurrency: code)
            }
        }
        let ledger = try TemporaryLedger()
        #expect(throws: LedgerError.invalidCurrency("usd")) { try LedgerStore(path: ledger.path, defaultCurrency: "usd") }
        // Nothing of the refused ledger is in the file, so a later open creates it.
        #expect(try SQLiteDatabase(path: ledger.path).scalarInt("SELECT COUNT(*) FROM sqlite_master") == 0)
        let store = try LedgerStore(path: ledger.path, defaultCurrency: "EUR")
        #expect(store.snapshot.reportingCurrency == "EUR")
        let account = try addAccount(store, "Pocket", "EUR")
        try store.apply(.setBalance(accountID: account, target: amount("5"), day: day("2024-03-02"), note: ""))
        #expect(store.snapshot.holdings(on: day("2024-03-02")).missingRates.isEmpty)
        // An existing ledger keeps its currency, whatever a later open names.
        #expect(try LedgerStore(path: ledger.path, defaultCurrency: "usd").snapshot.reportingCurrency == "EUR")
    }

    /// The import checks the day of every dated row against its cutoff. The receipt keeps
    /// those days, also for a row that was skipped, and an edit of the entry leaves them.
    @Test func importStoresTheDayOfEachDatedRow() throws {
        let ledger = try TemporaryLedger()
        let store = try ledger.open()
        let receiptID = UUID()
        let tin = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "red", position: 0)
        let books = LedgerCore.Category(id: UUID(), kind: .expense, name: "Books", icon: "book", color: "blue", position: 0)
        // A row and the entry made from it have the IDs of the file and the row's ordinal.
        func recordID(_ tag: String, _ ordinal: Int) -> UUID {
            ImportIdentity.recordID(tag: tag, fileDigest: "00", key: ["\(ordinal)"])
        }
        let expense = Entry(
            id: recordID("transaction", 1), day: day("2024-03-01"), sequence: 0, kind: .expense,
            postings: [Posting(accountID: tin.id, amount: amount("-4"))], categoryID: books.id,
            categoryAmount: Money(amount: amount("4"), currency: "USD"),
            reportingAmount: amount("-4"), receiptID: receiptID, sourceOrdinal: 1
        )
        // Each row keeps its source, whose first field is the date its day was read from.
        // The applied row also states the 4 USD its entry moves, and carries the fingerprint
        // of its fields. A skipped one has no readable amount, and so no fingerprint.
        func row(_ ordinal: Int, _ date: String, entry: UUID? = nil) -> ReceiptRow {
            let source = [date, "Expense", "Tin", "Books", entry == nil ? "abc" : "4", "USD", "4", "USD", "", ""]
            return ReceiptRow(
                id: recordID("receipt-row", ordinal), ordinal: ordinal, day: LedgerDay(legacyCSV: date),
                fingerprint: try? LegacyRecord.decode(source).get().fingerprint,
                outcome: entry == nil ? .skippedWithError : .applied, entryID: entry,
                source: source, error: entry == nil ? "Unreadable amount" : nil
            )
        }
        let batch = ImportBatch(
            receiptID: receiptID, fileDigest: "00", cutoffDay: day("2024-03-02"), reportingCurrency: "USD",
            accounts: [tin], categories: [books], entries: [expense],
            openings: [ImportedOpening(id: UUID(), accountID: tin.id, amount: amount("10"))],
            reportingOpening: nil, rates: [],
            rows: [row(0, "02.03.2024"), row(1, "01.03.2024", entry: expense.id), row(2, "31.02.2024")], closings: []
        )
        try store.apply(.importBatch(batch))
        let database = try SQLiteDatabase(path: ledger.path)
        func storedDays() throws -> [String?] {
            try database.query("SELECT day FROM receipt_row ORDER BY ordinal") { $0.text(0) }
        }
        #expect(try storedDays() == ["2024-03-02", "2024-03-01", nil])

        // The row's day is the day of its source. Moving the entry does not move it.
        try store.apply(.updateEntry(expense.id, EntryDraft(
            kind: .expense, day: day("2024-02-20"), accountID: tin.id, amount: amount("4"), categoryID: books.id
        )))
        #expect(store.snapshot.entry(expense.id)?.day == day("2024-02-20"))
        #expect(try storedDays() == ["2024-03-02", "2024-03-01", nil])
    }

    /// A version 3 file kept a receipt row's day only inside its source fields.
    @Test func migratesReceiptRowDaysFromTheirSource() throws {
        let ledger = try TemporaryLedger()
        let receipt = UUID().sqlText
        do {
            let database = try SQLiteDatabase(path: ledger.path)
            try Schema.migrate(database, defaultCurrency: "USD", upTo: 3)
            try database.execute(
                """
                UPDATE meta SET value = '1' WHERE key = 'change_seq';
                INSERT INTO receipt (id, file_digest, cutoff_day, reporting_currency, change_seq)
                    VALUES ('\(receipt)', 'aa', '2024-03-03', 'USD', 1);
                INSERT INTO receipt_row (receipt_id, ordinal, id, outcome, entry_id, source, revision, change_seq) VALUES
                    ('\(receipt)', 0, 'r0', 'skipped_error', NULL,
                        '["03.03.2024","Expense","Tin","Props","abc","USD","1","USD","","a, b"]', 1, 1),
                    ('\(receipt)', 1, 'r1', 'deleted', 'gone',
                        '["02.03.2024","Expense","Tin","Props","3","USD","3","USD","",""]', 2, 1),
                    ('\(receipt)', 2, 'r2', 'skipped_error', NULL, '["31.02.2024","Expense"]', 1, 1),
                    ('\(receipt)', 3, 'r3', 'skipped_error', NULL, '[]', 1, 1),
                    ('\(receipt)', 4, 'r4', 'skipped_error', NULL, 'not a list', 1, 1);
                """
            )
        }

        let store = try ledger.open()
        let database = try SQLiteDatabase(path: ledger.path)
        #expect(try database.scalarInt("PRAGMA user_version") == Schema.version)
        let days = try database.query("SELECT day FROM receipt_row ORDER BY ordinal") { $0.text(0) }
        #expect(days == ["2024-03-03", "2024-03-02", nil, nil, nil])
        // The days add what the sources already said, so no row counts as changed.
        #expect(try store.receiptRows(changedAfter: 0).map(\.revision) == [1, 2, 1, 1, 1])
        #expect(try store.receiptRows(changedAfter: 1).isEmpty)
        #expect(try store.changeSequence() == 1)
    }

    @Test(arguments: [0, 1, 2, 3])
    func concurrentOpensMigrateEachVersionOnce(from version: Int) async throws {
        let ledger = try TemporaryLedger()
        let path = ledger.path
        if version > 0 {
            try Schema.migrate(SQLiteDatabase(path: path), defaultCurrency: "EUR", upTo: version)
        }
        let ids = try await withThrowingTaskGroup(of: UUID.self) { group in
            for _ in 0..<6 {
                group.addTask { try LedgerStore(path: path).snapshot.ledgerID }
            }
            var ids = Set<UUID>()
            for try await id in group { ids.insert(id) }
            return ids
        }
        let reopened = try ledger.open().snapshot
        #expect(ids == [reopened.ledgerID])
        #expect(reopened.reportingCurrency == (version == 0 ? "USD" : "EUR"))
        #expect(try SQLiteDatabase(path: path).scalarInt("PRAGMA user_version") == Schema.version)
    }

    @Test func failedMigrationCanBeRetriedFromItsLastCommittedVersion() throws {
        let ledger = try TemporaryLedger()
        let database = try SQLiteDatabase(path: ledger.path)
        try Schema.migrate(database, defaultCurrency: "EUR", upTo: 1)
        // Force the final statement of version 2 to fail, after several ALTER TABLEs.
        try database.execute("CREATE INDEX reporting_opening_active ON reporting_opening(active)")
        #expect(throws: SQLiteError.self) { try ledger.open() }
        #expect(try database.scalarInt("PRAGMA user_version") == 1)
        #expect(try database.scalarInt("SELECT COUNT(*) FROM pragma_table_info('account') WHERE name = 'currency_locked'") == 0)
        try database.execute("DROP INDEX reporting_opening_active")
        #expect(try ledger.open().snapshot.reportingCurrency == "EUR")
        #expect(try database.scalarInt("PRAGMA user_version") == Schema.version)
    }

    /// Builds a version 1 file by hand, with the states the version 1 store could leave behind,
    /// and opens it with the current store.
    @Test func migratesAVersionOneFile() throws {
        let ledger = try TemporaryLedger()
        let account = UUID().sqlText, idle = UUID().sqlText, entry = UUID().sqlText, deleted = UUID().sqlText
        let receipt = UUID().sqlText, emptyReceipt = UUID().sqlText
        let stale = UUID().sqlText, current = UUID().sqlText
        do {
            let database = try SQLiteDatabase(path: ledger.path)
            try Schema.migrate(database, defaultCurrency: "USD", upTo: 1)
            try database.execute(
                """
                UPDATE meta SET value = '9' WHERE key = 'change_seq';
                INSERT INTO receipt (id, file_digest, cutoff_day, reporting_currency, change_seq)
                    VALUES ('\(emptyReceipt)', 'aa', '2024-03-01', 'USD', 2), ('\(receipt)', 'bb', '2024-03-02', 'USD', 3);
                INSERT INTO account (id, name, currency, icon, color, position, is_default, change_seq)
                    VALUES ('\(account)', 'Pocket', 'EUR', 'bag', 'red', 0, 1, 3), ('\(idle)', 'Idle', 'EUR', 'bag', 'red', 1, 0, 8);
                INSERT INTO entry (id, day, seq, kind, reporting_amount, origin, receipt_id, source_ordinal, change_seq)
                    VALUES ('\(entry)', '2024-03-02', 0, 'adjustment', '2.5', 'snapshot', '\(receipt)', 0, 3);
                INSERT INTO posting (entry_id, leg, account_id, amount) VALUES ('\(entry)', 0, '\(account)', '2');
                INSERT INTO reporting_opening (id, currency, amount, cutoff_day, cutoff_value, method, receipt_id, change_seq)
                    VALUES ('\(stale)', 'USD', '0', '2024-03-01', '0', 'rates', '\(emptyReceipt)', 2),
                        ('\(current)', 'USD', '20', '2024-03-02', '22.5', 'rates', '\(receipt)', 3);
                INSERT INTO rate (currency, day, value, revision, change_seq)
                    VALUES ('EUR', '2024-03-02', '1.25', 1, 3), ('GBP', '2024-03-02', '1.5', 2, 7);
                INSERT INTO receipt_row (receipt_id, ordinal, id, fingerprint, outcome, entry_id, source)
                    VALUES ('\(receipt)', 0, 'r0', 'f0', 'applied', '\(entry)', '[]'),
                        ('\(receipt)', 1, 'r1', 'f1', 'deleted', '\(deleted)', '[]');
                INSERT INTO tombstone (record_type, record_id, change_seq) VALUES ('entry', '\(deleted)', 6);
                """
            )
        }

        let store = try ledger.open()
        let snapshot = store.snapshot
        let receiptID = try #require(UUID(uuidString: receipt))
        // The account with a posting is locked. The one that never had one is not.
        #expect(snapshot.accounts.map(\.isCurrencyLocked) == [true, false])
        #expect(snapshot.balance(of: try #require(UUID(uuidString: account))).text == "2")
        // Rates keep the reporting currency they were entered in.
        #expect(snapshot.rates.map(\.currency) == ["EUR", "GBP"])
        #expect(snapshot.rate(for: "EUR")?.text == "1.25")
        // The import's own quote is kept as evidence. The one edited later is not mistaken for it.
        #expect(try store.receiptRates(receiptID) == [Rate(currency: "EUR", day: day("2024-03-02"), value: amount("1.25"))])
        // One opening stays active: the later one.
        #expect(snapshot.reportingOpening?.id.sqlText == current)
        #expect(snapshot.hasImportReceipt)
        #expect(!snapshot.acceptsImport)
        // The deleted row takes its marker from the tombstone, under the migration's change.
        #expect(try store.receiptRows(changedAfter: 3) == [
            ReceiptRowChange(receiptID: receiptID, ordinal: 1, outcome: .deleted, revision: 2, changeSequence: 6),
        ])
        #expect(try store.changeSequence() == 10)
        // The import fixed the currency, so its marker is the import's change.
        #expect(try store.preferences(changedAfter: 0) == [
            PreferenceChange(key: "reporting_currency", value: "USD", revision: 1, changeSequence: 3),
        ])
        #expect(try store.preferences(changedAfter: 3) == [])

        // The migrated file takes new work, and a rate change leaves the evidence alone.
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-02"), value: amount("1.3")))
        #expect(try store.receiptRates(receiptID).map(\.value.text) == ["1.25"])
        #expect(try ledger.open().snapshot.rate(for: "EUR")?.text == "1.3")
    }

    /// A version 2 file with no import may have had its currency changed by any command so
    /// far. Its marker takes the latest change, so a scan from before then still finds it.
    @Test func migratesAVersionTwoFileWithoutAnImport() throws {
        let ledger = try TemporaryLedger()
        do {
            let database = try SQLiteDatabase(path: ledger.path)
            try Schema.migrate(database, defaultCurrency: "USD", upTo: 2)
            try database.execute(
                """
                UPDATE meta SET value = '5' WHERE key = 'change_seq';
                UPDATE meta SET value = 'JPY' WHERE key = 'reporting_currency';
                """
            )
        }
        let store = try ledger.open()
        #expect(store.snapshot.reportingCurrency == "JPY")
        #expect(try store.preferences(changedAfter: 4) == [
            PreferenceChange(key: "reporting_currency", value: "JPY", revision: 1, changeSequence: 5),
        ])
        #expect(try store.preferences(changedAfter: 5) == [])
        try store.apply(.setReportingCurrency("EUR"))
        #expect(try ledger.open().preferences(changedAfter: 5) == [
            PreferenceChange(key: "reporting_currency", value: "EUR", revision: 2, changeSequence: 6),
        ])
    }
}
