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

/// The SQLite ledger. Every change goes through `apply`, which commits the data together with
/// its revision or deletion marker and then publishes the new `snapshot`.
public final class LedgerStore {
    private let database: SQLiteDatabase

    /// The committed state after this store's last successful command or refresh.
    public private(set) var snapshot: LedgerSnapshot

    /// Opens or creates the ledger file at `path`. Pass `:memory:` for a throwaway ledger.
    /// `defaultCurrency` is what a new ledger reports in. A code that is not a currency is
    /// refused with `LedgerError.invalidCurrency`, and no ledger is created. An existing
    /// ledger keeps the currency it has.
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

    /// Commits one command. Returns the ID of the record it created, if any.
    @discardableResult
    public func apply(_ command: LedgerCommand) throws -> UUID? {
        let (created, next) = try database.transaction { () throws -> (UUID?, LedgerSnapshot) in
            // The write lock is held from here to the commit. Another connection may have
            // committed since this store last looked, so the command is checked and its
            // balance differences are worked out against what the file holds now.
            let current = try currentSnapshot(for: command)
            try database.run("UPDATE meta SET value = CAST(value AS INTEGER) + 1 WHERE key = 'change_seq'")
            let change = try changeSequence()
            let created = try perform(command, on: current, change: change)
            // Reading the result back before the commit proves the ledger still loads.
            // A failure here rolls the whole command back.
            return (created, try LedgerStore.load(database))
        }
        snapshot = next
        return created
    }

    /// The cached snapshot while it still matches the file, or a fresh one. Call it inside
    /// a transaction.
    ///
    /// Later commands by another connection are picked up here: the IDs a caller holds still
    /// name the same records, or records that are gone. A reset is different. It starts a new
    /// ledger, and importing the same file into it gives new records the IDs of the old ones.
    /// A command written against the old ledger could then change the new one, so it is
    /// refused until the caller has refreshed.
    private func currentSnapshot(for command: LedgerCommand) throws -> LedgerSnapshot {
        let ledgerID = try database.query("SELECT value FROM meta WHERE key = 'ledger_id'") { $0.string(0) }.first
        guard ledgerID == snapshot.ledgerID.sqlText else { throw LedgerError.ledgerReplaced }
        if try changeSequence() == snapshot.changeSequence {
            return snapshot
        }
        let current = try LedgerStore.load(database)
        try checkCurrencies(of: command, against: current)
        return current
    }

    /// Amounts in these commands use the currencies the caller saw in the published
    /// snapshot. A new balance or rate can be used when resolving a draft, but a change
    /// of unit requires the caller to refresh and enter the amount again.
    private func checkCurrencies(of command: LedgerCommand, against current: LedgerSnapshot) throws {
        func checkAccount(_ id: UUID) throws {
            guard snapshot.account(id)?.currency == current.account(id)?.currency else {
                throw LedgerError.currencyChanged
            }
        }
        switch command {
        case .setRate:
            break
        case .setBalance(let accountID, _, _, _):
            try checkAccount(accountID)
        case .recordEntry(let draft), .updateEntry(_, let draft, _):
            try checkAccount(draft.accountID)
            if draft.kind == .transfer {
                if let id = draft.counterAccountID { try checkAccount(id) }
                return // Neither leg is valued in the reporting currency.
            }
        default:
            return
        }
        guard snapshot.reportingCurrency == current.reportingCurrency else {
            throw LedgerError.currencyChanged
        }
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

    /// Writes a consistent copy of the ledger file to `path`, which must not exist yet.
    ///
    /// The copy is taken from the file, not from the published snapshot. When another writer
    /// has reset the ledger since this store last read it, the file holds a ledger its caller
    /// has never shown. That copy is removed again and the call fails with
    /// `LedgerError.ledgerReplaced`, as a command would.
    public func exportCopy(to path: String) throws {
        try database.run("VACUUM INTO ?", [.text(path)])
        do {
            let copy = try SQLiteDatabase(path: path)
            let ledgerID = try copy.query("SELECT value FROM meta WHERE key = 'ledger_id'") { $0.string(0) }.first
            guard ledgerID == snapshot.ledgerID.sqlText else { throw LedgerError.ledgerReplaced }
        } catch {
            try? FileManager.default.removeItem(atPath: path)
            throw error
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

    // MARK: - Commands

    private func perform(_ command: LedgerCommand, on snapshot: LedgerSnapshot, change: Int) throws -> UUID? {
        switch command {
        case .createAccount(let draft):
            let draft = try validated(draft)
            let account = Account(
                id: UUID(), name: draft.name, currency: draft.currency, icon: draft.icon,
                color: draft.color, position: try LedgerStore.place(after: snapshot.accounts.map(\.position).max()),
                isDefault: snapshot.defaultAccount == nil
            )
            try insert(account, change)
            return account.id

        case .updateAccount(let id, let draft, let revision):
            guard let existing = snapshot.account(id) else { throw LedgerError.unknownAccount }
            // The draft repeats every field its editor loaded. If the account was saved again
            // since, a change of icon would put the earlier name and currency back.
            guard (revision ?? self.snapshot.account(id)?.revision) == existing.revision else {
                throw LedgerError.accountChanged
            }
            let draft = try validated(draft, keeping: existing.name)
            if draft.currency != existing.currency, existing.isCurrencyLocked {
                throw LedgerError.currencyLocked
            }
            try database.run(
                """
                UPDATE account SET name = ?, currency = ?, icon = ?, color = ?,
                    revision = \(LedgerStore.nextRevision), change_seq = ? WHERE id = ?
                """,
                [.text(draft.name), .text(draft.currency), .text(draft.icon), .text(draft.color),
                 .integer(change), .text(id.sqlText)]
            )
            return nil

        case .setDefaultAccount(let id, let revision):
            guard let account = snapshot.account(id) else { throw LedgerError.unknownAccount }
            guard !account.isArchived else { throw LedgerError.accountArchived }
            // The star was tapped beside one revision of the account. If the account was
            // saved again since, every new entry would start on an account that nobody has
            // seen here as it is: a euro account renamed and moved to dollars by another
            // writer was made the default one from a sheet that still showed the euros.
            guard (revision ?? self.snapshot.account(id)?.revision) == account.revision else {
                throw LedgerError.accountChanged
            }
            try database.run(
                "UPDATE account SET is_default = 0, revision = \(LedgerStore.nextRevision), change_seq = ? WHERE is_default = 1 AND id <> ?",
                [.integer(change), .text(id.sqlText)]
            )
            try database.run(
                "UPDATE account SET is_default = 1, revision = \(LedgerStore.nextRevision), change_seq = ? WHERE is_default = 0 AND id = ?",
                [.integer(change), .text(id.sqlText)]
            )
            return nil

        case .setAccountArchived(let id, let archived, let revision):
            guard let existing = snapshot.account(id) else { throw LedgerError.unknownAccount }
            // The action was sent from a screen showing one revision of the account. If the
            // account was saved again since, archiving it would also clear a star that
            // another writer has just given it, with nobody having seen it there.
            guard (revision ?? self.snapshot.account(id)?.revision) == existing.revision else {
                throw LedgerError.accountChanged
            }
            try database.run(
                """
                UPDATE account SET archived = ?, is_default = CASE WHEN ? = 1 THEN 0 ELSE is_default END,
                    revision = \(LedgerStore.nextRevision), change_seq = ? WHERE id = ?
                """,
                [.flag(archived), .flag(archived), .integer(change), .text(id.sqlText)]
            )
            return nil

        case .createCategory(let draft):
            let name = try validatedName(draft.name)
            if let parentID = draft.parentID {
                guard let parent = snapshot.category(parentID) else { throw LedgerError.unknownCategory }
                guard parent.parentID == nil else { throw LedgerError.subcategoryNeedsTopLevelParent }
                guard parent.kind == draft.kind else { throw LedgerError.categoryKindMismatch }
            }
            let category = Category(
                id: UUID(), kind: draft.kind, parentID: draft.parentID, name: name, icon: draft.icon,
                color: draft.color, position: try LedgerStore.place(after: snapshot.categories.map(\.position).max())
            )
            try insert(category, change)
            return category.id

        case .updateCategory(let id, let draft, let revision):
            guard let existing = snapshot.category(id) else { throw LedgerError.unknownCategory }
            guard (revision ?? self.snapshot.category(id)?.revision) == existing.revision else {
                throw LedgerError.categoryChanged
            }
            let name = try validatedName(draft.name, keeping: existing.name)
            try database.run(
                """
                UPDATE category SET name = ?, icon = ?, color = ?,
                    revision = \(LedgerStore.nextRevision), change_seq = ? WHERE id = ?
                """,
                [.text(name), .text(draft.icon), .text(draft.color), .integer(change), .text(id.sqlText)]
            )
            return nil

        case .setCategoryArchived(let id, let archived, let revision):
            guard let existing = snapshot.category(id) else { throw LedgerError.unknownCategory }
            // As for an account: the category is archived or restored as it was shown.
            guard (revision ?? self.snapshot.category(id)?.revision) == existing.revision else {
                throw LedgerError.categoryChanged
            }
            try database.run(
                "UPDATE category SET archived = ?, revision = \(LedgerStore.nextRevision), change_seq = ? WHERE id = ?",
                [.flag(archived), .integer(change), .text(id.sqlText)]
            )
            return nil

        case .recordEntry(let draft):
            // An adjustment is the difference the balance action works out. A typed one would
            // be an amount no balance was compared with, and would pass the input bounds by.
            guard draft.kind != .adjustment else { throw LedgerError.adjustmentIsFixed }
            return try record(draft, on: snapshot, change: change)

        case .updateEntry(let id, let draft, let revision):
            guard let existing = snapshot.entry(id) else { throw LedgerError.unknownEntry }
            // The draft was started from one revision of the entry and repeats what it held
            // then. If the entry was saved again since, by another connection or behind an
            // open editor, the draft is refused before anything of the newer entry is replaced.
            guard (revision ?? self.snapshot.entry(id)?.revision) == existing.revision else {
                throw LedgerError.entryChanged
            }
            let resolved = try snapshot.resolve(draft, replacing: existing)
            let sequence = resolved.day == existing.day ? existing.sequence : try nextSequence(on: resolved.day)
            try database.run(
                """
                UPDATE entry SET day = ?, seq = ?, kind = ?, category_id = ?, category_amount = ?,
                    category_currency = ?, reporting_amount = ?, note = ?, origin = ?,
                    revision = \(LedgerStore.nextRevision), change_seq = ? WHERE id = ?
                """,
                [.text(resolved.day.iso), .integer(sequence), .text(resolved.kind.rawValue),
                 .optional(resolved.categoryID?.sqlText), .optional(resolved.categoryAmount?.amount.text),
                 .optional(resolved.categoryAmount?.currency), .text(resolved.reportingAmount.text),
                 .text(resolved.note), .optional(resolved.origin?.rawValue), .integer(change),
                 .text(id.sqlText)]
            )
            try database.run("DELETE FROM posting WHERE entry_id = ?", [.text(id.sqlText)])
            try insert(resolved.postings, entryID: id, change)
            return nil

        case .deleteEntry(let id, let revision):
            guard let existing = snapshot.entry(id) else { throw LedgerError.unknownEntry }
            // The delete was sent from a row or an editor showing one revision of the entry.
            // If the entry was saved again since, what would go is an entry its caller has
            // not seen, so it stays, and no deletion marker is written.
            guard (revision ?? self.snapshot.entry(id)?.revision) == existing.revision else {
                throw LedgerError.entryChanged
            }
            try database.run("DELETE FROM entry WHERE id = ?", [.text(id.sqlText)])
            try database.run(
                "INSERT OR REPLACE INTO tombstone (record_type, record_id, change_seq) VALUES ('entry', ?, ?)",
                [.text(id.sqlText), .integer(change)]
            )
            // The receipt row records the deletion under this change, beside the tombstone.
            try database.run(
                "UPDATE receipt_row SET outcome = ?, revision = \(LedgerStore.nextRevision), change_seq = ? WHERE entry_id = ?",
                [.text(ReceiptRow.Outcome.deleted.rawValue), .integer(change), .text(id.sqlText)]
            )
            return nil

        case .setBalance(let accountID, let target, let day, let note):
            guard let account = snapshot.account(accountID) else { throw LedgerError.unknownAccount }
            guard !account.isArchived else { throw LedgerError.accountArchived }
            // The typed balance is the input. The difference is derived, and two balances
            // within the bounds can be further apart than one typed amount may be long.
            guard target.isWithinInputBounds else { throw LedgerError.amountOutOfBounds }
            let difference = target - snapshot.balance(of: accountID, through: day)
            guard !difference.isZero else { throw LedgerError.nothingToAdjust }
            let draft = EntryDraft(
                kind: .adjustment, day: day, accountID: accountID, amount: difference, note: note,
                origin: .manual
            )
            return try record(draft, on: snapshot, change: change)

        case .setRate(let currency, let day, let value, let replacing):
            // The value was typed as units of the default currency its editor showed. A
            // refresh for an unrelated command can bring this store up to date with a
            // change of that currency, and with no quote on either side nothing else tells
            // the two apart: 1.10 USD per EUR would be saved as 1.10 JPY per EUR.
            if case .quote(_, let target) = replacing, target != snapshot.reportingCurrency {
                throw LedgerError.currencyChanged
            }
            guard CurrencyCode.isValid(currency), currency != snapshot.reportingCurrency else {
                throw LedgerError.invalidCurrency(currency)
            }
            // The rate was entered over the quote in effect on its day, and a field saved as
            // it opened repeats that quote. If another writer saved a different one since,
            // this would put the earlier rate back over it, unseen.
            let seen: Rate?
            switch replacing {
            case .published: seen = self.snapshot.quote(for: currency, on: day)
            case .quote(let quote, _): seen = quote
            }
            guard seen == snapshot.quote(for: currency, on: day) else { throw LedgerError.rateChanged }
            guard value.isPositive else { throw LedgerError.rateNotPositive }
            guard value.isWithinInputBounds else { throw LedgerError.amountOutOfBounds }
            try insert(Rate(currency: currency, day: day, value: value), target: snapshot.reportingCurrency, change)
            return nil

        case .setReportingCurrency(let currency, let replacing):
            guard CurrencyCode.isValid(currency) else { throw LedgerError.invalidCurrency(currency) }
            // The field was filled in from one default currency, and saved as it opened it
            // repeats that one. If another writer has changed the currency since, this
            // would put the earlier one back, and the quotes entered in it with it, unseen.
            guard (replacing ?? self.snapshot.reportingCurrency) == snapshot.reportingCurrency else {
                throw LedgerError.reportingCurrencyChanged
            }
            guard snapshot.hasNoMovements else { throw LedgerError.ledgerNotEmpty }
            // Rates name their target currency, so quotes entered in the old reporting
            // currency stay stored under it and are not read in the new one.
            try setReportingCurrency(currency, change)
            return nil

        case .importBatch(let batch, let replacing):
            guard snapshot.acceptsImport else { throw LedgerError.ledgerNotEmpty }
            // The import sets the default currency, and it was prepared under the one the
            // ledger had then. While the ledger is empty another writer can change it. An
            // import that started from the earlier currency would put it back unseen, and
            // with entries in the ledger Settings could no longer correct it.
            let replaced = replacing ?? ReplacedValuation(self.snapshot)
            guard replaced.reportingCurrency == snapshot.reportingCurrency else {
                throw LedgerError.reportingCurrencyChanged
            }
            try batch.validate()
            try checkQuotes(takenOverBy: batch, named: replaced, in: snapshot)
            try commit(batch, change)
            return batch.receiptID

        case .deleteAllData:
            try database.execute(
                """
                DELETE FROM posting;
                DELETE FROM entry;
                DELETE FROM opening;
                DELETE FROM reporting_opening;
                DELETE FROM receipt_row;
                DELETE FROM receipt_closing;
                DELETE FROM receipt_rate;
                DELETE FROM receipt;
                DELETE FROM category WHERE parent_id IS NOT NULL;
                DELETE FROM category;
                DELETE FROM account;
                DELETE FROM rate;
                DELETE FROM tombstone;
                UPDATE meta SET value = '0' WHERE key = 'change_seq';
                UPDATE meta SET revision = 1, change_seq = 0;
                """
            )
            try database.run("UPDATE meta SET value = ? WHERE key = 'ledger_id'", [.text(UUID().sqlText)])
            return nil
        }
    }

    private func record(_ draft: EntryDraft, on snapshot: LedgerSnapshot, change: Int) throws -> UUID {
        let resolved = try snapshot.resolve(draft)
        let entry = Entry(
            id: UUID(), day: resolved.day, sequence: try nextSequence(on: resolved.day),
            kind: resolved.kind, postings: resolved.postings, categoryID: resolved.categoryID,
            categoryAmount: resolved.categoryAmount, reportingAmount: resolved.reportingAmount,
            note: resolved.note, origin: resolved.origin
        )
        try insert(entry, change)
        return entry.id
    }

    /// An import saves its rates as the active quotes of its balance day. Each takes over
    /// from the quote in effect for its currency by that day, and replaces one saved for the
    /// day itself. A ledger without accounts takes a rate and still takes an import, so
    /// another writer can save one while an import is being prepared: a euro rate of 2 on
    /// the balance day was replaced by the import's 1.25, with nobody having seen the 2.
    ///
    /// So the import names the quotes it takes over from, as a rate saved in Settings does,
    /// and is refused when the file holds another one. A batch in the ledger's default
    /// currency is checked against the quotes of that currency. A batch in another currency
    /// makes that one the default, and quotes that were saved while the ledger had it before
    /// come back into effect with it. No snapshot shows those, so no caller can have named
    /// them: while one would be taken over, the ledger is not empty for this import.
    private func checkQuotes(
        takenOverBy batch: ImportBatch, named replaced: ReplacedValuation, in snapshot: LedgerSnapshot
    ) throws {
        for rate in batch.rates {
            if batch.reportingCurrency == snapshot.reportingCurrency {
                let held = snapshot.quote(for: rate.currency, on: batch.cutoffDay)
                guard replaced.quote(for: rate.currency, on: batch.cutoffDay) == held else {
                    throw LedgerError.rateChanged
                }
            } else {
                let waiting = try database.query(
                    "SELECT day FROM rate WHERE currency = ? AND target = ?",
                    [.text(rate.currency), .text(batch.reportingCurrency)]
                ) { try LedgerStore.value(LedgerDay(iso: $0.string(0))) }
                guard !waiting.contains(where: { $0 <= batch.cutoffDay }) else {
                    throw LedgerError.ledgerNotEmpty
                }
            }
        }
    }

    private func commit(_ batch: ImportBatch, _ change: Int) throws {
        let receipt = batch.receiptID.sqlText
        try setReportingCurrency(batch.reportingCurrency, change)
        try database.run(
            "INSERT INTO receipt (id, file_digest, cutoff_day, reporting_currency, change_seq) VALUES (?, ?, ?, ?, ?)",
            [.text(receipt), .text(batch.fileDigest), .text(batch.cutoffDay.iso),
             .text(batch.reportingCurrency), .integer(change)]
        )
        // An opening or a posting locks its account's currency. Imported accounts start locked.
        var locked = Set(batch.openings.map(\.accountID))
        for entry in batch.entries {
            locked.formUnion(entry.postings.map(\.accountID))
        }
        for var account in batch.accounts {
            account.isCurrencyLocked = account.isCurrencyLocked || locked.contains(account.id)
            try insert(account, change)
        }
        for category in batch.categories {
            try insert(category, change)
        }
        for entry in batch.entries {
            try insert(entry, change)
        }
        for opening in batch.openings {
            try database.run(
                "INSERT INTO opening (id, account_id, amount, receipt_id, change_seq) VALUES (?, ?, ?, ?, ?)",
                [.text(opening.id.sqlText), .text(opening.accountID.sqlText), .text(opening.amount.text),
                 .text(receipt), .integer(change)]
            )
        }
        if let opening = batch.reportingOpening {
            try database.run(
                """
                INSERT INTO reporting_opening
                    (id, currency, amount, cutoff_day, cutoff_value, method, receipt_id, change_seq)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [.text(opening.id.sqlText), .text(opening.currency), .text(opening.amount.text),
                 .text(opening.cutoffDay.iso), .text(opening.cutoffValue.text), .text(opening.method.rawValue),
                 .text(receipt), .integer(change)]
            )
        }
        for rate in batch.rates {
            // The active quote can be edited later. The receipt's copy is the evidence of what
            // valued this import and is never updated.
            try insert(rate, target: batch.reportingCurrency, change)
            try database.run(
                "INSERT INTO receipt_rate (receipt_id, currency, target, day, value) VALUES (?, ?, ?, ?, ?)",
                [.text(receipt), .text(rate.currency), .text(batch.reportingCurrency), .text(rate.day.iso),
                 .text(rate.value.text)]
            )
        }
        for row in batch.rows {
            let source = String(decoding: try JSONEncoder().encode(row.source), as: UTF8.self)
            try database.run(
                """
                INSERT INTO receipt_row
                    (receipt_id, ordinal, id, day, fingerprint, outcome, entry_id, source, error, change_seq)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [.text(receipt), .integer(row.ordinal), .text(row.id.sqlText), .optional(row.day?.iso),
                 .optional(row.fingerprint), .text(row.outcome.rawValue), .optional(row.entryID?.sqlText),
                 .text(source), .optional(row.error), .integer(change)]
            )
        }
        for closing in batch.closings {
            try database.run(
                """
                INSERT INTO receipt_closing (receipt_id, ordinal, name, balance, currency, account_id)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                [.text(receipt), .integer(closing.ordinal), .text(closing.name), .text(closing.balance.text),
                 .text(closing.currency), .text(closing.accountID.sqlText)]
            )
        }
    }

    // MARK: - Rows

    private func insert(_ account: Account, _ change: Int) throws {
        try database.run(
            """
            INSERT INTO account
                (id, name, currency, icon, color, position, is_default, archived, currency_locked, revision, change_seq)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(account.id.sqlText), .text(account.name), .text(account.currency), .text(account.icon),
             .text(account.color), .integer(account.position), .flag(account.isDefault),
             .flag(account.isArchived), .flag(account.isCurrencyLocked), .integer(account.revision),
             .integer(change)]
        )
    }

    private func insert(_ category: LedgerCore.Category, _ change: Int) throws {
        try database.run(
            """
            INSERT INTO category (id, kind, parent_id, name, icon, color, position, archived, revision, change_seq)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(category.id.sqlText), .text(category.kind.rawValue), .optional(category.parentID?.sqlText),
             .text(category.name), .text(category.icon), .text(category.color), .integer(category.position),
             .flag(category.isArchived), .integer(category.revision), .integer(change)]
        )
    }

    private func insert(_ entry: Entry, _ change: Int) throws {
        try database.run(
            """
            INSERT INTO entry (id, day, seq, kind, category_id, category_amount, category_currency,
                reporting_amount, note, tags, origin, receipt_id, source_ordinal, revision, change_seq)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(entry.id.sqlText), .text(entry.day.iso), .integer(entry.sequence), .text(entry.kind.rawValue),
             .optional(entry.categoryID?.sqlText), .optional(entry.categoryAmount?.amount.text),
             .optional(entry.categoryAmount?.currency), .text(entry.reportingAmount.text), .text(entry.note),
             .text(entry.tags), .optional(entry.origin?.rawValue), .optional(entry.receiptID?.sqlText),
             .optional(entry.sourceOrdinal), .integer(entry.revision), .integer(change)]
        )
        try insert(entry.postings, entryID: entry.id, change)
    }

    /// Saves an entry's postings. An account's first posting locks its currency for good, in
    /// the same transaction, so the lock outlives the entry that set it.
    private func insert(_ postings: [Posting], entryID: UUID, _ change: Int) throws {
        for (leg, posting) in postings.enumerated() {
            try database.run(
                "INSERT INTO posting (entry_id, leg, account_id, amount) VALUES (?, ?, ?, ?)",
                [.text(entryID.sqlText), .integer(leg), .text(posting.accountID.sqlText), .text(posting.amount.text)]
            )
            try database.run(
                """
                UPDATE account SET currency_locked = 1, revision = \(LedgerStore.nextRevision), change_seq = ?
                WHERE id = ? AND currency_locked = 0
                """,
                [.integer(change), .text(posting.accountID.sqlText)]
            )
        }
    }

    /// Saves the active quote for a currency pair and day, replacing an earlier one.
    private func insert(_ rate: Rate, target: String, _ change: Int) throws {
        try database.run(
            """
            INSERT INTO rate (currency, target, day, value, change_seq) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (currency, target, day) DO UPDATE SET
                value = excluded.value, revision = \(LedgerStore.nextRevision), change_seq = excluded.change_seq
            """,
            [.text(rate.currency), .text(target), .text(rate.day.iso), .text(rate.value.text), .integer(change)]
        )
    }

    /// Saves the default currency under this change when it differs from the stored one, so a
    /// scan for changed records finds it like any other.
    private func setReportingCurrency(_ currency: String, _ change: Int) throws {
        try database.run(
            """
            UPDATE meta SET value = ?, revision = \(LedgerStore.nextRevision), change_seq = ?
            WHERE key = 'reporting_currency' AND value <> ?
            """,
            [.text(currency), .integer(change), .text(currency)]
        )
    }

    /// A row's next revision, as the SQL that sets it.
    ///
    /// Every change advances the revision, and a command that names an earlier one is
    /// refused by it. Past the largest integer SQLite adds in floating point, and the sum
    /// reads back as the number it started from: the change would be saved under the
    /// revision it replaced, and a delete that named that revision would remove it unseen.
    /// A revision that cannot advance gives no value here instead. The column takes none,
    /// so the statement fails and the command is rolled back.
    private static let nextRevision =
        "CASE WHEN typeof(revision) = 'integer' AND revision < \(Int64.max) THEN revision + 1 END"

    /// The place in an order that follows the last one in use: the position of a new
    /// account or category, or the sequence of a new entry within its day.
    ///
    /// An import keeps the places it brings within the number of its records. A file from
    /// elsewhere can still hold the largest integer, which nothing can follow. The sum is
    /// checked, so such a file gets an error where an unchecked one stopped the app.
    private static func place(after last: Int?) throws -> Int {
        guard let last else { return 0 }
        let (next, overflow) = last.addingReportingOverflow(1)
        guard !overflow else { throw LedgerError.orderExhausted }
        return next
    }

    private func nextSequence(on day: LedgerDay) throws -> Int {
        let last = try database.query("SELECT MAX(seq) FROM entry WHERE day = ?", [.text(day.iso)]) {
            $0.optionalInt(0)
        }
        return try LedgerStore.place(after: last.first ?? nil)
    }

    private func validated(_ draft: AccountDraft, keeping stored: String? = nil) throws -> AccountDraft {
        var draft = draft
        draft.name = try validatedName(draft.name, keeping: stored)
        guard CurrencyCode.isValid(draft.currency) else { throw LedgerError.invalidCurrency(draft.currency) }
        return draft
    }

    /// A typed name without the space around it. An edit that repeats the `stored` name keeps
    /// it as it is. An import tells names apart that differ only in that space, and a change
    /// of icon or color must not rename one of them into the other.
    private func validatedName(_ name: String, keeping stored: String? = nil) throws -> String {
        if let stored, name == stored { return stored }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LedgerError.emptyName }
        return trimmed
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
                method: try value(ReportingOpening.Method(rawValue: row.string(5)))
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
