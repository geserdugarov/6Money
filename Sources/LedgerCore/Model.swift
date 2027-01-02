import Foundation

public enum CategoryKind: String, Sendable, CaseIterable {
    case income
    case expense
}

public enum EntryKind: String, Sendable, CaseIterable {
    case income
    case expense
    case transfer
    case adjustment

    /// Parses the type field of the legacy export, which names income, an expense or a
    /// transfer in English or Russian.
    public init?(legacyCSV token: String) {
        switch token {
        case "Income", "Доход": self = .income
        case "Expense", "Расход": self = .expense
        case "Transfer", "Перевод": self = .transfer
        default: return nil
        }
    }
}

/// Why a balance adjustment exists.
public enum AdjustmentOrigin: String, Sendable {
    case manual
    case funding
    case snapshot
}

public struct Account: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var currency: String
    public var icon: String
    public var color: String
    public var position: Int
    /// The starred account, which a new entry preselects.
    public var isDefault: Bool
    public var isArchived: Bool
    /// Set for good by the account's first opening or posting. The currency can change only
    /// while this is false, even after every entry on the account is deleted or moved.
    public var isCurrencyLocked: Bool
    public var revision: Int

    public init(
        id: UUID, name: String, currency: String, icon: String, color: String,
        position: Int, isDefault: Bool = false, isArchived: Bool = false,
        isCurrencyLocked: Bool = false, revision: Int = 1
    ) {
        self.id = id
        self.name = name
        self.currency = currency
        self.icon = icon
        self.color = color
        self.position = position
        self.isDefault = isDefault
        self.isArchived = isArchived
        self.isCurrencyLocked = isCurrencyLocked
        self.revision = revision
    }
}

public struct Category: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var kind: CategoryKind
    /// Nil for a top-level category. A subcategory's parent is always top-level.
    public var parentID: UUID?
    public var name: String
    public var icon: String
    public var color: String
    public var position: Int
    public var isArchived: Bool
    public var revision: Int

    public init(
        id: UUID, kind: CategoryKind, parentID: UUID? = nil, name: String, icon: String,
        color: String, position: Int, isArchived: Bool = false, revision: Int = 1
    ) {
        self.id = id
        self.kind = kind
        self.parentID = parentID
        self.name = name
        self.icon = icon
        self.color = color
        self.position = position
        self.isArchived = isArchived
        self.revision = revision
    }
}

/// A signed movement on one account in that account's currency.
public struct Posting: Sendable, Hashable {
    public var accountID: UUID
    public var amount: Amount

    public init(accountID: UUID, amount: Amount) {
        self.accountID = accountID
        self.amount = amount
    }
}

public struct Entry: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var day: LedgerDay
    /// Position within the day. History shows higher values first.
    public var sequence: Int
    public var kind: EntryKind
    /// One posting, or two for a transfer with the source first.
    public var postings: [Posting]
    public var categoryID: UUID?
    /// The category-side magnitude and currency recorded by an import.
    public var categoryAmount: Money?
    /// The signed contribution to all-accounts flows in the reporting currency. Zero for a transfer.
    public var reportingAmount: Amount
    public var note: String
    public var tags: String
    public var origin: AdjustmentOrigin?
    public var receiptID: UUID?
    public var sourceOrdinal: Int?
    public var revision: Int

    public init(
        id: UUID, day: LedgerDay, sequence: Int, kind: EntryKind, postings: [Posting],
        categoryID: UUID? = nil, categoryAmount: Money? = nil, reportingAmount: Amount,
        note: String = "", tags: String = "", origin: AdjustmentOrigin? = nil,
        receiptID: UUID? = nil, sourceOrdinal: Int? = nil, revision: Int = 1
    ) {
        self.id = id
        self.day = day
        self.sequence = sequence
        self.kind = kind
        self.postings = postings
        self.categoryID = categoryID
        self.categoryAmount = categoryAmount
        self.reportingAmount = reportingAmount
        self.note = note
        self.tags = tags
        self.origin = origin
        self.receiptID = receiptID
        self.sourceOrdinal = sourceOrdinal
        self.revision = revision
    }

    /// The account an income, expense, or adjustment touches, or a transfer's source.
    public var accountID: UUID { postings[0].accountID }

    /// A transfer's destination posting.
    public var counterPosting: Posting? { postings.count > 1 ? postings[1] : nil }

    /// Whether this is a transfer between the two accounts, in either direction, that credits
    /// another amount than it debits. Within one currency only an import leaves one, and it
    /// keeps its two amounts for as long as it runs between those accounts.
    public func keepsTwoAmounts(between first: UUID, and second: UUID) -> Bool {
        guard kind == .transfer, let received = counterPosting else { return false }
        return Set([accountID, received.accountID]) == Set([first, second])
            && received.amount.magnitude != postings[0].amount.magnitude
    }

    /// The signed native movement on one account, or nil when the entry does not touch it.
    public func movement(on accountID: UUID) -> Amount? {
        var total: Amount?
        for posting in postings where posting.accountID == accountID {
            total = (total ?? .zero) + posting.amount
        }
        return total
    }
}

/// Reporting-currency units per one unit of `currency`, effective from `day`.
public struct Rate: Sendable, Hashable {
    public var currency: String
    public var day: LedgerDay
    public var value: Amount

    public init(currency: String, day: LedgerDay, value: Amount) {
        self.currency = currency
        self.day = day
        self.value = value
    }
}

/// The all-accounts balance before the first recorded movement, in the reporting currency.
public struct ReportingOpening: Sendable, Hashable {
    /// Where the cutoff value came from. An import checks each kind in its own way, so a
    /// value of a kind this version does not know is never taken on trust.
    public enum Method: String, Sendable {
        /// The closing balances, valued at the import's rates.
        case rates
        /// A total the user supplied for those balances.
        case total
    }

    public var id: UUID
    public var currency: String
    public var amount: Amount
    public var cutoffDay: LedgerDay
    /// The combined value of the closing balances on the cutoff day.
    public var cutoffValue: Amount
    public var method: Method

    public init(
        id: UUID, currency: String, amount: Amount, cutoffDay: LedgerDay,
        cutoffValue: Amount, method: Method
    ) {
        self.id = id
        self.currency = currency
        self.amount = amount
        self.cutoffDay = cutoffDay
        self.cutoffValue = cutoffValue
        self.method = method
    }
}

public enum CurrencyCode {
    /// Three to six uppercase ASCII letters, which covers ISO codes and common tickers.
    public static func isValid(_ code: String) -> Bool {
        (3...6).contains(code.utf8.count) && code.utf8.allSatisfy { $0 >= 0x41 && $0 <= 0x5A }
    }

    /// The code in a currency field of the legacy export, which may be in lowercase. Nil
    /// when the field holds no code.
    ///
    /// The field is three to six ASCII letters as the file has it, and only those are put
    /// in capitals. Capitals of the whole text are another text: `uſd`, with a long s, came
    /// out as `USD`, and the two characters `ßD` as `SSD`, so a row was booked in a currency
    /// its field does not name.
    public static func legacyCSV(_ text: String) -> String? {
        let code = capitals(text)
        return isValid(code) ? code : nil
    }

    /// What a currency field holds once it is typed: the text without the space around it,
    /// its ASCII letters in capitals. `isValid` then says whether that is a code. Any other
    /// character stays as it was typed, so the field is refused with the text it shows.
    public static func typed(_ text: String) -> String {
        capitals(text.trimmingCharacters(in: .whitespaces))
    }

    /// The text with `a` to `z` in capitals and every other character as it is.
    private static func capitals(_ text: String) -> String {
        String(decoding: text.utf8.map { (0x61...0x7A).contains($0) ? $0 - 0x20 : $0 }, as: UTF8.self)
    }
}
