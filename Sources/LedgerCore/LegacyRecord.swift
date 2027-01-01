import Foundation

/// A transaction record of the legacy export, decoded from its ten source fields.
///
/// The CSV decoder reads every row through this, and the ledger reads the fields a receipt
/// row keeps through it again before it commits an import. So an applied row is a record
/// the decoder takes, and the fingerprint beside it is the one of the fields it keeps. Read
/// in two places, the two drifted apart: the ledger took a kept row without an account
/// label, and a transfer from an account to itself, which the decoder sets aside.
public struct LegacyRecord: Sendable, Equatable {
    /// The type a record names, under the token the fingerprint spells it with. The export
    /// writes it in English or Russian.
    public enum Kind: String, Sendable {
        case income = "Income"
        case expense = "Expense"
        case transfer = "Transfer"

        public init?(token: String) {
            switch EntryKind(legacyCSV: token) {
            case .income: self = .income
            case .expense: self = .expense
            case .transfer: self = .transfer
            case .adjustment, nil: return nil
            }
        }

        /// The kind of the entry a record of this type is made into.
        public var entryKind: EntryKind {
            switch self {
            case .income: return .income
            case .expense: return .expense
            case .transfer: return .transfer
            }
        }
    }

    /// Why a record is set aside, as the import preview and the receipt say it.
    public struct Unreadable: Error, Sendable, Equatable {
        public var reason: String
    }

    public let day: LedgerDay
    public let kind: Kind
    /// The label of the record's own account, as the file has it.
    public let account: String
    /// The receiving account of a transfer, or the category label of income and expenses.
    public let destination: String
    /// What moved on the record's own account. Unsigned, like the second amount.
    public let amount: Money
    /// The category side of income and an expense, or what a transfer's other account
    /// receives.
    public let amount2: Money
    public let tags: String
    public let notes: String

    /// Reads the ten fields of a record in the order of the transaction header.
    public static func decode(_ source: [String]) -> Result<LegacyRecord, Unreadable> {
        func invalid(_ reason: String) -> Result<LegacyRecord, Unreadable> {
            .failure(Unreadable(reason: reason))
        }
        guard source.count == 10 else { return invalid("Expected 10 fields, found \(source.count)") }
        guard let day = LedgerDay(legacyCSV: source[0]) else { return invalid("Unreadable date “\(source[0])”") }
        guard let kind = Kind(token: source[1]) else { return invalid("Unknown type “\(source[1])”") }
        guard !source[2].isEmpty else { return invalid("Missing account") }
        guard !source[3].isEmpty else { return invalid("Missing category or receiving account") }
        guard let amount = Amount(legacyCSV: source[4]) else { return invalid("Unreadable amount “\(source[4])”") }
        guard let currency = CurrencyCode.legacyCSV(source[5]) else {
            return invalid("Unreadable currency “\(source[5])”")
        }
        guard let amount2 = Amount(legacyCSV: source[6]) else {
            return invalid("Unreadable second amount “\(source[6])”")
        }
        guard let currency2 = CurrencyCode.legacyCSV(source[7]) else {
            return invalid("Unreadable second currency “\(source[7])”")
        }
        // Accounts are told apart by name and currency, so this transfer would put both legs
        // on one account. Either the row is wrong or it names two accounts this version
        // cannot tell apart.
        guard kind != .transfer || source[2] != source[3] || currency != currency2 else {
            return invalid("Transfer from an account to itself")
        }
        return .success(LegacyRecord(
            day: day, kind: kind, account: source[2], destination: source[3],
            amount: Money(amount: amount, currency: currency),
            amount2: Money(amount: amount2, currency: currency2), tags: source[8], notes: source[9]
        ))
    }

    /// The ten fields in their canonical form: the day as `YYYY-MM-DD`, the type as its
    /// English token, amounts without redundant zeros, currency codes in capitals, and the
    /// labels, tags and notes as the file has them.
    public var canonicalFields: [String] {
        [
            day.iso, kind.rawValue, account, destination, amount.amount.text, amount.currency,
            amount2.amount.text, amount2.currency, tags, notes,
        ]
    }

    /// SHA-256 over the canonical fields: the identity of the record's source, whatever its
    /// ordinal, the file it came in, and the entry made from it.
    public var fingerprint: String {
        ImportIdentity.fingerprint(canonicalFields)
    }
}
