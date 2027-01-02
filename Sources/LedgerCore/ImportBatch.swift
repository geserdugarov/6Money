import Foundation

/// Everything one file import adds to an empty ledger. The store checks it with `validate()`
/// and commits it in one transaction.
public struct ImportBatch: Sendable {
    public var receiptID: UUID
    /// Lowercase hex SHA-256 of the file bytes.
    public var fileDigest: String
    /// The day the file's closing balances describe.
    public var cutoffDay: LedgerDay
    public var reportingCurrency: String
    public var accounts: [Account]
    public var categories: [Category]
    public var entries: [Entry]
    public var openings: [ImportedOpening]
    public var reportingOpening: ReportingOpening?
    /// The quotes that valued the import, in `reportingCurrency` on `cutoffDay`. They become
    /// the active rates, and the receipt keeps its own copy that later edits leave alone.
    public var rates: [Rate]
    /// One element per transaction record in the file, applied or not.
    public var rows: [ReceiptRow]
    public var closings: [ReceiptClosing]

    public init(
        receiptID: UUID, fileDigest: String, cutoffDay: LedgerDay, reportingCurrency: String,
        accounts: [Account], categories: [Category], entries: [Entry], openings: [ImportedOpening],
        reportingOpening: ReportingOpening?, rates: [Rate], rows: [ReceiptRow],
        closings: [ReceiptClosing]
    ) {
        self.receiptID = receiptID
        self.fileDigest = fileDigest
        self.cutoffDay = cutoffDay
        self.reportingCurrency = reportingCurrency
        self.accounts = accounts
        self.categories = categories
        self.entries = entries
        self.openings = openings
        self.reportingOpening = reportingOpening
        self.rates = rates
        self.rows = rows
        self.closings = closings
    }
}

extension ImportBatch {
    /// Checks that the batch holds something and that its records fit together, so committing
    /// it cannot leave a ledger that fails to load, or one that contradicts its own receipt.
    ///
    /// The batch is a value with public fields. What the planner works out is checked again
    /// here: the file rows are numbered from zero without a gap, every one carries the ID
    /// made from the file's digest and its number, and the day of its own date field, and
    /// keeps to the cutoff day, an applied row and its entry name each other, the entry
    /// carries the ID made from that row's number, the fields that row keeps read as a
    /// record the file decoder takes and are the ones its fingerprint was made from, the
    /// entry moves what those fields record and carries their note and tags, the income or
    /// expense made from a row is worth what that row records, the closing rows are
    /// numbered from zero, each with a name and a balance the file reader takes, each
    /// account reaches the closing balance the receipt records for it, and closing balances
    /// come with an opening value that, with the entries, makes what they are worth.
    ///
    /// The file's bytes are not here to be read again. A batch that describes another file
    /// under this one's digest, whole and in agreement with itself, cannot be told from the
    /// planner's.
    ///
    /// The records are new, so each starts at its first revision, and the order they bring
    /// stays within their own number. A later change adds one to a revision, and a new
    /// account or category takes the position after the last: a batch that set either to the
    /// largest integer left a record whose changes no longer advanced its revision, and a
    /// ledger that stopped at the next account.
    public func validate() throws {
        func invalid(_ reason: String) -> LedgerError { .invalidImport(reason) }
        let unrevised = "An imported record does not start at its first revision."
        let misplaced = "An imported record has a place in the order that is outside the import."
        guard !accounts.isEmpty else { throw invalid("The file has no accounts or transactions.") }
        guard CurrencyCode.isValid(reportingCurrency) else {
            throw LedgerError.invalidCurrency(reportingCurrency)
        }

        var accountCurrencies: [UUID: String] = [:]
        var hasDefault = false
        for account in accounts {
            guard accountCurrencies.updateValue(account.currency, forKey: account.id) == nil else {
                throw invalid("An account appears twice.")
            }
            if account.isDefault {
                guard !account.isArchived, !hasDefault else {
                    throw invalid("Only one active account can be the default.")
                }
                hasDefault = true
            }
            guard !account.name.isEmpty else { throw LedgerError.emptyName }
            guard CurrencyCode.isValid(account.currency) else {
                throw LedgerError.invalidCurrency(account.currency)
            }
            guard account.revision == 1 else { throw invalid(unrevised) }
            guard accounts.indices.contains(account.position) else { throw invalid(misplaced) }
        }

        var categoryKinds: [UUID: CategoryKind] = [:]
        var topLevelCategories = Set<UUID>()
        for category in categories {
            guard categoryKinds.updateValue(category.kind, forKey: category.id) == nil else {
                throw invalid("A category appears twice.")
            }
            if category.parentID == nil {
                topLevelCategories.insert(category.id)
            }
            // A category made by hand needs a name, and an edit of its icon or color keeps
            // the stored one as it is. An empty name would stay for good, on a tile and a
            // report line that say nothing.
            guard !category.name.isEmpty else { throw LedgerError.emptyName }
            guard category.revision == 1 else { throw invalid(unrevised) }
            guard categories.indices.contains(category.position) else { throw invalid(misplaced) }
        }
        for category in categories {
            guard let parentID = category.parentID else { continue }
            guard categoryKinds[parentID] == category.kind else {
                throw invalid("A subcategory has no parent of its kind.")
            }
            // Reports roll a subcategory up one level. Under another subcategory, or under
            // itself, its entries would count toward the period total and toward no category.
            guard topLevelCategories.contains(parentID) else {
                throw invalid("A subcategory sits under another subcategory.")
            }
        }

        var entriesByID: [UUID: Entry] = [:]
        for entry in entries {
            guard entriesByID.updateValue(entry, forKey: entry.id) == nil else {
                throw invalid("An entry appears twice.")
            }
            guard entry.revision == 1 else { throw invalid(unrevised) }
            // The place within its day. The next entry of that day takes the one after it.
            guard entries.indices.contains(entry.sequence) else { throw invalid(misplaced) }
            guard entry.postings.count == (entry.kind == .transfer ? 2 : 1) else {
                throw invalid("An entry has the wrong number of postings.")
            }
            guard entry.postings.allSatisfy({ accountCurrencies[$0.accountID] != nil }) else {
                throw invalid("An entry names an account outside the import.")
            }
            // The closing balances are true at the end of the cutoff day, and every opening is
            // worked out from the movements up to it. A later entry would move the balances
            // away from the ones the receipt says it reconciled.
            guard entry.day <= cutoffDay else {
                throw invalid("An entry is dated after the day of the closing balances.")
            }
            // An amount on an account has the limits of one typed into the entry form, which
            // the CSV decoder applies too. A longer one could be committed and then never
            // saved again, not even to change its note. An adjustment is a difference the
            // ledger works out, and a value in the default currency is a product. Neither
            // was typed, so neither has these limits.
            if entry.kind != .adjustment {
                guard entry.postings.allSatisfy(\.amount.isWithinInputBounds) else {
                    throw invalid("An entry has an amount with too many digits.")
                }
            }
            // The CSV permits zero on either side. Only a movement in the wrong
            // direction is invalid, including one in the reporting currency.
            let native = entry.postings[0].amount
            switch entry.kind {
            case .income, .expense:
                guard let categoryID = entry.categoryID,
                      categoryKinds[categoryID]?.rawValue == entry.kind.rawValue else {
                    throw invalid("An entry has no category of its kind.")
                }
                let correctDirection = entry.kind == .income
                    ? native >= .zero && entry.reportingAmount >= .zero
                    : native <= .zero && entry.reportingAmount <= .zero
                guard correctDirection, (entry.categoryAmount?.amount ?? .zero) >= .zero else {
                    throw invalid("An income or expense has an amount in the wrong direction.")
                }
            case .transfer, .adjustment:
                guard entry.categoryID == nil else {
                    throw invalid("A transfer or adjustment carries a category.")
                }
            }
            if entry.kind == .adjustment {
                // What the ledger holds its own adjustments to. The origin says why one
                // exists. One that moves nothing could be committed and then never saved
                // again, not even to change its note.
                guard entry.origin != nil else {
                    throw invalid("A balance adjustment does not say where it comes from.")
                }
                guard !native.isZero else { throw invalid("A balance adjustment moves nothing.") }
                // Its value is the movement at a rate, so it points the same way or is zero.
                let correctDirection = native.isPositive
                    ? entry.reportingAmount >= .zero : entry.reportingAmount <= .zero
                guard correctDirection else {
                    throw invalid("A balance adjustment has a value in the wrong direction.")
                }
            } else {
                guard entry.origin == nil else {
                    throw invalid("Only a balance adjustment has an origin.")
                }
            }
            if entry.kind == .transfer {
                // Both legs on one account would net to a single posting that no later edit
                // could save again.
                guard entry.postings[0].accountID != entry.postings[1].accountID else {
                    throw invalid("A transfer moves money from an account to itself.")
                }
                guard native <= .zero, entry.postings[1].amount >= .zero else {
                    throw invalid("A transfer must debit the source and credit the destination.")
                }
                // A transfer moves nothing in or out across all accounts. A value here would
                // be counted as a flow.
                guard entry.reportingAmount.isZero else {
                    throw invalid("A transfer carries a value in the default currency.")
                }
            }
        }

        var openingAmounts: [UUID: Amount] = [:]
        for opening in openings {
            guard accountCurrencies[opening.accountID] != nil,
                  openingAmounts.updateValue(opening.amount, forKey: opening.accountID) == nil else {
                throw invalid("An opening balance has no account of its own.")
            }
        }
        if let reportingOpening {
            guard reportingOpening.currency == reportingCurrency else {
                throw invalid("The opening value is not in the default currency.")
            }
            // It is the value of the closing balances, so it belongs to their day.
            guard reportingOpening.cutoffDay == cutoffDay else {
                throw invalid("The opening value is for another day than the closing balances.")
            }
        }
        var rateValues: [String: Amount] = [reportingCurrency: .one]
        for rate in rates {
            // The same limits as a rate saved in Settings, so an imported one can be saved
            // again unchanged.
            guard rate.value.isPositive, rate.value.isWithinInputBounds,
                  CurrencyCode.isValid(rate.currency), rate.currency != reportingCurrency else {
                throw invalid("An exchange rate cannot be used.")
            }
            guard rate.day == cutoffDay else {
                throw invalid("An exchange rate is for another day than the closing balances.")
            }
            guard rateValues.updateValue(rate.value, forKey: rate.currency) == nil else {
                throw invalid("A currency has two exchange rates.")
            }
        }

        // Whether an entry is the movement its file row records: of that type, with the
        // row's first amount on an account in its currency, added by income and taken by
        // an expense or a transfer, and with the row's second amount on the other side.
        // That is the category side of income and an expense, and the account a transfer
        // arrives on.
        func moves(_ entry: Entry, _ recorded: LegacyRecord) -> Bool {
            func holds(_ posting: Posting, _ amount: Amount, _ currency: String) -> Bool {
                posting.amount == amount && accountCurrencies[posting.accountID] == currency
            }
            guard entry.kind == recorded.kind.entryKind else { return false }
            let (first, second) = (recorded.amount, recorded.amount2)
            switch recorded.kind {
            case .income:
                return holds(entry.postings[0], first.amount, first.currency) && entry.categoryAmount == second
            case .expense:
                return holds(entry.postings[0], first.amount.negated, first.currency)
                    && entry.categoryAmount == second
            case .transfer:
                return holds(entry.postings[0], first.amount.negated, first.currency)
                    && holds(entry.postings[1], second.amount, second.currency)
            }
        }

        // An ordinal is the row's place among the file's transaction records, counted from
        // zero, and every such record has a row here, applied or set aside. So the ordinals
        // are the places of `rows`, each one once. A later import knows a record by its
        // ordinal, and the record IDs are derived from it: a row and its entry that both
        // said -2 agreed with each other and were committed, and the receipt then named a
        // record that no file has.
        var ordinals = Set<Int>()
        for row in rows {
            guard rows.indices.contains(row.ordinal), ordinals.insert(row.ordinal).inserted else {
                throw invalid("The file rows are not numbered from zero, each with a number of its own.")
            }
        }
        // A row's ID is made from the file's digest and the row's ordinal, so it says which
        // record the row is. Numbers that are each used once can still be exchanged: the
        // first and the fourth row with each other's ordinal, and their entries with them,
        // agreed on every count above and below, and deleting the fourth record's entry
        // then marked the receipt's first row. The ID is of the ordinal the row carries.
        for row in rows {
            guard row.id == ImportIdentity.recordID(
                tag: "receipt-row", fileDigest: fileDigest, key: ["\(row.ordinal)"]
            ) else {
                throw invalid("A file row does not carry the ID of its number in the file.")
            }
        }

        var linkedEntries = Set<UUID>()
        for row in rows {
            // The day is read from the row's date field, which the receipt keeps as the first
            // of its source fields. A day that was cleared or moved would let a cutoff pass
            // before a day the file reaches.
            guard row.day == row.source.first.flatMap(LedgerDay.init(legacyCSV:)) else {
                throw invalid("A file row does not carry the day of its date field.")
            }
            // A row set aside for another error still shows that the file reaches its day.
            // With the cutoff before it, the closing balances would be taken for a day the
            // file had already moved past.
            if let day = row.day, day > cutoffDay {
                throw invalid("A file row is dated after the day of the closing balances.")
            }
            switch row.outcome {
            case .applied:
                // Deleting an entry marks the row that names it. A row that named another
                // entry would stay applied beside the tombstone of the one it was made into.
                guard let entryID = row.entryID, let entry = entriesByID[entryID],
                      entry.receiptID == receiptID, entry.sourceOrdinal == row.ordinal,
                      entry.day == row.day, linkedEntries.insert(entryID).inserted else {
                    throw invalid("An applied file row does not match the entry made from it.")
                }
                // The entry's ID is made from the digest and the ordinal as well, so a
                // later import of the file finds the entry of each record under it.
                guard entryID == ImportIdentity.recordID(
                    tag: "transaction", fileDigest: fileDigest, key: ["\(row.ordinal)"]
                ) else {
                    throw invalid("An entry made from a file row does not carry the ID of that row's number in the file.")
                }
                // The receipt keeps the row's fields as the file has them, and they are
                // read here the way the file was: through the decoder that set its rows
                // aside. A row it would not take was never applied. One whose account
                // label was cleared, or whose transfer names one account twice in one
                // currency, would leave an applied receipt for a record no import makes
                // an entry from. Which account of the batch a label was mapped to is not
                // read from it, and a renamed account still matches its row.
                guard case .success(let recorded) = LegacyRecord.decode(row.source) else {
                    throw invalid("An applied file row does not read as a transaction the import takes.")
                }
                // The fingerprint is what a later import knows the row by. It is of the
                // kept fields or it is of nothing: with an amount changed in the fields,
                // in the posting and in the opening together, everything below agrees,
                // and the receipt would still carry the fingerprint of the first amount.
                guard row.fingerprint == recorded.fingerprint else {
                    throw invalid("An applied file row does not carry the fingerprint of the fields it keeps.")
                }
                // The entry is a field of the batch like any other. The totals below
                // cannot tell which row an amount belongs to: two expenses of 10 and 30
                // with their amounts exchanged add up as before, on every account and
                // across them, and the first day then reports 30 beside a row that
                // records 10. So the entry is held to its own row here, before anything
                // is worked out from it.
                guard moves(entry, recorded) else {
                    throw invalid("An entry made from a file row does not carry the type, the amounts and the currencies that row records.")
                }
                // The note and the tags are the row's last two fields. Nothing maps them on
                // the way in, as it can an account label, so the entry starts with them as
                // the file has them. Search finds an entry by both: with either changed in
                // the batch, and every amount as it was, the entry was committed under text
                // its own receipt row does not record. An edit after the import changes
                // the entry and leaves the row, and does not pass through here.
                guard entry.note == recorded.notes, entry.tags == recorded.tags else {
                    throw invalid("An entry made from a file row does not carry the note and the tags that row records.")
                }
                // Income and an expense are then valued the way the import values a row:
                // the second amount where the file records it in the default currency,
                // else the first where the account is in that currency, else the second
                // at the batch's rate for its currency.
                if recorded.kind != .transfer {
                    let worth: Amount?
                    if recorded.amount2.currency == reportingCurrency {
                        worth = recorded.amount2.amount
                    } else if recorded.amount.currency == reportingCurrency {
                        worth = recorded.amount.amount
                    } else {
                        worth = rateValues[recorded.amount2.currency].map(recorded.amount2.amount.multiplied(by:))
                    }
                    guard let worth, entry.reportingAmount == (recorded.kind == .income ? worth : worth.negated) else {
                        throw invalid("An income or expense from the file is not valued at the amount the file records or at the import's rate.")
                    }
                }
            case .skippedWithError:
                guard row.entryID == nil else { throw invalid("A skipped file row names an entry.") }
            case .deleted:
                // Only deleting an imported entry marks its row, under that deletion's change.
                throw invalid("A file row is marked as deleted before it is imported.")
            }
        }
        for entry in entries where entry.receiptID != nil || entry.sourceOrdinal != nil {
            guard linkedEntries.contains(entry.id) else {
                throw invalid("An entry names a file row that is not its own.")
            }
        }

        // The receipt keeps each closing balance as what its account held at the end of the
        // cutoff day. The opening and the postings, all dated by then, have to make it.
        var movements: [UUID: Amount] = [:]
        var contributions = Amount.zero
        for entry in entries {
            for posting in entry.postings {
                movements[posting.accountID, default: .zero] += posting.amount
            }
            contributions += entry.reportingAmount
        }
        var closed = Set<UUID>()
        var closingOrdinals = Set<Int>()
        var closingValue: Amount? = .zero
        for closing in closings {
            guard accountCurrencies[closing.accountID] == closing.currency,
                  closed.insert(closing.accountID).inserted else {
                throw invalid("A closing balance has no account of its own.")
            }
            // A closing row is a record of the file's balance table, and the receipt keeps
            // it as the file reader takes one: numbered by its place in that table, with
            // the name the file gives the account and a balance within the limits of a
            // typed amount. The sums below hold for a row numbered -1, for one without a
            // name, and, with the opening moved along, for a balance longer than any the
            // reader takes. Its currency is its account's, which is a valid code.
            guard closings.indices.contains(closing.ordinal), closingOrdinals.insert(closing.ordinal).inserted else {
                throw invalid("The closing balances are not numbered from zero, each with a number of its own.")
            }
            guard !closing.name.isEmpty else { throw invalid("A closing balance names no account.") }
            guard closing.balance.isWithinInputBounds else {
                throw invalid("A closing balance has too many digits.")
            }
            guard let opening = openingAmounts[closing.accountID] else {
                throw invalid("A closing balance has no opening balance to work back to.")
            }
            guard opening + (movements[closing.accountID] ?? .zero) == closing.balance else {
                throw invalid("An account does not reach its closing balance.")
            }
            closingValue = rateValues[closing.currency].flatMap { rate in
                closingValue.map { $0 + closing.balance.multiplied(by: rate) }
            }
        }
        guard let reportingOpening else {
            // Closing balances state a value to work back from. Without an opening value the
            // recorded balance would start at zero and end the cutoff day short of them.
            guard closings.isEmpty else {
                throw invalid("The closing balances have no opening value in the default currency.")
            }
            return
        }
        // The opening value is what the closing balances were worth minus what the entries
        // contributed, so the recorded balance ends the cutoff day at that worth.
        guard reportingOpening.amount + contributions == reportingOpening.cutoffValue else {
            throw invalid("The opening value and the entries do not make the value of the closing balances.")
        }
        switch reportingOpening.method {
        case .rates:
            // Valued with rates, that worth is the closing balances at the batch's own rates.
            // A batch without closing balances states nothing to value, and a worth of zero
            // for it would be made up.
            guard !closings.isEmpty else {
                throw invalid("The opening value is worked out from closing balances, and the import has none.")
            }
            guard closingValue == reportingOpening.cutoffValue else {
                throw invalid("The closing balances are not worth what the opening value was worked out from.")
            }
        case .total:
            // A total that was supplied has no rates to be checked against.
            break
        }
    }
}

public struct ImportedOpening: Sendable, Hashable {
    public var id: UUID
    public var accountID: UUID
    public var amount: Amount

    public init(id: UUID, accountID: UUID, amount: Amount) {
        self.id = id
        self.accountID = accountID
        self.amount = amount
    }
}

/// What happened to one transaction record of an imported file.
public struct ReceiptRow: Sendable, Hashable {
    public enum Outcome: String, Sendable {
        case applied
        case skippedWithError = "skipped_error"
        case deleted
    }

    public var id: UUID
    /// Zero-based position among the file's transaction records.
    public var ordinal: Int
    /// The day in the record's date field, or nil when that field is unreadable. An applied
    /// row keeps the day its entry was imported on, whatever an edit does to the entry later.
    /// A skipped row keeps the day too: the file reaches it, so the cutoff cannot be earlier.
    public var day: LedgerDay?
    /// SHA-256 of the canonical source fields. Nil when the record failed validation.
    public var fingerprint: String?
    public var outcome: Outcome
    public var entryID: UUID?
    /// The decoded source fields, kept so a later version can reconcile from the originals.
    public var source: [String]
    public var error: String?

    public init(
        id: UUID, ordinal: Int, day: LedgerDay?, fingerprint: String?, outcome: Outcome, entryID: UUID?,
        source: [String], error: String?
    ) {
        self.id = id
        self.ordinal = ordinal
        self.day = day
        self.fingerprint = fingerprint
        self.outcome = outcome
        self.entryID = entryID
        self.source = source
        self.error = error
    }
}

/// One row of an imported file's closing-balance table.
public struct ReceiptClosing: Sendable, Hashable {
    public var ordinal: Int
    public var name: String
    public var balance: Amount
    public var currency: String
    public var accountID: UUID

    public init(ordinal: Int, name: String, balance: Amount, currency: String, accountID: UUID) {
        self.ordinal = ordinal
        self.name = name
        self.balance = balance
        self.currency = currency
        self.accountID = accountID
    }
}
