import Foundation
import LedgerCore

public struct ImportOptions: Sendable, Equatable {
    public var reportingCurrency: String
    /// The day the closing balances describe. No transaction may be later.
    public var cutoffDay: LedgerDay
    /// Reporting units per unit of each foreign currency.
    public var rates: [String: Amount]

    public init(reportingCurrency: String, cutoffDay: LedgerDay, rates: [String: Amount] = [:]) {
        self.reportingCurrency = reportingCurrency
        self.cutoffDay = cutoffDay
        self.rates = rates
    }
}

/// What a file holds, shown before anything is saved.
public struct ImportPreview: Sendable, Equatable {
    /// An account named by a transaction and missing from the closing table.
    public struct UnlistedAccount: Sendable, Hashable {
        public var name: String
        public var currency: String
    }

    public var incomeCount = 0
    public var expenseCount = 0
    public var transferCount = 0
    public var invalidRows: [LegacyExport.InvalidRow] = []
    public var closingCount = 0
    /// Accounts the transactions use that have no closing balance, in the order they first
    /// appear. The import cannot infer their openings. It assumes zero and archives them, so
    /// the user is told before committing.
    public var unlistedAccounts: [UnlistedAccount] = []
    /// Every currency code in the file, in ASCII order.
    public var currencies: [String] = []
    /// The currency most income and expense rows are valued in.
    public var proposedReportingCurrency: String?
    /// The earliest and latest readable days among the transaction rows, including rows that
    /// will be skipped for another reason. The latest is the suggested cutoff. Both are nil
    /// for a file with no dated rows, whose cutoff the user must supply.
    public var firstDay: LedgerDay?
    public var lastDay: LedgerDay?

    public init() {}
}

public enum ImportPlanError: Error, Equatable, Sendable {
    case duplicateClosingAccount(name: String, currency: String)
    /// Rows dated after the cutoff, counting rows that would be skipped for another reason.
    case rowsAfterCutoff(count: Int, latest: LedgerDay)
    case nothingToImport
    case missingRate(String)
    /// A rate with more digits than a rate saved in Settings may have.
    case rateOutOfBounds(String)
    case invalidReportingCurrency(String)
}

extension ImportPlanError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .duplicateClosingAccount(let name, let currency):
            return "The file lists two accounts named “\(name)” in \(currency). This version cannot tell them apart."
        case .rowsAfterCutoff(let count, let latest):
            return "\(count) rows are dated after the balance day. The latest is \(latest.iso)."
        case .nothingToImport:
            return "This file has no accounts or transactions to import."
        case .missingRate(let currency):
            return "Enter a rate for \(currency)."
        case .rateOutOfBounds(let currency):
            return "The rate for \(currency) has too many digits. Use at most \(Amount.maxIntegerDigits) before the decimal point and \(Amount.maxFractionDigits) after it."
        case .invalidReportingCurrency(let currency):
            return "\(currency) is not a currency code."
        }
    }
}

/// Turns a decoded export into the records an empty ledger needs.
public enum ImportPlanner {
    public static func preview(_ export: LegacyExport) -> ImportPreview {
        var preview = ImportPreview()
        var currencies = Set<String>()
        var valuationCounts: [String: Int] = [:]
        for transaction in export.transactions {
            switch transaction.kind {
            case .income: preview.incomeCount += 1
            case .expense: preview.expenseCount += 1
            case .transfer: preview.transferCount += 1
            }
            if transaction.kind != .transfer {
                valuationCounts[transaction.currency2, default: 0] += 1
            }
            currencies.insert(transaction.currency)
            currencies.insert(transaction.currency2)
        }
        for day in sourceDays(export) {
            preview.firstDay = min(preview.firstDay ?? day, day)
            preview.lastDay = max(preview.lastDay ?? day, day)
        }
        var closingCounts: [String: Int] = [:]
        var seen = Set<AccountKey>()
        for closing in export.closings {
            currencies.insert(closing.currency)
            closingCounts[closing.currency, default: 0] += 1
            seen.insert(AccountKey(name: closing.name, currency: closing.currency))
        }
        for transaction in export.transactions {
            for key in accountKeys(of: transaction) where seen.insert(key).inserted {
                preview.unlistedAccounts.append(.init(name: key.name, currency: key.currency))
            }
        }
        preview.invalidRows = export.invalidRows
        preview.closingCount = export.closings.count
        preview.currencies = currencies.sorted()
        preview.proposedReportingCurrency = mostFrequent(valuationCounts) ?? mostFrequent(closingCounts)
        return preview
    }

    /// Foreign currencies that need a rate before the file can be planned, in ASCII order:
    /// every foreign currency in the closing table, and any that an income or expense row
    /// needs converted.
    public static func requiredRates(_ export: LegacyExport, reportingCurrency: String) -> [String] {
        var required = Set(export.closings.map(\.currency))
        for transaction in export.transactions where transaction.kind != .transfer {
            if transaction.currency2 != reportingCurrency, transaction.currency != reportingCurrency {
                required.insert(transaction.currency2)
            }
        }
        required.remove(reportingCurrency)
        return required.sorted()
    }

    /// The combined value of the closing balances at the given rates. Nil for a file without a
    /// closing table: it states no balances, and a total of zero would be made up.
    public static func cutoffValue(_ export: LegacyExport, options: ImportOptions) throws -> Amount? {
        guard !export.closings.isEmpty else { return nil }
        var total = Amount.zero
        for closing in export.closings {
            total += closing.balance.multiplied(by: try rate(closing.currency, options))
        }
        return total
    }

    public static func plan(_ export: LegacyExport, options: ImportOptions) throws -> ImportBatch {
        guard CurrencyCode.isValid(options.reportingCurrency) else {
            throw ImportPlanError.invalidReportingCurrency(options.reportingCurrency)
        }
        guard !export.transactions.isEmpty || !export.closings.isEmpty else {
            throw ImportPlanError.nothingToImport
        }
        // A rate goes through the same limits here as one saved in Settings. A longer one
        // could not be saved again unchanged, and a huge one would swamp every total.
        for (currency, value) in options.rates.sorted(by: { $0.key < $1.key })
        where currency != options.reportingCurrency {
            guard value.isPositive else { throw ImportPlanError.missingRate(currency) }
            guard value.isWithinInputBounds else { throw ImportPlanError.rateOutOfBounds(currency) }
        }
        let digest = export.fileDigest
        // A row that is skipped for a bad amount still shows the file reaches its day.
        let late = sourceDays(export).filter { $0 > options.cutoffDay }
        if let latest = late.max() {
            throw ImportPlanError.rowsAfterCutoff(count: late.count, latest: latest)
        }

        // Accounts: the closing table in its order, then accounts seen only in transactions.
        var accounts: [Account] = []
        var accountIDs: [AccountKey: UUID] = [:]
        func ensureAccount(_ name: String, _ currency: String, archived: Bool) -> UUID {
            let key = AccountKey(name: name, currency: currency)
            if let id = accountIDs[key] { return id }
            let id = ImportIdentity.recordID(tag: "account", fileDigest: digest, key: [name, currency])
            accountIDs[key] = id
            accounts.append(Account(
                id: id, name: name, currency: currency, icon: Appearance.accountIcon(at: accounts.count),
                color: Appearance.color(at: accounts.count), position: accounts.count,
                isDefault: accounts.isEmpty && !archived, isArchived: archived
            ))
            return id
        }
        for closing in export.closings {
            guard accountIDs[AccountKey(name: closing.name, currency: closing.currency)] == nil else {
                throw ImportPlanError.duplicateClosingAccount(name: closing.name, currency: closing.currency)
            }
            _ = ensureAccount(closing.name, closing.currency, archived: false)
        }
        let listedAccounts = Set(accountIDs.values)

        // Categories: most used first, since the file does not carry the old order.
        var usage: [CategoryKey: Int] = [:]
        var firstSeen: [CategoryKey: Int] = [:]
        for transaction in export.transactions where transaction.kind != .transfer {
            let kind: CategoryKind = transaction.kind == .income ? .income : .expense
            let split = CategoryLabel.split(transaction.destination)
            let parent = CategoryKey(kind: kind, parent: split.parent, child: nil)
            usage[parent, default: 0] += 1
            if firstSeen[parent] == nil { firstSeen[parent] = firstSeen.count }
            if let child = split.child {
                let key = CategoryKey(kind: kind, parent: split.parent, child: child)
                usage[key, default: 0] += 1
                if firstSeen[key] == nil { firstSeen[key] = firstSeen.count }
            }
        }
        let orderedKeys = usage.keys.sorted { lhs, rhs in
            if (lhs.child == nil) != (rhs.child == nil) { return lhs.child == nil }
            if usage[lhs]! != usage[rhs]! { return usage[lhs]! > usage[rhs]! }
            return firstSeen[lhs]! < firstSeen[rhs]!
        }
        var categories: [LedgerCore.Category] = []
        var categoryIDs: [CategoryKey: UUID] = [:]
        var parentAppearance: [CategoryKey: (icon: String, color: String)] = [:]
        for key in orderedKeys {
            let kindName = key.kind == .income ? "Income" : "Expense"
            let id = ImportIdentity.recordID(
                tag: "category", fileDigest: digest, key: [kindName, key.parent] + (key.child.map { [$0] } ?? [])
            )
            categoryIDs[key] = id
            if let child = key.child {
                let parentKey = CategoryKey(kind: key.kind, parent: key.parent, child: nil)
                let look = parentAppearance[parentKey] ?? (icon: Appearance.categoryIcon(at: 0), color: Appearance.color(at: 0))
                categories.append(LedgerCore.Category(
                    id: id, kind: key.kind, parentID: categoryIDs[parentKey], name: child, icon: look.icon,
                    color: look.color, position: categories.count
                ))
            } else {
                let look = (
                    icon: Appearance.categoryIcon(at: categories.count),
                    color: Appearance.color(at: categories.count + 8)
                )
                parentAppearance[key] = look
                categories.append(LedgerCore.Category(
                    id: id, kind: key.kind, name: key.parent, icon: look.icon, color: look.color,
                    position: categories.count
                ))
            }
        }

        // Entries. The file runs newest first, so the first row of a day takes the highest sequence.
        var remainingPerDay: [LedgerDay: Int] = [:]
        for transaction in export.transactions {
            remainingPerDay[transaction.day, default: 0] += 1
        }
        var entries: [Entry] = []
        var rows: [ReceiptRow] = []
        var movements: [UUID: Amount] = [:]
        var contributions = Amount.zero
        let receiptID = ImportIdentity.recordID(tag: "receipt", fileDigest: digest)

        for transaction in export.transactions {
            remainingPerDay[transaction.day]! -= 1
            let sequence = remainingPerDay[transaction.day]!
            let id = ImportIdentity.recordID(tag: "transaction", fileDigest: digest, key: ["\(transaction.ordinal)"])
            let keys = accountKeys(of: transaction)
            let accountID = ensureAccount(keys[0].name, keys[0].currency, archived: true)
            var entry: Entry

            switch transaction.kind {
            case .transfer:
                let counterID = ensureAccount(keys[1].name, keys[1].currency, archived: true)
                entry = Entry(
                    id: id, day: transaction.day, sequence: sequence, kind: .transfer,
                    postings: [
                        Posting(accountID: accountID, amount: transaction.amount.negated),
                        Posting(accountID: counterID, amount: transaction.amount2),
                    ],
                    reportingAmount: .zero
                )
            case .income, .expense:
                let isIncome = transaction.kind == .income
                let split = CategoryLabel.split(transaction.destination)
                let key = CategoryKey(kind: isIncome ? .income : .expense, parent: split.parent, child: split.child)
                let value = try reportingValue(transaction, options)
                entry = Entry(
                    id: id, day: transaction.day, sequence: sequence, kind: isIncome ? .income : .expense,
                    postings: [Posting(
                        accountID: accountID, amount: isIncome ? transaction.amount : transaction.amount.negated
                    )],
                    categoryID: categoryIDs[key],
                    categoryAmount: Money(amount: transaction.amount2, currency: transaction.currency2),
                    reportingAmount: isIncome ? value : value.negated
                )
            }
            entry.note = transaction.notes
            entry.tags = transaction.tags
            entry.receiptID = receiptID
            entry.sourceOrdinal = transaction.ordinal
            entries.append(entry)

            for posting in entry.postings {
                movements[posting.accountID, default: .zero] += posting.amount
            }
            contributions += entry.reportingAmount
            rows.append(ReceiptRow(
                id: ImportIdentity.recordID(tag: "receipt-row", fileDigest: digest, key: ["\(transaction.ordinal)"]),
                ordinal: transaction.ordinal, day: transaction.day, fingerprint: transaction.fingerprint,
                outcome: .applied, entryID: id, source: transaction.source, error: nil
            ))
        }
        for invalid in export.invalidRows {
            rows.append(ReceiptRow(
                id: ImportIdentity.recordID(tag: "receipt-row", fileDigest: digest, key: ["\(invalid.ordinal)"]),
                ordinal: invalid.ordinal, day: invalid.day, fingerprint: nil, outcome: .skippedWithError,
                entryID: nil, source: invalid.source, error: invalid.reason
            ))
        }
        rows.sort { $0.ordinal < $1.ordinal }

        // Openings: a listed account opens at its closing balance minus the file's movements.
        // An account seen only in transactions is assumed to open at zero.
        var closingByAccount: [UUID: LegacyExport.Closing] = [:]
        var closings: [ReceiptClosing] = []
        for closing in export.closings {
            let id = accountIDs[AccountKey(name: closing.name, currency: closing.currency)]!
            closingByAccount[id] = closing
            closings.append(ReceiptClosing(
                ordinal: closing.ordinal, name: closing.name, balance: closing.balance,
                currency: closing.currency, accountID: id
            ))
        }
        let openings = accounts.map { account -> ImportedOpening in
            let moved = movements[account.id] ?? .zero
            let amount = listedAccounts.contains(account.id)
                ? (closingByAccount[account.id]?.balance ?? .zero) - moved
                : Amount.zero
            return ImportedOpening(
                id: ImportIdentity.recordID(
                    tag: "opening", fileDigest: digest, key: [account.name, account.currency]
                ),
                accountID: account.id, amount: amount
            )
        }

        var rates: [Rate] = []
        for (currency, value) in options.rates.sorted(by: { $0.key < $1.key })
        where currency != options.reportingCurrency {
            rates.append(Rate(currency: currency, day: options.cutoffDay, value: value))
        }

        // The reporting opening makes the recorded balance equal the valued closing balances
        // on the cutoff day. A file without a closing table gives no value to work back from.
        // Its accounts all open at zero, so the recorded balance does too: it gets no
        // reporting opening. Taking the missing total as zero would open the ledger at the
        // reverse of everything the file records, beside accounts that open at nothing.
        var reportingOpening: ReportingOpening?
        if let closingValue = try cutoffValue(export, options: options) {
            let foreign = Set(export.closings.map(\.currency)).subtracting([options.reportingCurrency]).sorted()
            var openingKey = [options.reportingCurrency, closingValue.text, ReportingOpening.Method.rates.rawValue]
            for currency in foreign {
                openingKey += [currency, try rate(currency, options).text]
            }
            reportingOpening = ReportingOpening(
                id: ImportIdentity.recordID(tag: "reporting-opening", fileDigest: digest, key: openingKey),
                currency: options.reportingCurrency, amount: closingValue - contributions,
                cutoffDay: options.cutoffDay, cutoffValue: closingValue, method: .rates
            )
        }

        return ImportBatch(
            receiptID: receiptID, fileDigest: digest, cutoffDay: options.cutoffDay,
            reportingCurrency: options.reportingCurrency, accounts: accounts, categories: categories,
            entries: entries, openings: openings, reportingOpening: reportingOpening, rates: rates,
            rows: rows, closings: closings
        )
    }

    // MARK: - Helpers

    /// Every readable day in the transaction table, from valid rows and from rows set aside
    /// for another error.
    private static func sourceDays(_ export: LegacyExport) -> [LedgerDay] {
        export.transactions.map(\.day) + export.invalidRows.compactMap(\.day)
    }

    private struct AccountKey: Hashable {
        var name: String
        var currency: String
    }

    /// The accounts a transaction posts to, matched by source label and currency: its own
    /// account, then a transfer's destination. The preview and the plan share this, so the
    /// accounts the preview discloses are the ones the plan creates.
    private static func accountKeys(of transaction: LegacyExport.Transaction) -> [AccountKey] {
        var keys = [AccountKey(name: transaction.fromAccount, currency: transaction.currency)]
        if transaction.kind == .transfer {
            keys.append(AccountKey(name: transaction.destination, currency: transaction.currency2))
        }
        return keys
    }

    private struct CategoryKey: Hashable {
        var kind: CategoryKind
        var parent: String
        var child: String?
    }

    private static func rate(_ currency: String, _ options: ImportOptions) throws -> Amount {
        if currency == options.reportingCurrency { return .one }
        guard let rate = options.rates[currency], rate.isPositive else {
            throw ImportPlanError.missingRate(currency)
        }
        guard rate.isWithinInputBounds else { throw ImportPlanError.rateOutOfBounds(currency) }
        return rate
    }

    /// The unsigned reporting value of an income or expense row. Prefers the recorded
    /// category-side amount, then the account side, then a conversion at the given rate.
    private static func reportingValue(
        _ transaction: LegacyExport.Transaction, _ options: ImportOptions
    ) throws -> Amount {
        if transaction.currency2 == options.reportingCurrency { return transaction.amount2 }
        if transaction.currency == options.reportingCurrency { return transaction.amount }
        return transaction.amount2.multiplied(by: try rate(transaction.currency2, options))
    }

    private static func mostFrequent(_ counts: [String: Int]) -> String? {
        counts.max { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key
        }?.key
    }
}
