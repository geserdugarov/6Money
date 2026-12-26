import Foundation
import LedgerCore

/// The state of one receipt row, for tests and a later sync worker.
public struct ReceiptRowChange: Sendable, Equatable {
    public var receiptID: UUID
    public var ordinal: Int
    public var outcome: ReceiptRow.Outcome
    public var revision: Int
    public var changeSequence: Int

    public init(receiptID: UUID, ordinal: Int, outcome: ReceiptRow.Outcome, revision: Int, changeSequence: Int) {
        self.receiptID = receiptID
        self.ordinal = ordinal
        self.outcome = outcome
        self.revision = revision
        self.changeSequence = changeSequence
    }
}

/// The state of one ledger preference, for tests and a later sync worker.
public struct PreferenceChange: Sendable, Equatable {
    public var key: String
    public var value: String
    public var revision: Int
    public var changeSequence: Int

    public init(key: String, value: String, revision: Int, changeSequence: Int) {
        self.key = key
        self.value = value
        self.revision = revision
        self.changeSequence = changeSequence
    }
}

public final class LedgerStore {
    private let database: SQLiteDatabase

    /// The committed state after this store's last successful command or refresh.
    public private(set) var snapshot: LedgerSnapshot

    /// Opens or creates the ledger file at `path`. Pass `:memory:` for a throwaway ledger.
    public init(path: String, defaultCurrency: String = "USD") throws {
        let database = try SQLiteDatabase(path: path)
        try Schema.migrate(database, defaultCurrency: defaultCurrency)
        self.database = database
        snapshot = try LedgerStore.read(database)
    }

    /// Reads the file again and publishes what it holds. A store that reported
    /// `LedgerError.ledgerReplaced` takes commands again after this, once its caller has had
    /// the new ledger to look at.
    public func refresh() throws {
        snapshot = try LedgerStore.read(database)
    }

    /// Preferences written or changed after a change sequence. The default currency is the
    /// only one so far.
    public func preferences(changedAfter sequence: Int) throws -> [PreferenceChange] {
        try database.query(
            """
            SELECT key, value, revision, change_seq FROM meta
            WHERE key = 'reporting_currency' AND change_seq > ? ORDER BY key
            """,
            [.integer(sequence)]
        ) { row in
            PreferenceChange(key: row.string(0), value: row.string(1), revision: row.int(2), changeSequence: row.int(3))
        }
    }

    /// Whether the published snapshot is still what the file holds. Another connection's
    /// command or reset makes it false until the next command or `refresh()`.
    public func isCurrent() throws -> Bool {
        try database.readTransaction {
            let ledgerID = try database.query("SELECT value FROM meta WHERE key = 'ledger_id'") { $0.string(0) }.first
            return try ledgerID == snapshot.ledgerID.sqlText && changeSequence() == snapshot.changeSequence
        }
    }

    /// The change sequence of the last committed command.
    public func changeSequence() throws -> Int {
        try database.scalarInt("SELECT CAST(value AS INTEGER) FROM meta WHERE key = 'change_seq'")
    }

    /// The IDs of deleted records of one type, for tests and a later sync worker.
    public func tombstones(_ recordType: String) throws -> [String] {
        try database.query(
            "SELECT record_id FROM tombstone WHERE record_type = ? ORDER BY record_id", [.text(recordType)]
        ) { $0.string(0) }
    }

    /// Receipt rows written or changed after a change sequence, in receipt and file order.
    public func receiptRows(changedAfter sequence: Int) throws -> [ReceiptRowChange] {
        try database.query(
            """
            SELECT receipt_id, ordinal, outcome, revision, change_seq FROM receipt_row
            WHERE change_seq > ? ORDER BY receipt_id, ordinal
            """,
            [.integer(sequence)]
        ) { row in
            ReceiptRowChange(
                receiptID: try LedgerStore.uuid(row.string(0)), ordinal: row.int(1),
                outcome: try LedgerStore.value(ReceiptRow.Outcome(rawValue: row.string(2))),
                revision: row.int(3), changeSequence: row.int(4)
            )
        }
    }

    /// The quotes an import was valued with, as committed with its receipt. Changing a rate
    /// afterward leaves them as they were.
    public func receiptRates(_ receiptID: UUID) throws -> [Rate] {
        try database.query(
            "SELECT currency, day, value FROM receipt_rate WHERE receipt_id = ? ORDER BY currency",
            [.text(receiptID.sqlText)]
        ) { row in
            Rate(
                currency: row.string(0), day: try LedgerStore.value(LedgerDay(iso: row.string(1))),
                value: try LedgerStore.amount(row.string(2))
            )
        }
    }

    // MARK: - Loading

    /// Loads the ledger as one committed state, for a caller that holds no transaction.
    private static func read(_ database: SQLiteDatabase) throws -> LedgerSnapshot {
        try database.readTransaction { try load(database) }
    }

    /// Reads every table in turn. Call it inside a transaction, so that no other connection
    /// commits between two of the queries.
    private static func load(_ database: SQLiteDatabase) throws -> LedgerSnapshot {
        var meta: [String: String] = [:]
        for (key, value) in try database.query("SELECT key, value FROM meta", map: { ($0.string(0), $0.string(1)) }) {
            meta[key] = value
        }

        let accounts = try database.query(
            """
            SELECT id, name, currency, icon, color, position, is_default, archived, currency_locked, revision
            FROM account ORDER BY position, id
            """
        ) { row in
            Account(
                id: try uuid(row.string(0)), name: row.string(1), currency: row.string(2), icon: row.string(3),
                color: row.string(4), position: row.int(5), isDefault: row.bool(6), isArchived: row.bool(7),
                isCurrencyLocked: row.bool(8), revision: row.int(9)
            )
        }

        let categories = try database.query(
            "SELECT id, kind, parent_id, name, icon, color, position, archived, revision FROM category ORDER BY position, id"
        ) { row in
            LedgerCore.Category(
                id: try uuid(row.string(0)), kind: try value(CategoryKind(rawValue: row.string(1))),
                parentID: try row.text(2).map(uuid), name: row.string(3), icon: row.string(4),
                color: row.string(5), position: row.int(6), isArchived: row.bool(7), revision: row.int(8)
            )
        }

        var postings: [String: [Posting]] = [:]
        let postingRows = try database.query(
            "SELECT entry_id, account_id, amount FROM posting ORDER BY entry_id, leg"
        ) { row in
            (row.string(0), Posting(accountID: try uuid(row.string(1)), amount: try amount(row.string(2))))
        }
        for (entryID, posting) in postingRows {
            postings[entryID, default: []].append(posting)
        }

        let entries = try database.query(
            """
            SELECT id, day, seq, kind, category_id, category_amount, category_currency, reporting_amount,
                note, tags, origin, receipt_id, source_ordinal, revision
            FROM entry ORDER BY day DESC, seq DESC, id DESC
            """
        ) { row in
            let id = row.string(0)
            var categoryAmount: Money?
            if let text = row.text(5), let currency = row.text(6) {
                categoryAmount = Money(amount: try amount(text), currency: currency)
            }
            return Entry(
                id: try uuid(id), day: try value(LedgerDay(iso: row.string(1))), sequence: row.int(2),
                kind: try value(EntryKind(rawValue: row.string(3))), postings: try value(postings[id]),
                categoryID: try row.text(4).map(uuid), categoryAmount: categoryAmount,
                reportingAmount: try amount(row.string(7)), note: row.string(8), tags: row.string(9),
                origin: row.text(10).flatMap(AdjustmentOrigin.init(rawValue:)),
                receiptID: try row.text(11).map(uuid), sourceOrdinal: row.optionalInt(12), revision: row.int(13)
            )
        }

        var openings: [UUID: Amount] = [:]
        for (accountID, opening) in try database.query(
            "SELECT account_id, amount FROM opening", map: { (try uuid($0.string(0)), try amount($0.string(1))) }
        ) {
            openings[accountID] = opening
        }

        let reportingOpening = try database.query(
            """
            SELECT id, currency, amount, cutoff_day, cutoff_value, method FROM reporting_opening
            WHERE active = 1 ORDER BY change_seq DESC, id DESC LIMIT 1
            """
        ) { row in
            ReportingOpening(
                id: try uuid(row.string(0)), currency: row.string(1), amount: try amount(row.string(2)),
                cutoffDay: try value(LedgerDay(iso: row.string(3))), cutoffValue: try amount(row.string(4)),
                method: row.string(5)
            )
        }.first

        // Only quotes in the current reporting currency are active.
        let reportingCurrency = meta["reporting_currency"] ?? "USD"
        let rates = try database.query(
            "SELECT currency, day, value FROM rate WHERE target = ? ORDER BY currency, day", [.text(reportingCurrency)]
        ) { row in
            Rate(currency: row.string(0), day: try value(LedgerDay(iso: row.string(1))), value: try amount(row.string(2)))
        }

        return LedgerSnapshot(
            ledgerID: try uuid(meta["ledger_id"] ?? ""), reportingCurrency: reportingCurrency,
            accounts: accounts, categories: categories, entries: entries, openings: openings,
            reportingOpening: reportingOpening, rates: rates,
            hasImportReceipt: try database.scalarInt("SELECT COUNT(*) FROM receipt") > 0,
            changeSequence: try value(Int(meta["change_seq"] ?? ""))
        )
    }

    private static func uuid(_ text: String) throws -> UUID {
        try value(UUID(uuidString: text))
    }

    private static func amount(_ text: String) throws -> Amount {
        try value(Amount(text: text))
    }

    private static func value<T>(_ optional: T?) throws -> T {
        guard let optional else {
            throw SQLiteError(code: 0, message: "The ledger file holds a value this version cannot read")
        }
        return optional
    }
}
