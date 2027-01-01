import Foundation
import LedgerCore

enum Schema {
    static let version = 4

    /// Brings a database file up to `target`, creating a new ledger in an empty file. Each
    /// version is one transaction, so a failed step leaves the file at the version before it.
    static func migrate(_ database: SQLiteDatabase, defaultCurrency: String, upTo target: Int = version) throws {
        func currentVersion() throws -> Int {
            let current = try database.scalarInt("PRAGMA user_version")
            guard current <= version else {
                throw SQLiteError(code: 0, message: "The ledger file was written by a newer version of the app")
            }
            return current
        }
        // Opening an up-to-date ledger needs no write lock. Once a migration is needed,
        // another connection can finish one or more steps while this one waits for the lock.
        var current = try currentVersion()
        while current < target {
            current = try database.transaction {
                let lockedVersion = try currentVersion()
                guard lockedVersion < target else { return lockedVersion }
                let next = lockedVersion + 1
                switch next {
                case 1:
                    // Every later currency command checks its code. An unchecked one here
                    // would make `usd` the currency a USD account needs a rate against, for
                    // as long as the file lives.
                    guard CurrencyCode.isValid(defaultCurrency) else {
                        throw LedgerError.invalidCurrency(defaultCurrency)
                    }
                    try database.execute(version1)
                    try database.run("INSERT INTO meta (key, value) VALUES ('ledger_id', ?)", [.text(UUID().sqlText)])
                    try database.run("INSERT INTO meta (key, value) VALUES ('reporting_currency', ?)", [.text(defaultCurrency)])
                    try database.run("INSERT INTO meta (key, value) VALUES ('change_seq', '0')")
                case 2:
                    try database.execute(version2)
                    try keepOneActiveReportingOpening(database)
                case 3:
                    try database.execute(version3)
                case 4:
                    try database.execute(version4)
                    try fillReceiptRowDays(database)
                default:
                    break
                }
                try database.execute("PRAGMA user_version = \(next)")
                return next
            }
        }
    }

    /// Version 1 let an import of a header-only file leave a second active reporting opening.
    /// The latest one is the opening the ledger reports from. The others become inactive
    /// evidence under a change of their own, and an index keeps it to one from here on.
    private static func keepOneActiveReportingOpening(_ database: SQLiteDatabase) throws {
        if try database.scalarInt("SELECT COUNT(*) FROM reporting_opening WHERE active = 1") > 1 {
            try database.run("UPDATE meta SET value = CAST(value AS INTEGER) + 1 WHERE key = 'change_seq'")
            try database.run(
                """
                UPDATE reporting_opening SET active = 0, revision = revision + 1,
                    change_seq = (SELECT CAST(value AS INTEGER) FROM meta WHERE key = 'change_seq')
                WHERE active = 1 AND id <> (
                    SELECT id FROM reporting_opening WHERE active = 1 ORDER BY change_seq DESC, id DESC LIMIT 1
                )
                """
            )
        }
        try database.execute("CREATE UNIQUE INDEX reporting_opening_active ON reporting_opening(active) WHERE active = 1")
    }

    /// Gives the receipt rows of earlier imports the day the import now stores with a row.
    /// Each row kept its decoded source fields, and the first of them is the 1Money date the
    /// importer read the day from. A row without a readable date stays without a day.
    private static func fillReceiptRowDays(_ database: SQLiteDatabase) throws {
        let rows = try database.query("SELECT receipt_id, ordinal, source FROM receipt_row") { row in
            (receipt: row.string(0), ordinal: row.int(1), source: row.string(2))
        }
        for row in rows {
            let fields = (try? JSONDecoder().decode([String].self, from: Data(row.source.utf8))) ?? []
            guard let day = fields.first.flatMap(LedgerDay.init(legacyCSV:)) else { continue }
            try database.run(
                "UPDATE receipt_row SET day = ? WHERE receipt_id = ? AND ordinal = ?",
                [.text(day.iso), .text(row.receipt), .integer(row.ordinal)]
            )
        }
    }

    /// Amounts are canonical decimal text. Days are `YYYY-MM-DD`. IDs are lowercase UUID text.
    /// Every record carries the revision and change sequence of its last write, and a deleted
    /// record leaves a tombstone, so a later sync worker can find what changed.
    /// This text is the schema as version 1 shipped it. Later versions change it by migration.
    private static let version1 = """
    CREATE TABLE meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    ) WITHOUT ROWID;

    CREATE TABLE receipt (
        id TEXT PRIMARY KEY,
        file_digest TEXT NOT NULL,
        cutoff_day TEXT NOT NULL,
        reporting_currency TEXT NOT NULL,
        change_seq INTEGER NOT NULL
    ) WITHOUT ROWID;

    CREATE TABLE account (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        currency TEXT NOT NULL,
        icon TEXT NOT NULL,
        color TEXT NOT NULL,
        position INTEGER NOT NULL,
        is_default INTEGER NOT NULL DEFAULT 0,
        archived INTEGER NOT NULL DEFAULT 0,
        revision INTEGER NOT NULL DEFAULT 1,
        change_seq INTEGER NOT NULL
    ) WITHOUT ROWID;

    CREATE TABLE category (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL CHECK (kind IN ('income', 'expense')),
        parent_id TEXT REFERENCES category(id),
        name TEXT NOT NULL,
        icon TEXT NOT NULL,
        color TEXT NOT NULL,
        position INTEGER NOT NULL,
        archived INTEGER NOT NULL DEFAULT 0,
        revision INTEGER NOT NULL DEFAULT 1,
        change_seq INTEGER NOT NULL
    ) WITHOUT ROWID;

    CREATE TABLE entry (
        id TEXT PRIMARY KEY,
        day TEXT NOT NULL,
        seq INTEGER NOT NULL,
        kind TEXT NOT NULL CHECK (kind IN ('income', 'expense', 'transfer', 'adjustment')),
        category_id TEXT REFERENCES category(id),
        category_amount TEXT,
        category_currency TEXT,
        reporting_amount TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        tags TEXT NOT NULL DEFAULT '',
        origin TEXT,
        receipt_id TEXT REFERENCES receipt(id),
        source_ordinal INTEGER,
        revision INTEGER NOT NULL DEFAULT 1,
        change_seq INTEGER NOT NULL,
        UNIQUE (day, seq)
    ) WITHOUT ROWID;

    CREATE TABLE posting (
        entry_id TEXT NOT NULL REFERENCES entry(id) ON DELETE CASCADE,
        leg INTEGER NOT NULL,
        account_id TEXT NOT NULL REFERENCES account(id),
        amount TEXT NOT NULL,
        PRIMARY KEY (entry_id, leg)
    ) WITHOUT ROWID;

    CREATE INDEX posting_account ON posting(account_id);

    CREATE TABLE opening (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL UNIQUE REFERENCES account(id),
        amount TEXT NOT NULL,
        receipt_id TEXT REFERENCES receipt(id),
        revision INTEGER NOT NULL DEFAULT 1,
        change_seq INTEGER NOT NULL
    ) WITHOUT ROWID;

    CREATE TABLE reporting_opening (
        id TEXT PRIMARY KEY,
        currency TEXT NOT NULL,
        amount TEXT NOT NULL,
        cutoff_day TEXT NOT NULL,
        cutoff_value TEXT NOT NULL,
        method TEXT NOT NULL,
        receipt_id TEXT REFERENCES receipt(id),
        active INTEGER NOT NULL DEFAULT 1,
        revision INTEGER NOT NULL DEFAULT 1,
        change_seq INTEGER NOT NULL
    ) WITHOUT ROWID;

    CREATE TABLE rate (
        currency TEXT NOT NULL,
        day TEXT NOT NULL,
        value TEXT NOT NULL,
        revision INTEGER NOT NULL DEFAULT 1,
        change_seq INTEGER NOT NULL,
        PRIMARY KEY (currency, day)
    ) WITHOUT ROWID;

    CREATE TABLE receipt_row (
        receipt_id TEXT NOT NULL REFERENCES receipt(id),
        ordinal INTEGER NOT NULL,
        id TEXT NOT NULL,
        fingerprint TEXT,
        outcome TEXT NOT NULL,
        entry_id TEXT,
        source TEXT NOT NULL,
        error TEXT,
        PRIMARY KEY (receipt_id, ordinal)
    ) WITHOUT ROWID;

    CREATE INDEX receipt_row_entry ON receipt_row(entry_id);

    CREATE TABLE receipt_closing (
        receipt_id TEXT NOT NULL REFERENCES receipt(id),
        ordinal INTEGER NOT NULL,
        name TEXT NOT NULL,
        balance TEXT NOT NULL,
        currency TEXT NOT NULL,
        account_id TEXT NOT NULL REFERENCES account(id),
        PRIMARY KEY (receipt_id, ordinal)
    ) WITHOUT ROWID;

    CREATE TABLE tombstone (
        record_type TEXT NOT NULL,
        record_id TEXT NOT NULL,
        change_seq INTEGER NOT NULL,
        PRIMARY KEY (record_type, record_id)
    ) WITHOUT ROWID;
    """

    /// Version 2 stores four things version 1 could only infer, or lost:
    /// - `account.currency_locked`, set for good by the account's first opening or posting.
    /// - A revision and change sequence on each receipt row, so deleting an imported entry
    ///   marks the row it came from.
    /// - `receipt_rate`, the quotes an import was valued with. Nothing updates them.
    /// - The target currency of every rate. Existing quotes were entered in the reporting
    ///   currency of their time, which is the only reading version 1 gave them.
    private static let version2 = """
    ALTER TABLE account ADD COLUMN currency_locked INTEGER NOT NULL DEFAULT 0;
    UPDATE account SET currency_locked = 1
        WHERE id IN (SELECT account_id FROM posting UNION SELECT account_id FROM opening);

    ALTER TABLE receipt_row ADD COLUMN revision INTEGER NOT NULL DEFAULT 1;
    ALTER TABLE receipt_row ADD COLUMN change_seq INTEGER NOT NULL DEFAULT 0;
    UPDATE receipt_row SET
        revision = CASE WHEN outcome = 'deleted' THEN 2 ELSE 1 END,
        change_seq = COALESCE(
            (SELECT tombstone.change_seq FROM tombstone
                WHERE receipt_row.outcome = 'deleted' AND tombstone.record_type = 'entry'
                    AND tombstone.record_id = receipt_row.entry_id),
            (SELECT receipt.change_seq FROM receipt WHERE receipt.id = receipt_row.receipt_id),
            0
        );
    CREATE INDEX receipt_row_change ON receipt_row(change_seq);

    CREATE TABLE receipt_rate (
        receipt_id TEXT NOT NULL REFERENCES receipt(id),
        currency TEXT NOT NULL,
        target TEXT NOT NULL,
        day TEXT NOT NULL,
        value TEXT NOT NULL,
        PRIMARY KEY (receipt_id, currency)
    ) WITHOUT ROWID;
    INSERT INTO receipt_rate (receipt_id, currency, target, day, value)
        SELECT receipt.id, rate.currency, receipt.reporting_currency, rate.day, rate.value
        FROM receipt JOIN rate ON rate.day = receipt.cutoff_day AND rate.change_seq = receipt.change_seq;

    CREATE TABLE rate_v2 (
        currency TEXT NOT NULL,
        target TEXT NOT NULL,
        day TEXT NOT NULL,
        value TEXT NOT NULL,
        revision INTEGER NOT NULL DEFAULT 1,
        change_seq INTEGER NOT NULL,
        PRIMARY KEY (currency, target, day)
    ) WITHOUT ROWID;
    INSERT INTO rate_v2 (currency, target, day, value, revision, change_seq)
        SELECT currency, (SELECT value FROM meta WHERE key = 'reporting_currency'), day, value,
            revision, change_seq
        FROM rate;
    DROP TABLE rate;
    ALTER TABLE rate_v2 RENAME TO rate;
    """

    /// Version 3 gives the default currency a revision and a change sequence of its own, like
    /// every other record, so a change to it can be found after later commands and a restart.
    /// The columns sit on every `meta` row. Only preferences use them.
    ///
    /// An earlier file did not record when its currency was set. An import fixes the currency
    /// from then on, so a file with a receipt takes the import's sequence. Without one the
    /// currency may have been changed by any command so far, and it takes the latest sequence.
    private static let version3 = """
    ALTER TABLE meta ADD COLUMN revision INTEGER NOT NULL DEFAULT 1;
    ALTER TABLE meta ADD COLUMN change_seq INTEGER NOT NULL DEFAULT 0;
    UPDATE meta SET change_seq = COALESCE(
            (SELECT MAX(change_seq) FROM receipt),
            (SELECT CAST(value AS INTEGER) FROM meta WHERE key = 'change_seq'),
            0
        )
        WHERE key = 'reporting_currency';
    """

    /// Version 4 stores the day of each receipt row: the day in the record's date field when
    /// it is readable, for applied and skipped rows alike. The import checks those days
    /// against its cutoff, and the receipt keeps what it checked. The fill of earlier rows
    /// leaves their revisions alone, since it adds what their source already said.
    private static let version4 = """
    ALTER TABLE receipt_row ADD COLUMN day TEXT;
    """
}

extension UUID {
    var sqlText: String { uuidString.lowercased() }
}
