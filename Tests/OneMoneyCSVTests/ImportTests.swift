import Foundation
import LedgerCore
import LedgerStore
import Testing
@testable import OneMoneyCSV

func amount(_ text: String) -> Amount {
    Amount(text: text)!
}

func day(_ iso: String) -> LedgerDay {
    LedgerDay(iso: iso)!
}

/// Imports the four-transaction fixture into a fresh in-memory ledger, valued in USD.
func importedLedger(rate: String = "1.25", cutoff: String = "2024-03-02") throws -> LedgerStore {
    let store = try LedgerStore(path: ":memory:", defaultCurrency: "GBP")
    let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
    let options = ImportOptions(
        reportingCurrency: "USD", cutoffDay: day(cutoff), rates: ["EUR": amount(rate)]
    )
    try store.apply(.importBatch(try ImportPlanner.plan(export, options: options)))
    return store
}

private let transactionHeader = "\"DATE\",\"TYPE\",\"FROM ACCOUNT\",\"TO ACCOUNT / TO CATEGORY\",\"AMOUNT\",\"CURRENCY\",\"AMOUNT 2\",\"CURRENCY 2\",\"TAGS\",\"NOTES\""
private let closingHeader = "\"NAME\",\"BALANCE\",\"CURRENCY\""

/// A fictional export built from unquoted rows, with both headers and the usual separators.
func exportData(rows: [String], closings: [String]) -> Data {
    let lines = [transactionHeader] + rows + [",", closingHeader] + closings + [","]
    return Data((lines.joined(separator: "\n") + "\n").utf8)
}

@Suite struct ImportTests {
    private let settings = PeriodSettings()

    @Test func importReconcilesBalancesAndOpenings() throws {
        let store = try importedLedger()
        let snapshot = store.snapshot
        #expect(snapshot.reportingCurrency == "USD")
        #expect(snapshot.accounts.map(\.name) == ["Pocket EUR", "Envelope USD"])
        #expect(snapshot.accounts.map(\.isDefault) == [true, false])
        let pocket = snapshot.accounts[0], envelope = snapshot.accounts[1]

        // IDs follow the v1 import identity.
        #expect(pocket.id.uuidString.lowercased() == "079826d8-982b-5253-a508-bdc233285275")
        #expect(snapshot.entries.first?.receiptID?.uuidString.lowercased() == "4206b8be-10f9-52a5-bf91-c435f3eabca2")
        #expect(snapshot.reportingOpening?.id.uuidString.lowercased() == "66057346-6b6e-54d8-b8d6-79eb40506075")
        let ordinals = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.sourceOrdinal!, $0.id.uuidString.lowercased()) })
        #expect(ordinals[0] == "498dad00-c86b-561f-a0e5-1fddd27d94c7")
        #expect(ordinals[1] == "649e9ece-fe4f-57d3-b1f3-eb4ad8d1d387")

        // Each account closes at its exported balance and opens at the difference.
        #expect(snapshot.balance(of: pocket.id).text == "6")
        #expect(snapshot.balance(of: envelope.id).text == "10")
        #expect(snapshot.openings[pocket.id]?.text == "4")
        #expect(snapshot.openings[envelope.id]?.text == "0")
        #expect(snapshot.reportingOpening?.amount.text == "6.5")
        #expect(snapshot.reportingOpening?.cutoffValue.text == "17.5")
        #expect(snapshot.holdings().total.text == "17.5")
        #expect(snapshot.holdings().missingRates.isEmpty)

        // Categories split into parent and child.
        let parent = try #require(snapshot.topLevelCategories(.expense).first)
        #expect(parent.name == "Sample books")
        #expect(parent.id.uuidString.lowercased() == "2ff8e672-5390-5999-965a-6393c7e4f234")
        let child = try #require(snapshot.subcategories(of: parent.id).first)
        #expect(child.name == "Print")
        #expect(child.id.uuidString.lowercased() == "940ec6e9-9dbd-59fa-a595-c7da8115f3c6")
        #expect(snapshot.topLevelCategories(.income).map(\.name) == ["Demo income"])
    }

    @Test func reportsMatchThePlanExample() throws {
        let snapshot = try importedLedger().snapshot
        let pocket = snapshot.accounts[0]

        let first = snapshot.summary(of: .day(day("2024-03-01")), scope: .all, settings: settings)
        #expect(first.starting.text == "6.5")
        #expect(first.ending.text == "26.5")
        #expect(first.income.text == "20")

        let second = snapshot.summary(of: .day(day("2024-03-02")), scope: .all, settings: settings)
        #expect(second.expense.text == "9")
        #expect(second.net.text == "-9")
        #expect(second.transfers.isZero)
        #expect(second.ending.text == "17.5")

        let native = snapshot.summary(of: .day(day("2024-03-02")), scope: .account(pocket.id), settings: settings)
        #expect(native.currency == "EUR")
        #expect(native.expense.text == "6")
        #expect(native.transfers.text == "8")
        #expect(native.net.text == "2")
        #expect(native.starting.text == "4")
        #expect(native.ending.text == "6")

        let march = Period.month(year: 2024, month: 3)
        let spending = snapshot.categoryTotals(.expense, period: march, scope: .all, settings: settings)
        #expect(spending.map(\.category.name) == ["Sample books"])
        #expect(spending.map(\.total.text) == ["9"])
        let nativeSpending = snapshot.categoryTotals(.expense, period: march, scope: .account(pocket.id), settings: settings)
        #expect(nativeSpending.map(\.total.text) == ["6"])
        let breakdown = snapshot.subcategoryTotals(of: spending[0].category.id, period: march, scope: .all, settings: settings)
        #expect(breakdown.map(\.category.name) == ["Print"])
        #expect(snapshot.categoryTotals(.income, period: march, scope: .all, settings: settings).map(\.total.text) == ["20"])
        #expect(snapshot.categoryTotals(.expense, period: .year(2023), scope: .all, settings: settings).map(\.total.text) == ["0"])

        // History keeps the file's order within a day: both expenses, then the transfer.
        let groups = snapshot.dayGroups(in: .allTime, scope: .all, settings: settings)
        #expect(groups.map(\.day.iso) == ["2024-03-02", "2024-03-01"])
        #expect(groups[0].entries.map(\.sourceOrdinal) == [0, 1, 2])
        #expect(groups[0].net.text == "-9")
        #expect(groups[1].net.text == "20")

        let found = snapshot.dayGroups(in: .allTime, scope: .all, settings: settings, matching: "проба")
        #expect(found.flatMap(\.entries).map(\.kind) == [.expense, .expense])
        #expect(snapshot.dayGroups(in: .allTime, scope: .all, settings: settings, matching: "pocket").first?.entries.count == 3)
        #expect(snapshot.dayGroups(in: .allTime, scope: .all, settings: settings, matching: "nothing").isEmpty)
    }

    @Test func balanceCorrectionIsBookedAtTheRate() throws {
        let store = try importedLedger()
        let pocket = store.snapshot.accounts[0]
        try store.apply(.setBalance(accountID: pocket.id, target: amount("10"), day: day("2024-03-02"), note: ""))
        let snapshot = store.snapshot
        let summary = snapshot.summary(of: .day(day("2024-03-02")), scope: .all, settings: settings)
        #expect(summary.adjustments.text == "5")
        #expect(summary.expense.text == "9")
        #expect(summary.ending.text == "22.5")
        #expect(snapshot.holdings().total.text == "22.5")
    }

    @Test func spendingEverythingLeavesTheRecordedDifference() throws {
        let store = try importedLedger()
        let pocket = store.snapshot.accounts[0], envelope = store.snapshot.accounts[1]
        let category = try #require(store.snapshot.topLevelCategories(.expense).first)
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-03"), value: amount("1")))
        for (account, text) in [(pocket.id, "6"), (envelope.id, "10")] {
            try store.apply(.recordEntry(EntryDraft(
                kind: .expense, day: day("2024-03-03"), accountID: account, amount: amount(text),
                categoryID: category.id
            )))
        }
        let snapshot = store.snapshot
        #expect(snapshot.holdings().total.isZero)
        #expect(snapshot.summary(of: .allTime, scope: .all, settings: settings).ending.text == "1.5")
    }

    @Test func cutoffAndRatesAreChecked() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        #expect(throws: ImportPlanError.rowsAfterCutoff(count: 3, latest: day("2024-03-02"))) {
            try ImportPlanner.plan(export, options: ImportOptions(
                reportingCurrency: "USD", cutoffDay: day("2024-03-01"), rates: ["EUR": amount("1.25")]
            ))
        }
        #expect(throws: ImportPlanError.missingRate("EUR")) {
            try ImportPlanner.plan(export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02")))
        }

        // A later confirmed day and a different rate change only the valuation.
        let later = try importedLedger(rate: "1.30", cutoff: "2024-03-03").snapshot
        #expect(later.reportingOpening?.cutoffValue.text == "17.8")
        #expect(later.reportingOpening?.cutoffDay.iso == "2024-03-03")
        #expect(later.rates == [Rate(currency: "EUR", day: day("2024-03-03"), value: amount("1.3"))])
        #expect(later.openings.values.map(\.text).sorted() == ["0", "4"])
    }

    @Test func importNeedsAnEmptyLedgerAndRollsBackWhole() throws {
        let store = try importedLedger()
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let before = try store.changeSequence()
        #expect(throws: LedgerError.ledgerNotEmpty) {
            try store.apply(.importBatch(batch))
        }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.entries.count == 4)

        // After Delete data the same file imports again under the same IDs.
        let ids = Set(store.snapshot.entries.map(\.id))
        try store.apply(.deleteAllData)
        #expect(store.snapshot.entries.isEmpty)
        #expect(store.snapshot.reportingOpening == nil)
        try store.apply(.importBatch(batch))
        #expect(Set(store.snapshot.entries.map(\.id)) == ids)
    }

    @Test func snapshotOnlyAccountOpensAtZeroAndLocksItsCurrency() throws {
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        let export = try LegacyExport(data: try fixture("legacy-parser-cases.csv"))
        #expect(ImportPlanner.requiredRates(export, reportingCurrency: "USD") == ["EUR"])
        try store.apply(.importBatch(try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-04-03"), rates: ["EUR": amount("1.1")]
        ))))
        let snapshot = store.snapshot
        let tin = try #require(snapshot.accounts.first { $0.name == "Reserve tin" })
        #expect(snapshot.openings[tin.id]?.text == "0")
        #expect(throws: LedgerError.currencyLocked) {
            try store.apply(.updateAccount(tin.id, AccountDraft(name: tin.name, currency: "USD", icon: tin.icon, color: tin.color)))
        }

        // The same label is an income category and an expense category.
        #expect(snapshot.topLevelCategories(.expense).map(\.name) == ["Set supplies"])
        #expect(snapshot.topLevelCategories(.income).map(\.name) == ["Set supplies"])
        let wallet = try #require(snapshot.accounts.first { $0.name == "Stage wallet" })
        #expect(snapshot.balance(of: wallet.id).text == "2")
        #expect(snapshot.openings[wallet.id]?.text == "0")
        #expect(snapshot.entries.map(\.sequence) == [2, 1, 0])
    }

    @Test func repeatedClosingAccountIsRefused() throws {
        let export = try LegacyExport(data: try fixture("legacy-localized.csv"))
        #expect(throws: ImportPlanError.duplicateClosingAccount(name: "Stage cash", currency: "USD")) {
            try ImportPlanner.plan(export, options: ImportOptions(
                reportingCurrency: "USD", cutoffDay: day("2024-04-05"), rates: ["EUR": amount("1.1")]
            ))
        }
    }

    @Test func importSurvivesReopenWithExactDigits() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sixmoney-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("ledger.sqlite").path

        // Drop the repeated closing row so the localized fixture plans cleanly.
        let text = try fixtureText("legacy-localized.csv")
            .replacingOccurrences(of: "\"Stage cash\",\"0\",\"USD\"\n\"Stage cash\",\"0\",\"USD\"\n", with: "\"Stage cash\",\"0\",\"USD\"\n")
        let export = try LegacyExport(data: Data(text.utf8))
        var store: LedgerStore? = try LedgerStore(path: path, defaultCurrency: "USD")
        try store?.apply(.importBatch(try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-04-05"), rates: ["EUR": amount("1.1")]
        ))))
        store = nil

        let snapshot = try LedgerStore(path: path).snapshot
        let expense = try #require(snapshot.entries.first { $0.kind == .expense })
        #expect(expense.reportingAmount.text == "-12.3456789012345678901")
        #expect(expense.categoryAmount == Money(amount: amount("12.3456789012345678901"), currency: "USD"))
        #expect(snapshot.categoryLabel(try #require(expense.categoryID)) == "Travel (Hotels (EU))")
        let purse = try #require(snapshot.accounts.first { $0.name == "Café purse" })
        #expect(snapshot.openings[purse.id]?.text == "-114.5")
        #expect(snapshot.balance(of: purse.id).text == "-120.5")
    }

    /// A transfer inside one currency can credit less than it debits. Editing its note or its
    /// day must not quietly make the two sides equal.
    @Test func sameCurrencyTransferKeepsBothAmountsThroughUnrelatedEdits() throws {
        let export = try LegacyExport(data: exportData(
            rows: ["02.03.2024,Transfer,Stage wallet,Reserve tin,10,USD,9,USD,,\"  fee kept  \""],
            closings: ["Stage wallet,40,USD", "Reserve tin,9,USD"]
        ))
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        try store.apply(.importBatch(try ImportPlanner.plan(
            export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"))
        )))
        let wallet = try #require(store.snapshot.accounts.first { $0.name == "Stage wallet" })
        let tin = try #require(store.snapshot.accounts.first { $0.name == "Reserve tin" })
        let transfer = try #require(store.snapshot.entries.first)
        #expect(transfer.postings.map(\.amount.text) == ["-10", "9"])
        #expect(transfer.note == "  fee kept  ")

        // A new day and nothing else: both amounts and the padded note stay.
        var draft = EntryDraft(
            kind: .transfer, day: day("2024-03-01"), accountID: wallet.id, amount: amount("10"),
            counterAccountID: tin.id, note: transfer.note
        )
        try store.apply(.updateEntry(transfer.id, draft))
        var saved = try #require(store.snapshot.entry(transfer.id))
        #expect(saved.day == day("2024-03-01"))
        #expect(saved.postings.map(\.amount.text) == ["-10", "9"])
        #expect(saved.note == "  fee kept  ")
        #expect(store.snapshot.balance(of: tin.id).text == "9")
        #expect(store.snapshot.balance(of: wallet.id).text == "40")

        // A retyped note is trimmed like any new note. The amounts still stay.
        draft.note = "  bank fee  "
        try store.apply(.updateEntry(transfer.id, draft))
        saved = try #require(store.snapshot.entry(transfer.id))
        #expect(saved.note == "bank fee")
        #expect(saved.postings.map(\.amount.text) == ["-10", "9"])

        // Both amounts can be set while the transfer holds two, also the other way round.
        draft.counterAmount = amount("9.5")
        try store.apply(.updateEntry(transfer.id, draft))
        #expect(store.snapshot.balance(of: tin.id).text == "9.5")
        var reversed = draft
        (reversed.accountID, reversed.counterAccountID) = (tin.id, wallet.id)
        (reversed.amount, reversed.counterAmount) = (amount("9.5"), amount("10"))
        try store.apply(.updateEntry(transfer.id, reversed))
        #expect(store.snapshot.entry(transfer.id)?.postings.map(\.amount.text) == ["-9.5", "10"])
        try store.apply(.updateEntry(transfer.id, draft))

        // Nothing else takes two. A new transfer with them, and one sent on to a third
        // account, would credit more than they debit.
        let spare = try #require(try store.apply(.createAccount(
            AccountDraft(name: "Spare", currency: "USD", icon: "bag", color: "red")
        )))
        var uneven = draft
        uneven.counterAmount = amount("50")
        var elsewhere = uneven
        elsewhere.counterAccountID = spare
        let before = try store.changeSequence()
        #expect(throws: LedgerError.transferAmountsDiffer) { try store.apply(.recordEntry(uneven)) }
        #expect(throws: LedgerError.transferAmountsDiffer) { try store.apply(.updateEntry(transfer.id, elsewhere)) }
        #expect(try store.changeSequence() == before)
        #expect(store.snapshot.holdings(on: day("2024-03-02")).total.text == "49.5")

        // A changed amount alone moves the full sum, and the transfer then has one amount
        // like any other: it takes no second one again.
        draft.counterAmount = nil
        draft.amount = amount("20")
        try store.apply(.updateEntry(transfer.id, draft))
        #expect(store.snapshot.entry(transfer.id)?.postings.map(\.amount.text) == ["-20", "20"])
        draft.counterAmount = amount("19")
        #expect(throws: LedgerError.transferAmountsDiffer) { try store.apply(.updateEntry(transfer.id, draft)) }
        draft.counterAmount = amount("20")
        draft.note = "no fee"
        try store.apply(.updateEntry(transfer.id, draft))
        #expect(store.snapshot.entry(transfer.id)?.note == "no fee")
    }

    @Test func untouchedImportedNoteSurvivesAnAmountEdit() throws {
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        let export = try LegacyExport(data: try fixture("legacy-parser-cases.csv"))
        try store.apply(.importBatch(try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-04-03"), rates: ["EUR": amount("1.1")]
        ))))
        let padded = "  keep \"both\"\nlines  "
        let expense = try #require(store.snapshot.entries.first { $0.kind == .expense })
        #expect(expense.note == padded)

        var draft = EntryDraft(
            kind: .expense, day: expense.day, accountID: expense.accountID, amount: amount("4"),
            categoryID: expense.categoryID, note: expense.note
        )
        try store.apply(.updateEntry(expense.id, draft))
        #expect(store.snapshot.entry(expense.id)?.note == padded)
        #expect(store.snapshot.entry(expense.id)?.postings[0].amount.text == "-4")

        draft.note = padded + " "
        try store.apply(.updateEntry(expense.id, draft))
        #expect(store.snapshot.entry(expense.id)?.note == "keep \"both\"\nlines")
    }

    @Test func importKeepsTheRatesItWasValuedWith() throws {
        let store = try importedLedger()
        let receiptID = try #require(store.snapshot.entries.first?.receiptID)
        let quote = Rate(currency: "EUR", day: day("2024-03-02"), value: amount("1.25"))
        #expect(try store.receiptRates(receiptID) == [quote])
        #expect(store.snapshot.rates == [quote])

        // A new quote for the cutoff day replaces the active one. The receipt keeps the
        // quote behind its 17.50 closing value.
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-02"), value: amount("1.4")))
        #expect(store.snapshot.rate(for: "EUR", on: day("2024-03-02"))?.text == "1.4")
        #expect(try store.receiptRates(receiptID) == [quote])
        #expect(store.snapshot.reportingOpening?.cutoffValue.text == "17.5")

        try store.apply(.deleteAllData)
        #expect(try store.receiptRates(receiptID).isEmpty)
    }

    /// An export with a scheduled row: its balances, and so its rates, are dated on that
    /// later day. The quote used to value the earlier balance too, as if already in effect.
    @Test func scheduledRowDatesTheRateAfterTheBalancesItDoesNotValue() throws {
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        let export = try LegacyExport(data: try fixture("legacy-scheduled-foreign.csv"))
        let options = ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2099-03-02"), rates: ["EUR": amount("1.2")]
        )
        try store.apply(.importBatch(try ImportPlanner.plan(export, options: options)))
        let snapshot = store.snapshot
        #expect(snapshot.rates == [Rate(currency: "EUR", day: day("2099-03-02"), value: amount("1.2"))])
        let tin = try #require(snapshot.accounts.first { $0.name == "Travel tin" })

        // Before the scheduled row the account holds 10 EUR, and no quote is in effect.
        let earlier = day("2026-06-01")
        #expect(snapshot.balance(of: tin.id, through: earlier).text == "10")
        #expect(snapshot.holdings(on: earlier).missingRates == ["EUR"])
        #expect(snapshot.holdings(on: earlier).total.text == "5")
        #expect(snapshot.upcomingRate(for: "EUR", after: earlier)?.value.text == "1.2")
        // On the balance day it reconciles with the file: 20 EUR at 1,2 and 5 USD.
        #expect(snapshot.holdings(on: day("2099-03-02")).missingRates.isEmpty)
        #expect(snapshot.holdings(on: day("2099-03-02")).total.text == "29")

        // A rate for the earlier day values the earlier balance and leaves the later one alone.
        try store.apply(.setRate(currency: "EUR", day: earlier, value: amount("1.25")))
        #expect(store.snapshot.holdings(on: earlier).total.text == "17.5")
        #expect(store.snapshot.holdings(on: day("2099-03-02")).total.text == "29")
    }

    @Test func deletingAnImportedEntryMarksItsReceiptRow() throws {
        let store = try importedLedger()
        let imported = try store.changeSequence()
        let receiptID = try #require(store.snapshot.entries.first?.receiptID)
        #expect(try store.receiptRows(changedAfter: imported).isEmpty)
        let written = try store.receiptRows(changedAfter: imported - 1)
        #expect(written.map(\.ordinal) == [0, 1, 2, 3])
        #expect(written.allSatisfy { $0.outcome == .applied && $0.revision == 1 && $0.changeSequence == imported })

        // A scan from the import's sequence finds the tombstone and the receipt row together.
        let entry = try #require(store.snapshot.entries.first { $0.sourceOrdinal == 1 })
        try store.apply(.deleteEntry(entry.id))
        #expect(try store.receiptRows(changedAfter: imported) == [
            ReceiptRowChange(receiptID: receiptID, ordinal: 1, outcome: .deleted, revision: 2, changeSequence: imported + 1),
        ])
        #expect(try store.tombstones("entry") == [entry.id.uuidString.lowercased()])
    }

    /// A row set aside for a bad amount still shows that the file reaches its day.
    @Test func skippedRowStillCountsTowardTheCutoff() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "06.04.2024,Expense,Stage wallet,Props,abc,USD,1,USD,,",
                "05.04.2024,Expense,Stage wallet,Props,3,USD,3,USD,,",
                "31.02.2024,Expense,Stage wallet,Props,3,USD,3,USD,,",
            ],
            closings: ["Stage wallet,7,USD"]
        ))
        #expect(export.invalidRows.map(\.day) == [day("2024-04-06"), nil])
        let preview = ImportPlanner.preview(export)
        #expect(preview.expenseCount == 1)
        #expect(preview.firstDay == day("2024-04-05"))
        #expect(preview.lastDay == day("2024-04-06"))

        #expect(throws: ImportPlanError.rowsAfterCutoff(count: 1, latest: day("2024-04-06"))) {
            try ImportPlanner.plan(export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-04-05")))
        }
        let batch = try ImportPlanner.plan(
            export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-04-06"))
        )
        #expect(batch.entries.count == 1)
        #expect(batch.rows.map(\.outcome) == [.skippedWithError, .applied, .skippedWithError])
    }

    /// One name and one currency on both sides resolve to one account. Both legs landed on
    /// it, and the ledger then refused every later edit of the entry.
    @Test func transferToTheSameAccountIsSetAside() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "03.03.2024,Transfer,Stage wallet,Stage wallet,10,USD,9,USD,,fee",
                "02.03.2024,Transfer,Stage wallet,Stage wallet,10,USD,9,EUR,,",
            ],
            closings: ["Stage wallet,40,USD"]
        ))
        #expect(export.invalidRows.map(\.ordinal) == [0])
        #expect(export.invalidRows.first?.reason == "Transfer from an account to itself")
        #expect(export.invalidRows.first?.day == day("2024-03-03"))
        // The same name in another currency is another account.
        #expect(export.transactions.map(\.ordinal) == [1])

        let options = ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-03"), rates: ["EUR": amount("1.1")])
        var batch = try ImportPlanner.plan(export, options: options)
        #expect(batch.rows.map(\.outcome) == [.skippedWithError, .applied])
        #expect(batch.entries.count == 1)
        #expect(batch.openings.first { $0.accountID == batch.accounts[0].id }?.amount.text == "50")

        // The store checks the same thing for a batch from anywhere else.
        batch.entries[0].postings[1].accountID = batch.entries[0].postings[0].accountID
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        #expect(throws: LedgerError.invalidImport("A transfer moves money from an account to itself.")) {
            try store.apply(.importBatch(batch))
        }
        #expect(store.snapshot.acceptsImport)
    }

    /// The planner writes a zero for every transfer. The store does not take its word for it.
    @Test func transferWithAReportingAmountIsRefused() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        var batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let index = try #require(batch.entries.firstIndex { $0.kind == .transfer })
        batch.entries[index].reportingAmount = amount("10")
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        #expect(throws: LedgerError.invalidImport("A transfer carries a value in the default currency.")) {
            try store.apply(.importBatch(batch))
        }
        #expect(store.snapshot.acceptsImport)
        #expect(try store.changeSequence() == 0)
    }

    @Test func importChecksPostingDirectionsBeforeCommitting() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let store = try LedgerStore(path: ":memory:")
        for index in batch.entries.indices {
            let entry = batch.entries[index]
            for leg in entry.postings.indices {
                var broken = batch
                broken.entries[index].postings[leg].amount = entry.postings[leg].amount.negated
                #expect(throws: LedgerError.self) { try store.apply(.importBatch(broken)) }
            }
            if entry.kind != .transfer {
                var broken = batch
                broken.entries[index].reportingAmount = entry.reportingAmount.negated
                #expect(throws: LedgerError.self) { try store.apply(.importBatch(broken)) }
                broken = batch
                broken.entries[index].categoryAmount?.amount = Amount(-1)
                #expect(throws: LedgerError.self) { try store.apply(.importBatch(broken)) }
            }
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)
        try store.apply(.importBatch(batch))
        #expect(store.snapshot.entries.map(\.postings) == batch.entries.map(\.postings))
    }

    @Test func zeroOnEitherSideOfAnImportIsAllowed() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "02.03.2024,Transfer,Tin,Jar,0,USD,3,USD,,",
                "02.03.2024,Transfer,Tin,Jar,3,USD,0,USD,,",
                "02.03.2024,Income,Jar,Pay,0,USD,0,USD,,",
                "02.03.2024,Expense,Jar,Books,0,USD,0,USD,,",
            ], closings: ["Tin,1,USD", "Jar,3,USD"]
        ))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02")
        ))
        let store = try LedgerStore(path: ":memory:")
        try store.apply(.importBatch(batch))
        #expect(store.snapshot.entries.map { $0.postings.map(\.amount.text) } == [["0", "3"], ["-3", "0"], ["0"], ["0"]])
    }

    /// A rate saved in Settings has at most 15 integer and 19 fraction digits. An imported one
    /// went unchecked and could then not be saved again.
    @Test func importedRateKeepsToTheInputBounds() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        func options(_ rate: String) -> ImportOptions {
            ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount(rate)])
        }
        for rate in ["1.00000000000000000001", "1000000000000000", "1" + String(repeating: "0", count: 400)] {
            #expect(throws: ImportPlanError.rateOutOfBounds("EUR")) {
                try ImportPlanner.plan(export, options: options(rate))
            }
            #expect(throws: ImportPlanError.rateOutOfBounds("EUR")) {
                try ImportPlanner.cutoffValue(export, options: options(rate))
            }
        }
        #expect(throws: ImportPlanError.missingRate("EUR")) {
            try ImportPlanner.plan(export, options: options("0"))
        }

        // The longest rate that Settings takes imports, and Settings saves it again unchanged.
        let longest = "999999999999999.9999999999999999999"
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        var batch = try ImportPlanner.plan(export, options: options(longest))
        try store.apply(.importBatch(batch))
        try store.apply(.setRate(currency: "EUR", day: day("2024-03-02"), value: amount(longest)))

        // The store refuses a longer one in a batch built some other way.
        batch.rates[0].value = amount("1.00000000000000000001")
        let other = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        #expect(throws: LedgerError.invalidImport("An exchange rate cannot be used.")) {
            try other.apply(.importBatch(batch))
        }
    }

    /// An account that only transactions name is imported archived at zero. The preview has
    /// to say so, most of all for a file with no closing balances at all.
    @Test func previewNamesAccountsWithoutAClosingBalance() throws {
        let rows = [
            "03.03.2024,Transfer,Stage wallet,Reserve tin,10,USD,9,EUR,,",
            "02.03.2024,Expense,Prop box,Props,3,USD,3,USD,,",
            "01.03.2024,Income,Stage wallet,Tickets,5,EUR,5,EUR,,",
            "01.03.2024,Expense,Prop box,Props,abc,GBP,1,GBP,,",
        ]
        let export = try LegacyExport(data: exportData(rows: rows, closings: ["Stage wallet,40,USD", "Idle jar,1,USD"]))
        let preview = ImportPlanner.preview(export)
        #expect(preview.closingCount == 2)
        // In the order they first appear. The same name in another currency is another
        // account, and a row that is set aside creates none.
        #expect(preview.unlistedAccounts == [
            .init(name: "Reserve tin", currency: "EUR"), .init(name: "Prop box", currency: "USD"),
            .init(name: "Stage wallet", currency: "EUR"),
        ])

        // They are the accounts the plan archives at zero.
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-03"), rates: ["EUR": amount("1.1")]
        ))
        let archived = batch.accounts.filter(\.isArchived)
        #expect(archived.map { ImportPreview.UnlistedAccount(name: $0.name, currency: $0.currency) } == preview.unlistedAccounts)
        #expect(archived.allSatisfy { account in batch.openings.first { $0.accountID == account.id }?.amount.isZero == true })
        #expect(batch.accounts.filter { !$0.isArchived }.map(\.name) == ["Stage wallet", "Idle jar"])

        // With no closing table, every account is one of them.
        let headless = try LegacyExport(data: Data(("DATE,TYPE,FROM ACCOUNT,TO ACCOUNT / TO CATEGORY,AMOUNT,CURRENCY,AMOUNT 2,CURRENCY 2,TAGS,NOTES\n" + rows.joined(separator: "\n") + "\n").utf8))
        let all = ImportPlanner.preview(headless)
        #expect(all.closingCount == 0)
        #expect(all.unlistedAccounts.map(\.name) == ["Stage wallet", "Reserve tin", "Prop box", "Stage wallet"])
        #expect(ImportPlanner.preview(try LegacyExport(data: try fixture("legacy-ledger.csv"))).unlistedAccounts.isEmpty)
        #expect(ImportPlanner.preview(try LegacyExport(data: try fixture("legacy-unlisted.csv"))).unlistedAccounts
            == [.init(name: "Loan box", currency: "USD")])
    }

    /// One 5 USD expense and no closing table. The account opened at zero, while the recorded
    /// balance opened at +5 so as to end at a zero that no file had stated.
    @Test func fileWithoutClosingBalancesOpensTheRecordedBalanceAtZero() throws {
        let header = "DATE,TYPE,FROM ACCOUNT,TO ACCOUNT / TO CATEGORY,AMOUNT,CURRENCY,AMOUNT 2,CURRENCY 2,TAGS,NOTES\n"
        let row = "02.03.2024,Expense,Jar,Props,5,USD,5,USD,,"
        let export = try LegacyExport(data: Data((header + row + "\n").utf8))
        let options = ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"))
        #expect(try ImportPlanner.cutoffValue(export, options: options) == nil)
        let batch = try ImportPlanner.plan(export, options: options)
        #expect(batch.reportingOpening == nil)
        #expect(batch.openings.map(\.amount.text) == ["0"])

        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        try store.apply(.importBatch(batch))
        let jar = try #require(store.snapshot.accounts.first)
        #expect(jar.isArchived)
        #expect(store.snapshot.reportingOpening == nil)
        // The account and the recorded balance tell one story: from nothing to 5 spent.
        for scope in [ReportScope.all, .account(jar.id)] {
            let summary = store.snapshot.summary(of: .allTime, scope: scope, settings: settings)
            #expect(summary.starting.isZero)
            #expect(summary.ending.text == "-5")
        }
        // The receipt still marks the ledger as imported.
        #expect(!store.snapshot.acceptsImport)

        let fixed = try LegacyExport(data: try fixture("legacy-no-closings.csv"))
        #expect(try ImportPlanner.plan(fixed, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-05-02")
        )).reportingOpening == nil)

        // A closing table states the value to work back from, also when it states zero.
        for (closing, opening) in [("7", "12"), ("0", "5")] {
            let listed = try LegacyExport(data: exportData(rows: [row], closings: ["Jar,\(closing),USD"]))
            #expect(try ImportPlanner.cutoffValue(listed, options: options)?.text == closing)
            let anchored = try ImportPlanner.plan(listed, options: options)
            #expect(anchored.reportingOpening?.amount.text == opening)
            #expect(anchored.reportingOpening?.cutoffValue.text == closing)
            #expect(anchored.openings.map(\.amount.text) == [opening])
        }
    }

    /// The planner refuses rows dated after the balance day. The batch it returns has public
    /// fields, and with its day moved to before an expense it used to commit all the same.
    @Test func plannedBatchCannotBeMovedToBeforeItsEntries() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        var batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        try batch.validate()
        batch.cutoffDay = day("2024-03-01")
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        #expect(throws: LedgerError.invalidImport("An entry is dated after the day of the closing balances.")) {
            try store.apply(.importBatch(batch))
        }
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)
    }

    /// The planner refuses a cutoff before the day of a row it sets aside. The same batch
    /// with its cutoff moved back was committed: a skipped row carried no day to check.
    @Test func skippedRowKeepsItsDayForTheStoreToCheck() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "03.03.2024,Expense,Stage wallet,Props,abc,USD,1,USD,,",
                "02.03.2024,Expense,Stage wallet,Props,3,USD,3,USD,,",
                "31.02.2024,Expense,Stage wallet,Props,3,USD,3,USD,,",
            ],
            closings: ["Stage wallet,7,USD"]
        ))
        let batch = try ImportPlanner.plan(
            export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-03"))
        )
        #expect(batch.rows.map(\.outcome) == [.skippedWithError, .applied, .skippedWithError])
        #expect(batch.rows.map(\.day) == [day("2024-03-03"), day("2024-03-02"), nil])

        // Everything dated moves to March 2 with the cutoff. The entry is within it, the
        // opening still reaches the closing balance, and only the skipped row is later.
        var moved = batch
        moved.cutoffDay = day("2024-03-02")
        moved.reportingOpening?.cutoffDay = day("2024-03-02")
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        #expect(throws: LedgerError.invalidImport("A file row is dated after the day of the closing balances.")) {
            try store.apply(.importBatch(moved))
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)

        // The skipped row keeps its source, which still reads March 3. With the day taken
        // off the row, the earlier cutoff had nothing left to check and the batch went in.
        #expect(batch.rows[0].source.first == "03.03.2024")
        let unsourced = "A file row does not carry the day of its date field."
        var cleared = moved
        cleared.rows[0].day = nil
        var redated = moved
        redated.rows[0].day = day("2024-03-02")
        // Nor does an applied row take another day than its source, or one its source lacks.
        var shifted = batch
        shifted.rows[1].day = day("2024-03-01")
        shifted.entries[0].day = day("2024-03-01")
        var invented = batch
        invented.rows[2].day = day("2024-03-01")
        for broken in [cleared, redated, shifted, invented] {
            #expect(throws: LedgerError.invalidImport(unsourced)) { try store.apply(.importBatch(broken)) }
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)

        // A row with no readable date holds the cutoff to nothing, and the batch as planned
        // goes in.
        try store.apply(.importBatch(batch))
        #expect(store.snapshot.entries.count == 1)
        #expect(try store.receiptRows(changedAfter: 0).count == 3)
    }

    /// A batch is a value with public fields. One with an opening of 1 beside a closing
    /// balance of 10 was committed, and the receipt then recorded a balance that the ledger
    /// did not have on that day.
    @Test func batchReachesTheClosingBalancesItRecords() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        try batch.validate()
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        func refused(_ reason: String, _ change: (inout ImportBatch) -> Void) {
            var broken = batch
            change(&broken)
            #expect(throws: LedgerError.invalidImport(reason)) { try store.apply(.importBatch(broken)) }
        }
        let envelope = try #require(batch.accounts.first { $0.name == "Envelope USD" }).id
        let opening = try #require(batch.openings.firstIndex { $0.accountID == envelope })
        let closing = try #require(batch.closings.firstIndex { $0.accountID == envelope })
        let income = try #require(batch.entries.firstIndex { $0.kind == .income })
        #expect(batch.openings[opening].amount.isZero)
        #expect(batch.closings[closing].balance == amount("10"))
        #expect(batch.reportingOpening?.amount == amount("6.5"))
        #expect(batch.reportingOpening?.cutoffValue == amount("17.5"))

        // Each account: its opening and its postings make its closing balance.
        let short = "An account does not reach its closing balance."
        refused(short) { $0.openings[opening].amount = amount("1") }
        refused(short) { $0.closings[closing].balance = amount("15") }
        // An entry from a file row is held to that row's own amount before the balance is.
        refused("An entry made from a file row does not carry the type, the amounts and the currencies that row records.") {
            $0.entries[income].postings[0].amount = amount("21")
        }
        // An entry that no row accounts for moves its account past the balance.
        refused(short) {
            $0.entries.append(Entry(
                id: UUID(), day: day("2024-03-02"), sequence: $0.entries.count, kind: .adjustment,
                postings: [Posting(accountID: envelope, amount: amount("1"))], reportingAmount: amount("1"),
                origin: .funding
            ))
        }
        refused("A closing balance has no opening balance to work back to.") { $0.openings.remove(at: opening) }
        let stray = "A closing balance has no account of its own."
        refused(stray) { $0.closings[closing].accountID = UUID() }
        refused(stray) { $0.closings[closing].currency = "EUR" }
        refused(stray) { $0.closings.append($0.closings[closing]) }

        // All accounts: the opening value and what the entries add make the cutoff value.
        let unequal = "The opening value and the entries do not make the value of the closing balances."
        // An entry from a file row is held to that row's own value before the total is.
        refused("An income or expense from the file is not valued at the amount the file records or at the import's rate.") {
            $0.entries[income].reportingAmount = amount("25")
        }
        refused(unequal) { $0.reportingOpening?.amount = amount("1") }
        refused(unequal) { $0.reportingOpening?.cutoffValue = amount("20") }
        // And the cutoff value is the closing balances at the batch's own rates.
        let unvalued = "The closing balances are not worth what the opening value was worked out from."
        func shifted(_ batch: inout ImportBatch) {
            batch.reportingOpening?.amount = amount("7.5")
            batch.reportingOpening?.cutoffValue = amount("18.5")
        }
        refused(unvalued, shifted)
        refused(unvalued) { $0.rates[0].value = amount("2") }
        refused(unvalued) { $0.rates = [] }
        // A total that was supplied has no rates to be checked against.
        var supplied = batch
        shifted(&supplied)
        supplied.reportingOpening?.method = .total
        try supplied.validate()

        // Closing balances come with the opening value. Without it the batch was committed,
        // and the recorded balance ended March 2 at 11 USD beside holdings of 17.50.
        refused("The closing balances have no opening value in the default currency.") {
            $0.reportingOpening = nil
        }
        // A value said to be of closing balances needs them. The rates were not looked at
        // when the batch had none.
        var unlisted = batch
        unlisted.closings = []
        #expect(throws: LedgerError.invalidImport("The opening value is worked out from closing balances, and the import has none.")) {
            try unlisted.validate()
        }
        unlisted.reportingOpening = nil
        try unlisted.validate()

        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)
        try store.apply(.importBatch(batch))
        for closing in batch.closings {
            #expect(store.snapshot.balance(of: closing.accountID, through: batch.cutoffDay) == closing.balance)
        }
        #expect(store.snapshot.holdings(on: batch.cutoffDay).total == amount("17.5"))
        // The recorded balance ends the cutoff day at what the accounts hold.
        #expect(store.snapshot.summary(of: .allTime, scope: .all, settings: settings).ending == amount("17.5"))
    }

    /// Deleting an imported entry marks the receipt row that names it. A batch whose applied
    /// row named another entry was committed, so that row stayed applied beside the
    /// tombstone of the entry made from it.
    @Test func appliedRowsAndTheirEntriesNameEachOther() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        func refused(_ reason: String, _ change: (inout ImportBatch) -> Void) {
            var broken = batch
            change(&broken)
            #expect(throws: LedgerError.invalidImport(reason)) { try store.apply(.importBatch(broken)) }
        }
        #expect(batch.rows.map(\.outcome) == [.applied, .applied, .applied, .applied])
        #expect(batch.rows.map(\.day) == [day("2024-03-02"), day("2024-03-02"), day("2024-03-02"), day("2024-03-01")])
        let income = try #require(batch.entries.firstIndex { $0.kind == .income })
        #expect(batch.rows[3].entryID == batch.entries[income].id)

        let mismatch = "An applied file row does not match the entry made from it."
        refused(mismatch) { $0.rows[0].entryID = UUID() }
        refused(mismatch) { $0.rows[0].entryID = nil }
        // Another entry of the same batch, once in place of its own and once beside it.
        refused(mismatch) { ($0.rows[0].entryID, $0.rows[3].entryID) = ($0.rows[3].entryID, $0.rows[0].entryID) }
        refused(mismatch) { $0.rows[0].entryID = $0.rows[1].entryID }
        refused(mismatch) { $0.entries[income].day = day("2024-02-29") }
        refused(mismatch) { $0.entries[income].sourceOrdinal = 0 }
        refused(mismatch) { $0.entries[income].receiptID = UUID() }
        refused(mismatch) { $0.entries[income].receiptID = nil }
        refused("A skipped file row names an entry.") { $0.rows[3].outcome = .skippedWithError }
        refused("A file row is marked as deleted before it is imported.") { $0.rows[3].outcome = .deleted }
        let unclaimed = "An entry names a file row that is not its own."
        refused(unclaimed) { $0.rows.remove(at: 3) }
        refused(unclaimed) {
            $0.rows[3].outcome = .skippedWithError
            $0.rows[3].entryID = nil
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)

        // As planned, each deletion marks the row its entry came from.
        try store.apply(.importBatch(batch))
        try store.apply(.deleteEntry(batch.entries[income].id))
        #expect(try store.receiptRows(changedAfter: 0).map(\.outcome) == [.applied, .applied, .applied, .deleted])
    }

    /// A receipt row is known by its ordinal, the place of its record among the file's
    /// transactions, counted from zero. A row and its entry that both said -2 agreed with
    /// each other, so the batch was committed, and the receipt then named a record the
    /// file does not have under IDs that were derived from ordinal zero.
    @Test func fileRowsAreNumberedFromZeroWithoutAGap() throws {
        let numbering = "The file rows are not numbered from zero, each with a number of its own."
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        func refused(_ batch: ImportBatch, _ change: (inout ImportBatch) -> Void) {
            var broken = batch
            change(&broken)
            #expect(throws: LedgerError.invalidImport(numbering)) { try broken.validate() }
            #expect(throws: LedgerError.invalidImport(numbering)) { try store.apply(.importBatch(broken)) }
        }

        // One row and the entry made from it.
        let single = try ImportPlanner.plan(
            try LegacyExport(data: exportData(
                rows: ["02.03.2024,Expense,Stage wallet,Props,3,USD,3,USD,,"], closings: ["Stage wallet,7,USD"]
            )),
            options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"))
        )
        #expect(single.rows.map(\.ordinal) == [0])
        #expect(single.entries.map(\.sourceOrdinal) == [0])
        for ordinal in [-2, -1, 1, Int.max, Int.min] {
            refused(single) {
                $0.rows[0].ordinal = ordinal
                $0.entries[0].sourceOrdinal = ordinal
            }
        }

        // Rows that were set aside are records of the file too, and count.
        let mixed = try ImportPlanner.plan(
            try LegacyExport(data: exportData(
                rows: [
                    "02.03.2024,Expense,Stage wallet,Props,abc,USD,1,USD,,",
                    "02.03.2024,Expense,Stage wallet,Props,3,USD,3,USD,,",
                    "31.02.2024,Expense,Stage wallet,Props,3,USD,3,USD,,",
                ],
                closings: ["Stage wallet,7,USD"]
            )),
            options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"))
        )
        #expect(mixed.rows.map(\.ordinal) == [0, 1, 2])
        #expect(mixed.rows.map(\.outcome) == [.skippedWithError, .applied, .skippedWithError])
        // A skipped row outside the file, one that repeats the applied row's number, and a
        // gap where a skipped row was left out.
        refused(mixed) { $0.rows[2].ordinal = 3 }
        refused(mixed) { $0.rows[0].ordinal = -1 }
        refused(mixed) { $0.rows[0].ordinal = 1 }
        refused(mixed) { $0.rows[2].ordinal = 0 }
        refused(mixed) { $0.rows.remove(at: 0) }
        // The applied row and its entry moved together to a number no record has.
        refused(mixed) {
            $0.rows[1].ordinal = 5
            $0.entries[0].sourceOrdinal = 5
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)

        // The rows are told apart by their number, not by where they stand in the batch.
        var reordered = mixed
        reordered.rows.reverse()
        try reordered.validate()
        try store.apply(.importBatch(reordered))
        #expect(try store.receiptRows(changedAfter: 0).map(\.ordinal) == [0, 1, 2])
        #expect(try store.receiptRows(changedAfter: 0).map(\.outcome) == [.skippedWithError, .applied, .skippedWithError])
    }

    /// The IDs of a receipt row and of the entry made from it are worked out from the file's
    /// digest and the row's ordinal. The first and the fourth row of the fictional ledger
    /// took each other's ordinal, and their entries with them, under the IDs they had. Each
    /// ordinal was still used once and every row still agreed with its entry, so the batch
    /// was committed, and deleting the income of the file's fourth record marked the
    /// receipt's first row.
    @Test func rowsAndTheirEntriesCarryTheIDsOfTheirOrdinals() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        func refused(_ reason: String, _ change: (inout ImportBatch) -> Void) {
            var broken = batch
            change(&broken)
            #expect(throws: LedgerError.invalidImport(reason)) { try broken.validate() }
            #expect(throws: LedgerError.invalidImport(reason)) { try store.apply(.importBatch(broken)) }
        }
        func rowID(_ ordinal: Int) -> UUID {
            ImportIdentity.recordID(tag: "receipt-row", fileDigest: batch.fileDigest, key: ["\(ordinal)"])
        }
        func entryID(_ ordinal: Int) -> UUID {
            ImportIdentity.recordID(tag: "transaction", fileDigest: batch.fileDigest, key: ["\(ordinal)"])
        }
        // As planned, every row and every entry has the ID of its own ordinal.
        #expect(batch.rows.map(\.ordinal) == [0, 1, 2, 3])
        #expect(batch.rows.map(\.id) == (0...3).map(rowID))
        #expect(batch.rows.map(\.entryID) == (0...3).map(entryID))
        let income = try #require(batch.entries.firstIndex { $0.kind == .income })
        let first = try #require(batch.entries.firstIndex { $0.sourceOrdinal == 0 })
        #expect(batch.entries[income].sourceOrdinal == 3)

        let rowNumber = "A file row does not carry the ID of its number in the file."
        let entryNumber = "An entry made from a file row does not carry the ID of that row's number in the file."
        /// The first and the fourth row take each other's ordinal.
        func exchangeOrdinals(_ batch: inout ImportBatch) {
            (batch.rows[0].ordinal, batch.rows[3].ordinal) = (3, 0)
        }
        // With the entries left as they were, neither row has the ID of its number.
        refused(rowNumber, exchangeOrdinals)
        // With the entries taken along, every row agrees with its entry again.
        refused(rowNumber) {
            exchangeOrdinals(&$0)
            ($0.entries[first].sourceOrdinal, $0.entries[income].sourceOrdinal) = (3, 0)
        }
        // With the rows' IDs exchanged as well, the entries still have the IDs of the
        // records they were made from.
        refused(entryNumber) {
            exchangeOrdinals(&$0)
            ($0.entries[first].sourceOrdinal, $0.entries[income].sourceOrdinal) = (3, 0)
            ($0.rows[0].id, $0.rows[3].id) = ($0.rows[3].id, $0.rows[0].id)
        }
        // An ID of another file, of no file, and of another row of this one.
        refused(rowNumber) {
            $0.rows[1].id = ImportIdentity.recordID(tag: "receipt-row", fileDigest: "00", key: ["1"])
        }
        refused(rowNumber) { $0.rows[1].id = UUID() }
        refused(rowNumber) { ($0.rows[1].id, $0.rows[2].id) = ($0.rows[2].id, $0.rows[1].id) }
        // An entry under an ID of its own making, with its row naming it.
        refused(entryNumber) {
            let id = UUID()
            $0.entries[income].id = id
            $0.rows[3].entryID = id
        }
        // A batch moved to another digest whole: its IDs are still those of the first file.
        refused(rowNumber) { $0.fileDigest = String(repeating: "0", count: 64) }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)

        // A row that was set aside has the ID of its number too.
        let mixed = try ImportPlanner.plan(
            try LegacyExport(data: exportData(
                rows: [
                    "02.03.2024,Expense,Stage wallet,Props,abc,USD,1,USD,,",
                    "02.03.2024,Expense,Stage wallet,Props,3,USD,3,USD,,",
                ],
                closings: ["Stage wallet,7,USD"]
            )),
            options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"))
        )
        #expect(mixed.rows.map(\.outcome) == [.skippedWithError, .applied])
        var skipped = mixed
        skipped.rows[0].id = UUID()
        #expect(throws: LedgerError.invalidImport(rowNumber)) { try store.apply(.importBatch(skipped)) }
        try mixed.validate()

        // As planned, the deletion marks the row of the record the income was read from.
        try store.apply(.importBatch(batch))
        try store.apply(.deleteEntry(batch.entries[income].id))
        let rows = try store.receiptRows(changedAfter: 0)
        #expect(rows.map(\.ordinal) == [0, 1, 2, 3])
        #expect(rows.map(\.outcome) == [.applied, .applied, .applied, .deleted])
    }

    /// A closing row is a record of the file's balance table. The store checked that each
    /// account reaches its balance, and not that the row is one the file reader takes: a
    /// batch with a closing row numbered -1 was committed, and so was one without a name,
    /// and one with a balance of more digits than any amount may have, once its opening was
    /// moved along with it.
    @Test func closingRowsAreOnesTheFileReaderTakes() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        func refused(_ reason: String, _ change: (inout ImportBatch) -> Void) {
            var broken = batch
            change(&broken)
            #expect(throws: LedgerError.invalidImport(reason)) { try broken.validate() }
            #expect(throws: LedgerError.invalidImport(reason)) { try store.apply(.importBatch(broken)) }
        }
        #expect(batch.closings.map(\.ordinal) == [0, 1])
        #expect(batch.closings.map(\.name) == ["Pocket EUR", "Envelope USD"])

        let numbering = "The closing balances are not numbered from zero, each with a number of its own."
        for ordinal in [-1, 2, Int.max, Int.min] {
            refused(numbering) { $0.closings[0].ordinal = ordinal }
        }
        refused(numbering) { $0.closings[1].ordinal = 0 }
        refused(numbering) { $0.closings[0].ordinal = 1 }
        refused("A closing balance names no account.") { $0.closings[0].name = "" }

        // A balance of sixteen digits before the point, and one of twenty after it. Each is
        // matched by its opening, and by the opening value where the total moves with it.
        let envelope = try #require(batch.closings.firstIndex { $0.currency == "USD" })
        let opening = try #require(batch.openings.firstIndex { $0.accountID == batch.closings[envelope].accountID })
        let balance = batch.closings[envelope].balance
        for longer in [amount("1000000000000000"), amount("0.00000000000000000001")] {
            #expect(!(balance + longer).isWithinInputBounds)
            var reconciled = batch
            reconciled.closings[envelope].balance += longer
            reconciled.openings[opening].amount += longer
            reconciled.reportingOpening?.amount += longer
            reconciled.reportingOpening?.cutoffValue += longer
            #expect(throws: LedgerError.invalidImport("A closing balance has too many digits.")) {
                try reconciled.validate()
            }
            #expect(throws: LedgerError.invalidImport("A closing balance has too many digits.")) {
                try store.apply(.importBatch(reconciled))
            }
            // Within the limits, the same change of balance and openings is a sound batch.
            var smaller = batch
            smaller.closings[envelope].balance += amount("1")
            smaller.openings[opening].amount += amount("1")
            smaller.reportingOpening?.amount += amount("1")
            smaller.reportingOpening?.cutoffValue += amount("1")
            try smaller.validate()
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)

        // The rows are told apart by their number, not by where they stand in the batch,
        // and a balance below zero is one the file reader takes.
        var reordered = batch
        reordered.closings.reverse()
        try reordered.validate()
        var overdrawn = batch
        overdrawn.closings[envelope].balance -= amount("25")
        overdrawn.openings[opening].amount -= amount("25")
        overdrawn.reportingOpening?.amount -= amount("25")
        overdrawn.reportingOpening?.cutoffValue -= amount("25")
        #expect(overdrawn.closings[envelope].balance == amount("-15"))
        try overdrawn.validate()
        try store.apply(.importBatch(reordered))
        #expect(store.snapshot.accounts.map(\.name) == ["Pocket EUR", "Envelope USD"])
    }

    /// A category made by hand needs a name. A batch brought one without, and the ledger
    /// kept it: a change of its icon repeats the stored name and is saved as it is.
    @Test func importedCategoryNeedsAName() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        #expect(batch.categories.count == 3)
        for index in batch.categories.indices {
            var unnamed = batch
            unnamed.categories[index].name = ""
            #expect(throws: LedgerError.emptyName) { try unnamed.validate() }
            #expect(throws: LedgerError.emptyName) { try store.apply(.importBatch(unnamed)) }
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(store.snapshot.categories.isEmpty)

        // A name the file has is kept as the file has it, the space around it included.
        var padded = batch
        padded.categories[0].name = " "
        try padded.validate()
        try store.apply(.importBatch(batch))
        #expect(store.snapshot.categories.allSatisfy { !$0.name.isEmpty })
    }

    /// The CSV grammar takes a zero amount, and the ledger asked for more than zero on every
    /// later save, so such an entry could not even have its note changed.
    @Test func importedZeroAmountsSurviveUnrelatedEdits() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "02.03.2024,Transfer,Stage wallet,Reserve tin,2,USD,0,USD,,",
                "02.03.2024,Expense,Stage wallet,Props,0,USD,0,USD,,",
            ],
            closings: ["Stage wallet,40,USD", "Reserve tin,9,USD"]
        ))
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        try store.apply(.importBatch(try ImportPlanner.plan(
            export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"))
        )))
        let wallet = try #require(store.snapshot.accounts.first { $0.name == "Stage wallet" })
        let tin = try #require(store.snapshot.accounts.first { $0.name == "Reserve tin" })
        let transfer = try #require(store.snapshot.entries.first { $0.kind == .transfer })
        let expense = try #require(store.snapshot.entries.first { $0.kind == .expense })
        #expect(transfer.postings.map(\.amount.text) == ["-2", "0"])

        // A new day and note, with the amounts as the entry form sends them back.
        var draft = EntryDraft(
            kind: .transfer, day: day("2024-03-01"), accountID: wallet.id, amount: amount("2"),
            counterAccountID: tin.id, counterAmount: .zero, note: "nothing arrived"
        )
        try store.apply(.updateEntry(transfer.id, draft))
        var saved = try #require(store.snapshot.entry(transfer.id))
        #expect(saved.day == day("2024-03-01"))
        #expect(saved.note == "nothing arrived")
        #expect(saved.postings == transfer.postings)
        #expect(store.snapshot.balance(of: tin.id).text == "9")

        var expenseDraft = EntryDraft(
            kind: .expense, day: day("2024-03-01"), accountID: wallet.id, amount: .zero,
            categoryID: expense.categoryID, note: "free sample"
        )
        try store.apply(.updateEntry(expense.id, expenseDraft))
        saved = try #require(store.snapshot.entry(expense.id))
        #expect(saved.note == "free sample")
        #expect(saved.postings == expense.postings)
        #expect(saved.categoryAmount == Money(amount: .zero, currency: "USD"))

        // A changed movement is a new one and needs real amounts on both sides.
        draft.amount = amount("3")
        #expect(throws: LedgerError.counterAmountRequired) {
            try store.apply(.updateEntry(transfer.id, draft))
        }
        expenseDraft.accountID = tin.id
        #expect(throws: LedgerError.amountNotPositive) {
            try store.apply(.updateEntry(expense.id, expenseDraft))
        }
        #expect(throws: LedgerError.amountNotPositive) {
            try store.apply(.recordEntry(expenseDraft))
        }
        draft.counterAmount = amount("3")
        try store.apply(.updateEntry(transfer.id, draft))
        #expect(store.snapshot.entry(transfer.id)?.postings.map(\.amount.text) == ["-3", "3"])
    }

    /// Expenses of 10 and 30 USD on two days had their values exchanged in a planned batch.
    /// Together they are worth the same, so the total still agreed and the batch was
    /// committed: March 1 then reported 30 spent and March 2 reported 10.
    @Test func eachImportedRowIsWorthWhatTheFileRecords() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "01.03.2024,Expense,Stage wallet,Props,10,USD,10,USD,,",
                "02.03.2024,Expense,Stage wallet,Props,30,USD,30,USD,,",
                // Paid in euros and recorded in dollars on the category side: 9 USD, not 8 EUR at a rate.
                "01.03.2024,Expense,Euro purse,Props,8,EUR,9,USD,,",
                // Euros on both sides: 4 EUR at the import's rate of 1.25.
                "02.03.2024,Income,Euro purse,Fees,4,EUR,4,EUR,,",
                // Paid in dollars and recorded in euros: the dollars count.
                "02.03.2024,Expense,Stage wallet,Props,7,USD,6,EUR,,",
                "02.03.2024,Expense,Stage wallet,Props,0,USD,0,USD,,",
            ],
            closings: ["Stage wallet,60,USD", "Euro purse,20,EUR"]
        ))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        try batch.validate()
        func index(_ ordinal: Int) throws -> Int {
            try #require(batch.entries.firstIndex { $0.sourceOrdinal == ordinal })
        }
        #expect(try (0...5).map { batch.entries[try index($0)].reportingAmount.text } == ["-10", "-30", "-9", "5", "-7", "0"])

        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        let unvalued = "An income or expense from the file is not valued at the amount the file records or at the import's rate."
        func refused(_ change: (inout ImportBatch) throws -> Void) rethrows {
            var broken = batch
            try change(&broken)
            #expect(throws: LedgerError.invalidImport(unvalued)) { try store.apply(.importBatch(broken)) }
        }
        // The two values exchanged: every total is as it was.
        let (first, second) = (try index(0), try index(1))
        try refused { broken in
            broken.entries[first].reportingAmount = batch.entries[second].reportingAmount
            broken.entries[second].reportingAmount = batch.entries[first].reportingAmount
            #expect(broken.entries.reduce(Amount.zero) { $0 + $1.reportingAmount } == batch.entries.reduce(Amount.zero) { $0 + $1.reportingAmount })
        }
        // Value moved from one row to another in part, or a sign turned on a pair.
        try refused { broken in
            broken.entries[first].reportingAmount = amount("-11")
            broken.entries[second].reportingAmount = amount("-29")
        }
        // The euro rows: valued at the account side where the file records dollars, at
        // another rate, or with the amounts of the two sides exchanged.
        let (recorded, converted, paid) = (try index(2), try index(3), try index(4))
        try refused { broken in
            broken.entries[recorded].reportingAmount = amount("-10")
            broken.entries[converted].reportingAmount = amount("6")
        }
        try refused { broken in
            broken.entries[paid].reportingAmount = amount("-7.5")
            broken.entries[second].reportingAmount = amount("-29.5")
        }
        // Euros on both sides need the batch's rate, and a batch without one values nothing.
        try refused { $0.rates = [] }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)

        // As planned, the batch goes in, and each day reports what was spent on it.
        try store.apply(.importBatch(batch))
        func spent(on date: String) -> [String] {
            store.snapshot.entries.filter { $0.day == day(date) && $0.kind == .expense }
                .sorted { $0.sourceOrdinal! < $1.sourceOrdinal! }.map(\.reportingAmount.text)
        }
        #expect(spent(on: "2024-03-01") == ["-10", "-9"])
        #expect(spent(on: "2024-03-02") == ["-30", "-7", "0"])
    }

    /// The check of each row's value read the amounts off the entry, and those are fields of
    /// the batch like the value itself. Expenses of 10 and 30 USD had their category-side
    /// amounts exchanged along with their values, and the batch was committed: March 1
    /// reported 30 spent beside a receipt row that records 10.
    @Test func importedEntryMovesWhatItsFileRowRecords() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "01.03.2024,Expense,Stage wallet,Props,10,USD,10,USD,,",
                "02.03.2024,Expense,Stage wallet,Props,30,USD,30,USD,,",
                "01.03.2024,Transfer,Stage wallet,Reserve tin,5,USD,5,USD,,",
                "02.03.2024,Transfer,Stage wallet,Reserve tin,8,USD,8,USD,,",
                "02.03.2024,Income,Stage wallet,Fees,10,USD,10,USD,,",
                // Paid in euros and recorded in dollars on the category side.
                "01.03.2024,Expense,Euro purse,Props,8,EUR,9,USD,,",
                // The decoder reads a Russian type, a lowercase code and a trailing zero. The
                // check reads the kept fields the same way.
                "02.03.2024,Расход,Stage wallet,Props,7.50,usd,7.5,USD,,",
            ],
            closings: ["Stage wallet,60,USD", "Reserve tin,13,USD", "Euro purse,20,EUR"]
        ))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        try batch.validate()
        func index(_ ordinal: Int) throws -> Int {
            try #require(batch.entries.firstIndex { $0.sourceOrdinal == ordinal })
        }

        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        let unrecorded = "An entry made from a file row does not carry the type, the amounts and the currencies that row records."
        func refused(_ change: (inout ImportBatch) throws -> Void) rethrows {
            var broken = batch
            try change(&broken)
            #expect(throws: LedgerError.invalidImport(unrecorded)) { try store.apply(.importBatch(broken)) }
        }
        func exchange<Value>(_ field: WritableKeyPath<Entry, Value>, _ one: Int, _ other: Int, in batch: inout ImportBatch) {
            let held = batch.entries[one][keyPath: field]
            batch.entries[one][keyPath: field] = batch.entries[other][keyPath: field]
            batch.entries[other][keyPath: field] = held
        }

        // The category side and the value exchanged. The postings stay, so each account
        // still reaches its balance, and each value is the category-side amount beside it.
        let (first, second) = (try index(0), try index(1))
        try refused { broken in
            exchange(\.categoryAmount, first, second, in: &broken)
            exchange(\.reportingAmount, first, second, in: &broken)
        }
        // All three exchanged: the two entries agree with themselves and with every total.
        try refused { broken in
            exchange(\.postings, first, second, in: &broken)
            exchange(\.categoryAmount, first, second, in: &broken)
            exchange(\.reportingAmount, first, second, in: &broken)
        }
        // Two transfers between the same accounts with their amounts exchanged: the tin
        // holds 8 at the end of March 1 where the file says 5.
        let (early, late) = (try index(2), try index(3))
        try refused { exchange(\.postings, early, late, in: &$0) }
        // An expense and income of 10 on one account exchange their types, and with them
        // their categories, signs and values.
        let income = try index(4)
        try refused { broken in
            exchange(\.kind, first, income, in: &broken)
            exchange(\.categoryID, first, income, in: &broken)
            exchange(\.postings, first, income, in: &broken)
            exchange(\.reportingAmount, first, income, in: &broken)
        }
        // The dollars the file records on the category side are dropped, and the euros are
        // valued at the rate instead: 10 where the file says 9, made up for in the opening.
        let recorded = try index(5)
        try refused { broken in
            broken.entries[recorded].categoryAmount = nil
            broken.entries[recorded].reportingAmount = amount("-10")
            broken.reportingOpening?.amount += amount("1")
        }
        // The 10 dollars leave the euro purse as 10 euros. Both openings make up for it.
        let purse = try #require(batch.accounts.first { $0.name == "Euro purse" }).id
        let wallet = try #require(batch.accounts.first { $0.name == "Stage wallet" }).id
        try refused { broken in
            broken.entries[first].postings[0].accountID = purse
            for index in broken.openings.indices {
                if broken.openings[index].accountID == purse { broken.openings[index].amount += amount("10") }
                if broken.openings[index].accountID == wallet { broken.openings[index].amount -= amount("10") }
            }
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)

        // As planned, the batch goes in, and each day reports what the file records for it.
        try store.apply(.importBatch(batch))
        func spent(on date: String) -> [String] {
            store.snapshot.entries.filter { $0.day == day(date) && $0.kind == .expense }
                .sorted { $0.sourceOrdinal! < $1.sourceOrdinal! }.map(\.reportingAmount.text)
        }
        #expect(spent(on: "2024-03-01") == ["-10", "-9"])
        #expect(spent(on: "2024-03-02") == ["-30", "-7.5"])
        let tin = try #require(batch.accounts.first { $0.name == "Reserve tin" }).id
        #expect(store.snapshot.balance(of: tin, through: day("2024-03-01")).text == "5")
    }

    /// The check that holds an entry to its file row read the row's kept fields with less
    /// than the file decoder asks for. A row whose account label was cleared was committed as
    /// applied, and so was a transfer whose fields name one account twice: records the
    /// decoder sets aside. The check also took the fields on trust. An amount changed in
    /// them, in the posting and in the opening together agreed all the way down, beside a
    /// fingerprint that was still the one of the first amount.
    @Test func appliedRowKeepsFieldsTheDecoderTakesUnderTheirOwnFingerprint() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "01.03.2024,Expense,Stage wallet,Props,10,USD,10,USD,,",
                "02.03.2024,Transfer,Stage wallet,Reserve tin,5,USD,5,USD,,",
                "02.03.2024,Income,Stage wallet,Fees,10,USD,10,USD,,first night",
                // The decoder reads a Russian type, a lowercase code and a trailing zero, and
                // the fingerprint is of what they read as.
                "02.03.2024,Расход,Stage wallet,Props,7.50,usd,7.5,USD,,",
            ],
            closings: ["Stage wallet,60,USD", "Reserve tin,13,USD"]
        ))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02")
        ))
        try batch.validate()
        #expect(batch.rows.map(\.fingerprint) == export.transactions.map(\.fingerprint))
        let (expense, transfer) = (0, 1)
        #expect(batch.rows[transfer].source[1] == "Transfer")

        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        func refused(_ reason: String, _ change: (inout ImportBatch) throws -> Void) rethrows {
            var broken = batch
            try change(&broken)
            #expect(throws: LedgerError.invalidImport(reason)) { try store.apply(.importBatch(broken)) }
        }
        /// The fingerprint of a row's fields as they are after a change to them.
        func fingerprint(_ row: ReceiptRow) throws -> String {
            try LegacyRecord.decode(row.source).get().fingerprint
        }

        // Fields the decoder sets a row aside for. Nothing else in the batch changes, so
        // every amount, currency and total is as the entry has it.
        let unreadable = "An applied file row does not read as a transaction the import takes."
        try refused(unreadable) { $0.rows[expense].source[2] = "" }
        try refused(unreadable) { $0.rows[expense].source[3] = "" }
        try refused(unreadable) { $0.rows[transfer].source[3] = $0.rows[transfer].source[2] }
        try refused(unreadable) { $0.rows[expense].source[4] = "ten" }
        try refused(unreadable) { $0.rows[expense].source[1] = "Gift" }
        try refused(unreadable) { $0.rows[expense].source = Array($0.rows[expense].source.prefix(4)) }
        // The same transfer between two currencies names two accounts, and is read as one.
        #expect(try LegacyRecord.decode(["02.03.2024", "Transfer", "Cash", "Cash", "5", "USD", "4", "EUR", "", ""]).get().kind == .transfer)

        // The fields no longer make the fingerprint beside them.
        let unmatched = "An applied file row does not carry the fingerprint of the fields it keeps."
        try refused(unmatched) { $0.rows[expense].fingerprint = nil }
        try refused(unmatched) { $0.rows[expense].fingerprint = $0.rows[transfer].fingerprint }
        try refused(unmatched) { $0.rows[expense].source[9] = "a note the file does not have" }
        try refused(unmatched) { $0.rows[expense].source[2] = "Another wallet" }
        // The amount changed in the fields, in the posting, on the category side, in the
        // value and in the opening: 12 where the file says 10, with every total agreeing.
        let wallet = try #require(batch.accounts.first { $0.name == "Stage wallet" }).id
        let entry = try #require(batch.entries.firstIndex { $0.sourceOrdinal == expense })
        func spendTwelve(_ broken: inout ImportBatch) {
            broken.rows[expense].source[4] = "12"
            broken.rows[expense].source[6] = "12"
            broken.entries[entry].postings[0].amount = amount("-12")
            broken.entries[entry].categoryAmount = Money(amount: amount("12"), currency: "USD")
            broken.entries[entry].reportingAmount = amount("-12")
            let opening = broken.openings.firstIndex { $0.accountID == wallet }!
            broken.openings[opening].amount += amount("2")
            broken.reportingOpening?.amount += amount("2")
        }
        try refused(unmatched) { spendTwelve(&$0) }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)
        #expect(try store.receiptRows(changedAfter: 0).isEmpty)

        // Under the fingerprint of the changed fields that batch is the import of another
        // file, which records 12, and is sound.
        var other = batch
        spendTwelve(&other)
        other.rows[expense].fingerprint = try fingerprint(other.rows[expense])
        #expect(other.rows[expense].fingerprint != batch.rows[expense].fingerprint)
        try other.validate()

        // Another spelling of the same fields has the fingerprint they had.
        var respelled = batch
        respelled.rows[expense].source[1] = "Расход"
        respelled.rows[expense].source[4] = "10.00"
        respelled.rows[expense].source[5] = "usd"
        try respelled.validate()

        // A label is matched to an account by the import, and 001 lets the user map it. The
        // account's own name is the user's, and a renamed one still matches its rows.
        var renamed = batch
        let account = try #require(renamed.accounts.firstIndex { $0.id == wallet })
        renamed.accounts[account].name = "Everyday"
        try store.apply(.importBatch(renamed))
        #expect(store.snapshot.account(wallet)?.name == "Everyday")
        #expect(store.snapshot.entries.count == 4)
    }

    /// A dollar ledger with one GBP account, and an expense that the file records as euros
    /// on its category side. The import values that expense from the euros, so it asks for
    /// a EUR rate beside the GBP one and saves both. Settings listed the currencies of the
    /// accounts, and the euro rate could be neither seen nor changed.
    @Test func importedRateForACurrencyWithoutAnAccountIsListed() throws {
        let export = try LegacyExport(data: exportData(
            rows: ["01.03.2024,Expense,Travel tin,Props,8,GBP,10,EUR,,"], closings: ["Travel tin,100,GBP"]
        ))
        #expect(ImportPlanner.requiredRates(export, reportingCurrency: "USD") == ["EUR", "GBP"])
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-01"),
            rates: ["EUR": amount("1.25"), "GBP": amount("1.5")]
        ))
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        try store.apply(.importBatch(batch))
        #expect(store.snapshot.entries.map(\.reportingAmount.text) == ["-12.5"])
        #expect(store.snapshot.accounts.map(\.currency) == ["GBP"])
        #expect(store.snapshot.foreignCurrencies == ["GBP"])
        // Both quotes are the ledger's, and both are listed: the account's currency first.
        #expect(store.snapshot.rates.map(\.currency) == ["EUR", "GBP"])
        #expect(store.snapshot.rateCurrencies == ["GBP", "EUR"])
        // The euro rate is changed like any other, over the quote that is shown.
        let quote = try #require(store.snapshot.quote(for: "EUR", on: day("2024-03-05")))
        try store.apply(.setRate(
            currency: "EUR", day: day("2024-03-05"), value: amount("1.3"), replacing: .quote(quote, in: "USD")
        ))
        #expect(store.snapshot.rate(for: "EUR", on: day("2024-03-05"))?.text == "1.3")
        #expect(store.snapshot.rateCurrencies == ["GBP", "EUR"])
        // The receipt keeps the rate the import was valued with.
        #expect(try store.receiptRates(batch.receiptID).map(\.value.text) == ["1.25", "1.5"])
    }

    /// A planned batch had the note of one entry and the tags of another changed, and nothing
    /// else. The rows kept the fields and the fingerprint of the file, every amount agreed,
    /// and the batch was committed: search then found an entry under text that its own
    /// receipt row does not record.
    @Test func importedEntryCarriesTheNoteAndTagsOfItsRow() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "01.03.2024,Expense,Stage wallet,Props,10,USD,10,USD,paint,two brushes",
                "02.03.2024,Income,Stage wallet,Fees,10,USD,10,USD,door,first night",
                "02.03.2024,Transfer,Stage wallet,Reserve tin,5,USD,5,USD,,",
            ],
            closings: ["Stage wallet,60,USD", "Reserve tin,13,USD"]
        ))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02")
        ))
        try batch.validate()
        func entry(_ ordinal: Int) throws -> Int {
            try #require(batch.entries.firstIndex { $0.sourceOrdinal == ordinal })
        }
        let (expense, income, transfer) = (try entry(0), try entry(1), try entry(2))
        #expect(batch.entries[expense].note == "two brushes")
        #expect(batch.entries[expense].tags == "paint")
        #expect(batch.entries[transfer].note.isEmpty)

        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        let unrecorded = "An entry made from a file row does not carry the note and the tags that row records."
        func refused(_ change: (inout ImportBatch) -> Void) {
            var broken = batch
            change(&broken)
            #expect(throws: LedgerError.invalidImport(unrecorded)) { try store.apply(.importBatch(broken)) }
        }
        refused { $0.entries[expense].note = "three brushes" }
        refused { $0.entries[income].tags = "bar" }
        refused { $0.entries[expense].tags = "" }
        // A row without a note makes an entry without one, and a note is taken as the file
        // has it, padding and capitals included.
        refused { $0.entries[transfer].note = "to the tin" }
        refused { $0.entries[income].note = "first night " }
        refused { $0.entries[income].note = "First night" }
        // The two exchanged between two entries of one day.
        refused {
            ($0.entries[income].note, $0.entries[transfer].note) = ($0.entries[transfer].note, $0.entries[income].note)
        }
        #expect(try store.changeSequence() == 0)
        #expect(store.snapshot.acceptsImport)

        // As planned, the batch is taken. The note is the user's from then on: an edit
        // changes the entry and leaves the row as it was imported.
        try store.apply(.importBatch(batch))
        let imported = try #require(store.snapshot.entry(batch.entries[expense].id))
        func found(_ query: String) -> [UUID] {
            store.snapshot.dayGroups(in: .allTime, scope: .all, settings: settings, matching: query)
                .flatMap(\.entries).map(\.id)
        }
        #expect(found("brushes") == [imported.id])
        #expect(found("PAINT") == [imported.id])
        let rowsBefore = try store.receiptRows(changedAfter: 0)
        try store.apply(.updateEntry(
            imported.id,
            EntryDraft(
                kind: .expense, day: imported.day, accountID: imported.accountID, amount: amount("10"),
                categoryID: imported.categoryID, note: "two brushes and a roller"
            ),
            revision: imported.revision
        ))
        #expect(store.snapshot.entry(imported.id)?.note == "two brushes and a roller")
        #expect(store.snapshot.entry(imported.id)?.tags == "paint")
        #expect(try store.receiptRows(changedAfter: 0) == rowsBefore)
    }

    /// An import sets the default currency. A preview that took USD from an empty ledger was
    /// confirmed after another writer had made the ledger's currency JPY, and the import put
    /// USD back. The entries it brought then kept Settings from correcting that.
    @Test func importNamesTheDefaultCurrencyItReplaces() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sixmoney-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("ledger.sqlite").path

        // Transfers only and no closing balances: nothing in the file proposes a currency,
        // so the import screen starts from the ledger's.
        let export = try LegacyExport(data: exportData(
            rows: ["02.03.2024,Transfer,Stage wallet,Reserve tin,5,USD,5,USD,,"], closings: []
        ))
        #expect(ImportPlanner.preview(export).proposedReportingCurrency == nil)
        let here = try LedgerStore(path: path, defaultCurrency: "USD")
        let opened = here.snapshot.reportingCurrency
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: opened, cutoffDay: day("2024-03-02")
        ))

        let other = try LedgerStore(path: path, defaultCurrency: "USD")
        try other.apply(.setReportingCurrency("JPY"))

        // This store has not read the change. It names the currency it last published.
        #expect(throws: LedgerError.reportingCurrencyChanged) { try here.apply(.importBatch(batch)) }
        // Once it has, for a command that failed or one that had nothing to do with it, only
        // the currency the preview opened on tells that the USD was never chosen over JPY.
        try here.refresh()
        #expect(here.snapshot.reportingCurrency == "JPY")
        #expect(throws: LedgerError.reportingCurrencyChanged) {
            try here.apply(.importBatch(batch, replacing: ReplacedValuation(reportingCurrency: opened)))
        }
        #expect(here.snapshot.acceptsImport)
        #expect(try here.receiptRows(changedAfter: 0).isEmpty)
        try other.refresh()
        #expect(other.snapshot.reportingCurrency == "JPY", "The newer currency stands")
        #expect(other.snapshot.accounts.isEmpty)

        // An import that names the currency the ledger has now replaces it, as one chosen
        // on the import screen over the currency shown there does.
        try here.apply(.importBatch(batch, replacing: ReplacedValuation(reportingCurrency: "JPY")))
        #expect(here.snapshot.reportingCurrency == "USD")
        #expect(here.snapshot.entries.count == 1)
    }

    /// A ledger without accounts takes a rate and still takes an import. An import was
    /// prepared with a euro rate of 1.25 for its balance day, another writer saved 2 for
    /// that day, and the import replaced it: the rate is saved as the quote of the day, over
    /// the one that is there. Nobody had seen the 2.
    @Test func importNamesTheQuotesItTakesOverFrom() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sixmoney-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func ledger(_ name: String) -> String {
            folder.appendingPathComponent("\(name).sqlite").path
        }
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let cutoff = day("2024-03-02")
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: cutoff, rates: ["EUR": amount("1.25")]
        ))
        #expect(batch.rates == [Rate(currency: "EUR", day: cutoff, value: amount("1.25"))])
        /// What an import screen names that opened on a dollar ledger and has shown no quote.
        let unseen = ReplacedValuation(reportingCurrency: "USD")

        let here = try LedgerStore(path: ledger("first"), defaultCurrency: "USD")
        let other = try LedgerStore(path: ledger("first"), defaultCurrency: "USD")
        try other.apply(.setRate(currency: "EUR", day: cutoff, value: amount("2")))
        #expect(other.snapshot.acceptsImport, "A rate alone leaves the ledger empty")

        // This store has not read the rate. It names the quotes it last published: none.
        #expect(throws: LedgerError.rateChanged) { try here.apply(.importBatch(batch)) }
        // Once it has, for a command that failed or one that had nothing to do with it, only
        // what the import names tells that the 2 was never shown.
        try here.refresh()
        #expect(here.snapshot.rate(for: "EUR", on: cutoff) == amount("2"))
        #expect(throws: LedgerError.rateChanged) { try here.apply(.importBatch(batch, replacing: unseen)) }
        // A quote that is in effect on the balance day from an earlier one is taken over
        // too, and one named for another day or another value is not the one that is there.
        for named in [
            Rate(currency: "EUR", day: cutoff, value: amount("1.25")),
            Rate(currency: "EUR", day: day("2024-03-01"), value: amount("2")),
            Rate(currency: "GBP", day: cutoff, value: amount("2")),
        ] {
            #expect(throws: LedgerError.rateChanged) {
                try here.apply(.importBatch(batch, replacing: ReplacedValuation(reportingCurrency: "USD", rates: [named])))
            }
        }
        #expect(here.snapshot.acceptsImport)
        #expect(try here.receiptRows(changedAfter: 0).isEmpty)
        try other.refresh()
        #expect(other.snapshot.rates == [Rate(currency: "EUR", day: cutoff, value: amount("2"))], "The newer rate stands")

        // An import that names the quote the ledger holds takes over from it, as a rate
        // entered in Settings over the one shown there does.
        try here.apply(.importBatch(batch, replacing: ReplacedValuation(here.snapshot)))
        #expect(here.snapshot.rates == batch.rates)
        #expect(try here.receiptRates(batch.receiptID) == batch.rates)
        #expect(here.snapshot.entries.count == 4)

        // Only the quote in effect on the balance day is taken over. One that starts later
        // stays, as it does under a rate saved in Settings, and so does one for a currency
        // the import brings no rate for. One from an earlier day is in effect on the balance
        // day, and is named like one saved for the day itself.
        let second = try LedgerStore(path: ledger("second"), defaultCurrency: "USD")
        try second.apply(.setRate(currency: "EUR", day: day("2024-03-05"), value: amount("3")))
        try second.apply(.setRate(currency: "GBP", day: cutoff, value: amount("1.5")))
        try second.apply(.importBatch(batch, replacing: unseen))
        #expect(second.snapshot.rate(for: "EUR", on: cutoff) == amount("1.25"))
        #expect(second.snapshot.rate(for: "EUR", on: day("2024-03-05")) == amount("3"))
        #expect(second.snapshot.rate(for: "GBP", on: cutoff) == amount("1.5"))
        let third = try LedgerStore(path: ledger("third"), defaultCurrency: "USD")
        let earlier = Rate(currency: "EUR", day: day("2024-02-20"), value: amount("2"))
        try third.apply(.setRate(currency: earlier.currency, day: earlier.day, value: earlier.value))
        #expect(throws: LedgerError.rateChanged) { try third.apply(.importBatch(batch, replacing: unseen)) }
        try third.apply(.importBatch(batch, replacing: ReplacedValuation(reportingCurrency: "USD", rates: [earlier])))
        #expect(third.snapshot.rates == [earlier] + batch.rates, "The earlier quote still values the days before")

        // A quote that waits under another currency. The ledger reported in dollars when
        // the rate was saved and reports in yen now, so no snapshot shows the rate, and an
        // import into dollars would bring it back and replace it.
        let fourth = try LedgerStore(path: ledger("fourth"), defaultCurrency: "USD")
        try fourth.apply(.setRate(currency: "EUR", day: cutoff, value: amount("2")))
        try fourth.apply(.setReportingCurrency("JPY"))
        #expect(fourth.snapshot.rates.isEmpty)
        #expect(fourth.snapshot.acceptsImport)
        #expect(throws: LedgerError.ledgerNotEmpty) { try fourth.apply(.importBatch(batch)) }
        #expect(throws: LedgerError.ledgerNotEmpty) {
            try fourth.apply(.importBatch(batch, replacing: ReplacedValuation(reportingCurrency: "JPY", rates: batch.rates)))
        }
        #expect(fourth.snapshot.reportingCurrency == "JPY")
        try fourth.apply(.setReportingCurrency("USD"))
        #expect(fourth.snapshot.rates == [Rate(currency: "EUR", day: cutoff, value: amount("2"))], "The waiting rate is as it was")
        // Back under dollars it is there to be named. Deleting the data clears it as well.
        try fourth.apply(.setReportingCurrency("JPY"))
        try fourth.apply(.deleteAllData)
        try fourth.apply(.importBatch(batch))
        #expect(fourth.snapshot.reportingCurrency == "USD")
        #expect(fourth.snapshot.rates == batch.rates)
    }

    /// Resetting and importing the same file gives the new entries the IDs of the old ones.
    /// A second store that still shows the old ledger must not be able to act on them.
    @Test func staleStoreCannotTouchAReimportedLedger() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sixmoney-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("ledger.sqlite").path

        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")]
        ))
        let first = try LedgerStore(path: path, defaultCurrency: "USD")
        try first.apply(.importBatch(batch))
        let second = try LedgerStore(path: path, defaultCurrency: "USD")
        let stale = try #require(second.snapshot.entries.first)
        let oldLedger = second.snapshot.ledgerID

        try first.apply(.deleteAllData)
        try first.apply(.importBatch(batch))
        #expect(first.snapshot.entry(stale.id) != nil)
        #expect(first.snapshot.ledgerID != oldLedger)

        // Nothing goes through, whatever the command, and the file is left as it was.
        let before = try first.changeSequence()
        #expect(throws: LedgerError.ledgerReplaced) { try second.apply(.deleteEntry(stale.id)) }
        #expect(throws: LedgerError.ledgerReplaced) { try second.apply(.deleteEntry(stale.id)) }
        #expect(throws: LedgerError.ledgerReplaced) {
            try second.apply(.setRate(currency: "EUR", day: day("2024-03-02"), value: amount("2")))
        }
        #expect(second.snapshot.ledgerID == oldLedger)
        #expect(try first.changeSequence() == before)
        try first.refresh()
        #expect(first.snapshot.entries.count == 4)
        #expect(first.snapshot.rate(for: "EUR")?.text == "1.25")

        // Once its caller has refreshed, and so seen the new ledger, the store works again.
        try second.refresh()
        #expect(second.snapshot.ledgerID == first.snapshot.ledgerID)
        try second.apply(.deleteEntry(stale.id))
        #expect(second.snapshot.entries.count == 3)
    }

    /// A file with headers and no rows used to leave a receipt and a zero opening behind, and
    /// the next import then loaded the wrong opening.
    @Test func emptyFileImportsNothingAndOneImportOwnsTheOpenings() throws {
        let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
        let options = ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-03-02"), rates: ["EUR": amount("1.25")])
        for empty in [
            exportData(rows: [], closings: []),
            exportData(rows: ["02.03.2024,Expense,Stage wallet,Props,abc,USD,1,USD,,"], closings: []),
        ] {
            let export = try LegacyExport(data: empty)
            #expect(throws: ImportPlanError.nothingToImport) {
                try ImportPlanner.plan(export, options: options)
            }
        }
        #expect(store.snapshot.acceptsImport)

        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        let batch = try ImportPlanner.plan(export, options: options)
        try store.apply(.importBatch(batch))
        #expect(store.snapshot.reportingOpening?.amount.text == "6.5")
        #expect(!store.snapshot.acceptsImport)
        #expect(throws: LedgerError.ledgerNotEmpty) {
            try store.apply(.importBatch(batch))
        }
    }
}
