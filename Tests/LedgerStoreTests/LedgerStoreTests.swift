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

@Suite struct LedgerStoreTests {
    @Test(arguments: [0, 1, 2])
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
    }
}
