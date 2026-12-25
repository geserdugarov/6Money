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
    /// it cannot leave a ledger that fails to load.
    public func validate() throws {
        func invalid(_ reason: String) -> LedgerError { .invalidImport(reason) }
        guard !accounts.isEmpty else { throw invalid("The file has no accounts or transactions.") }
        guard CurrencyCode.isValid(reportingCurrency) else {
            throw LedgerError.invalidCurrency(reportingCurrency)
        }

        var accountIDs = Set<UUID>()
        var hasDefault = false
        for account in accounts {
            guard accountIDs.insert(account.id).inserted else { throw invalid("An account appears twice.") }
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

        var entryIDs = Set<UUID>()
        for entry in entries {
            guard entryIDs.insert(entry.id).inserted else { throw invalid("An entry appears twice.") }
            guard entry.postings.count == (entry.kind == .transfer ? 2 : 1) else {
                throw invalid("An entry has the wrong number of postings.")
            }
            guard entry.postings.allSatisfy({ accountIDs.contains($0.accountID) }) else {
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

        var opened = Set<UUID>()
        for opening in openings {
            guard accountIDs.contains(opening.accountID), opened.insert(opening.accountID).inserted else {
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
    /// SHA-256 of the canonical source fields. Nil when the record failed validation.
    public var fingerprint: String?
    public var outcome: Outcome
    public var entryID: UUID?
    /// The decoded source fields, kept so a later version can reconcile from the originals.
    public var source: [String]
    public var error: String?

    public init(
        id: UUID, ordinal: Int, fingerprint: String?, outcome: Outcome, entryID: UUID?,
        source: [String], error: String?
    ) {
        self.id = id
        self.ordinal = ordinal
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
