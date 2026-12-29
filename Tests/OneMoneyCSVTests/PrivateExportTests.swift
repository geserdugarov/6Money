import Foundation
import LedgerCore
import LedgerStore
import OneMoneyCSV
import Testing

/// Imports an export into a throwaway ledger and reduces the outcome to counts.
///
/// Nothing from the file leaves this type: not through a thrown error, and not through a
/// failed expectation that prints its operands. An error is reported by its type and case
/// name alone, since its payload can hold an account name, a balance, or a whole source row.
enum PrivateExportCheck {
    struct Report: Equatable {
        var rows = 0
        var skipped = 0
        var closings = 0
        var accounts = 0
        var categories = 0
        var currencies = 0
        var entries = 0
        var receiptRows = 0
        /// Accounts whose balance differs from their row in the closing table.
        var mismatches = 0
        /// The kind of error that stopped the check, without its values.
        var failure: String?

        var passed: Bool {
            failure == nil && mismatches == 0 && entries == rows && receiptRows == rows + skipped
        }

        var text: String {
            var text = "private export: \(rows) rows decoded, \(skipped) skipped, \(closings) closing accounts, "
                + "\(accounts) accounts, \(categories) categories, \(currencies) currencies, "
                + "\(entries) entries saved, \(receiptRows) receipt rows, \(mismatches) balances off"
            if let failure {
                text += ", stopped by \(failure)"
            }
            return text
        }
    }

    static func run(_ load: () throws -> Data) -> Report {
        var report = Report()
        do {
            let export = try LegacyExport(data: try load())
            let preview = ImportPlanner.preview(export)
            report.rows = export.transactions.count
            report.skipped = export.invalidRows.count
            report.closings = export.closings.count
            report.currencies = preview.currencies.count

            // Native balances do not depend on the rates, the reporting currency, or the
            // exact cutoff, so placeholders are enough here.
            let currency = preview.proposedReportingCurrency ?? "USD"
            let cutoff = preview.lastDay ?? LedgerDay(ordinal: 0)
            var rates: [String: Amount] = [:]
            for code in ImportPlanner.requiredRates(export, reportingCurrency: currency) {
                rates[code] = .one
            }
            let batch = try ImportPlanner.plan(
                export, options: ImportOptions(reportingCurrency: currency, cutoffDay: cutoff, rates: rates)
            )
            let store = try LedgerStore(path: ":memory:", defaultCurrency: currency)
            try store.apply(.importBatch(batch))

            let snapshot = store.snapshot
            let balances = snapshot.balances()
            report.accounts = snapshot.accounts.count
            report.categories = snapshot.categories.count
            report.entries = snapshot.entries.count
            // What SQLite committed, not what the planner handed over. The import is the
            // first change of this ledger.
            report.receiptRows = try store.receiptRows(changedAfter: 0).count
            report.mismatches = batch.closings.filter { balances[$0.accountID] != $0.balance }.count
        } catch {
            report.failure = redacted(error)
        }
        return report
    }

    /// The error's type and, for an enum, its case name. Associated values are left out.
    static func redacted(_ error: Error) -> String {
        let type = String(describing: Swift.type(of: error))
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else { return type }
        // A case with a payload reflects as one child labelled with the case name. A case
        // without one has no children and prints as its bare name.
        if let label = mirror.children.first?.label {
            return "\(type).\(label)"
        }
        return "\(type).\(error)"
    }
}

/// Checks a real export that stays outside the repository:
///
///     SIXMONEY_PRIVATE_CSV=tmp/<file>.csv swift test --filter PrivateExportTests
///
/// It reports counts only, whether it passes or fails, so names, notes, and balances never
/// reach a log. Without the variable the private check is skipped. The other tests here hold
/// that guarantee with fictional files.
@Suite struct PrivateExportTests {
    static let path = ProcessInfo.processInfo.environment["SIXMONEY_PRIVATE_CSV"]

    @Test(.enabled(if: PrivateExportTests.path != nil))
    func everyAccountClosesAtItsExportedBalance() {
        guard let path = PrivateExportTests.path else { return }
        let report = PrivateExportCheck.run { try Data(contentsOf: URL(fileURLWithPath: path)) }
        // Only the count line is printed or recorded. The report itself stays out of
        // `#expect`, which would print whatever it is given.
        let summary = report.text
        print(summary)
        if !report.passed {
            Issue.record("\(summary)")
        }
    }

    @Test func aSoundExportPassesWithCountsOnly() throws {
        let data = try fixture("legacy-ledger.csv")
        let report = PrivateExportCheck.run { data }
        #expect(report.passed)
        #expect(report == PrivateExportCheck.Report(
            rows: 4, skipped: 0, closings: 2, accounts: 2, categories: 3, currencies: 2, entries: 4,
            receiptRows: 4, mismatches: 0, failure: nil
        ))
        #expect(report.text == "private export: 4 rows decoded, 0 skipped, 2 closing accounts, 2 accounts, "
            + "3 categories, 2 currencies, 4 entries saved, 4 receipt rows, 0 balances off")

        // A file with balances and no dated rows needs no day from the file.
        let balances = Data("\"NAME\",\"BALANCE\",\"CURRENCY\"\n\"Tin\",\"5\",\"EUR\"\n".utf8)
        #expect(PrivateExportCheck.run { balances }.passed)
    }

    @Test func aFailedCheckNamesTheErrorAndNothingFromTheFile() throws {
        // Two closing rows share a name. The planner's error carries that name.
        let duplicate = try fixture("legacy-localized.csv")
        let stopped = PrivateExportCheck.run { duplicate }
        #expect(!stopped.passed)
        #expect(stopped.failure == "ImportPlanError.duplicateClosingAccount")
        #expect(stopped.rows == 3)
        #expect(stopped.entries == 0)

        // An unreadable balance. The decoder's error carries the field's text.
        let broken = Data(try fixtureText("legacy-localized.csv")
            .replacingOccurrences(of: "\"-120.50\"", with: "\"-120,50\"").utf8)
        let unread = PrivateExportCheck.run { broken }
        #expect(unread.failure == "LegacyExportError.invalidClosingRow")

        // A row set aside with its reason, and a header-only file.
        let skipped = Data(try fixtureText("legacy-ledger.csv")
            .replacingOccurrences(of: "\"20\",\"USD\",\"20\",\"USD\"", with: "\"20 secret\",\"USD\",\"20\",\"USD\"").utf8)
        let partial = PrivateExportCheck.run { skipped }
        #expect(partial.skipped == 1)
        #expect(partial.passed)
        let empty = PrivateExportCheck.run { Data("\"NAME\",\"BALANCE\",\"CURRENCY\"\n".utf8) }
        #expect(empty.failure == "ImportPlanError.nothingToImport")

        // A file that cannot be read. The system's error carries the path.
        let missing = "/nonexistent/Private Person/1Money_export.csv"
        let unopened = PrivateExportCheck.run { try Data(contentsOf: URL(fileURLWithPath: missing)) }
        #expect(unopened.failure != nil)
        #expect(!unopened.passed)

        for text in [stopped.text, unread.text, partial.text, empty.text, unopened.text] {
            for secret in ["Stage", "cash", "Café", "purse", "120", "Travel", "Allowance", "secret", "Private", "1Money"] {
                #expect(!text.contains(secret), "The summary leaks “\(secret)”")
            }
        }
        #expect(PrivateExportCheck.redacted(LedgerError.missingRate("EUR")) == "LedgerError.missingRate")
        #expect(PrivateExportCheck.redacted(LedgerError.ledgerNotEmpty) == "LedgerError.ledgerNotEmpty")
        #expect(PrivateExportCheck.redacted(CSVError.notUTF8) == "CSVError.notUTF8")
    }
}
