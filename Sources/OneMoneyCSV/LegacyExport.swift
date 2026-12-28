import Foundation
import LedgerCore

public enum LegacyExportError: Error, Equatable, Sendable {
    case noTables
    /// The first ten-field record is dated like a transaction, so the table has no header.
    case missingTransactionHeader
    /// The transaction table's header is not a layout this version knows. Its columns may be
    /// renamed or in another order, and a row is read by position.
    case unrecognizedTransactionHeader
    /// The closing table has no recognized three-column header. Either the header is missing or
    /// unknown, or the table's records do not have three fields.
    case missingClosingHeader
    /// A closing-balance row that cannot be read. The record number counts from 1 in that table.
    case invalidClosingRow(record: Int, field: String, value: String)
}

extension LegacyExportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noTables:
            return "This file has no transaction or balance table."
        case .missingTransactionHeader:
            return "The transaction table has no header row: its first row is dated like a transaction. Nothing was imported."
        case .unrecognizedTransactionHeader:
            return "The transaction table's header is not one this version knows, so its columns cannot be told apart. Nothing was imported. Check that the columns are \(LegacyExport.transactionColumns.joined(separator: ", ")), in that order."
        case .missingClosingHeader:
            return "The balance table needs a recognized header of exactly three columns: name, balance and currency, in that order, labelled NAME,BALANCE,CURRENCY. An extra or a missing column there, such as a trailing comma, stops the import. Nothing was imported."
        case .invalidClosingRow(let record, let field, let value):
            return "Balance row \(record) has an unreadable \(field): “\(value)”. Fix the file and try again."
        }
    }
}

/// A decoded 1Money CSV export: a transaction table followed by a closing-balance table.
///
/// The transaction table starts with a ten-field header in a known layout, since every row
/// is read by position: with the two account columns exchanged, a transfer would be booked
/// backwards and the reconciled balances would still agree. A row that starts with a date
/// belongs to that table whatever its length. The closing table needs a known header so
/// that a malformed first balance cannot disappear. Type tokens are decoded in English
/// and Russian.
public struct LegacyExport: Sendable {
    public enum Kind: String, Sendable {
        case income = "Income"
        case expense = "Expense"
        case transfer = "Transfer"

        init?(token: String) {
            switch token {
            case "Income", "Доход": self = .income
            case "Expense", "Расход": self = .expense
            case "Transfer", "Перевод": self = .transfer
            default: return nil
            }
        }
    }

    public struct Transaction: Sendable, Equatable {
        /// Zero-based position among the file's transaction records, valid or not.
        public var ordinal: Int
        public var source: [String]
        public var day: LedgerDay
        public var kind: Kind
        public var fromAccount: String
        /// The receiving account of a transfer, or the category label of income and expenses.
        public var destination: String
        public var amount: Amount
        public var currency: String
        public var amount2: Amount
        public var currency2: String
        public var tags: String
        public var notes: String
        public var fingerprint: String
    }

    public struct InvalidRow: Error, Sendable, Equatable {
        public var ordinal: Int
        public var source: [String]
        public var reason: String
        /// The row's day when its date field is readable, whatever else is wrong with it.
        /// A set-aside row still counts toward the latest day in the file.
        public var day: LedgerDay?
    }

    public struct Closing: Sendable, Equatable {
        public var ordinal: Int
        public var name: String
        public var balance: Amount
        public var currency: String
    }

    /// Lowercase hex SHA-256 of the file bytes.
    public var fileDigest: String
    /// Valid transaction records in file order, which is newest first.
    public var transactions: [Transaction] = []
    public var invalidRows: [InvalidRow] = []
    public var closings: [Closing] = []

    public init(data: Data) throws {
        fileDigest = ImportIdentity.sha256Hex(data)
        let records = try CSVReader.records(data).filter { record in
            record.contains { !$0.isEmpty }
        }
        guard let first = records.first else { throw LegacyExportError.noTables }

        var inClosingTable: Bool
        switch first.count {
        case 10:
            guard LedgerDay(legacyCSV: first[0]) == nil else { throw LegacyExportError.missingTransactionHeader }
            guard LegacyExport.isTransactionHeader(first) else {
                throw LegacyExportError.unrecognizedTransactionHeader
            }
            inClosingTable = false
        case 3:
            // A dated first row is a transaction cut short, not the balance table's header.
            guard LedgerDay(legacyCSV: first[0]) == nil else { throw LegacyExportError.missingTransactionHeader }
            guard LegacyExport.isClosingHeader(first) else { throw LegacyExportError.missingClosingHeader }
            inClosingTable = true
        default:
            // A balance header with a trailing comma or another column count is still that
            // table's header, and the error should say what is wrong with it.
            if first.count > 3, LegacyExport.isClosingHeader(Array(first.prefix(3))) {
                throw LegacyExportError.missingClosingHeader
            }
            throw LegacyExportError.noTables
        }
        var ordinal = 0

        for record in records.dropFirst() {
            if !inClosingTable, LegacyExport.isOutsideTransactionTable(record) {
                // The closing table starts here, so this record has to be its header. The header
                // may have been lost, which would make this the first balance. It may also carry
                // an extra or a missing column, and then its rows usually do too: set aside as bad
                // transactions, they would leave their accounts archived at zero.
                guard LegacyExport.isClosingHeader(record) else { throw LegacyExportError.missingClosingHeader }
                inClosingTable = true
                continue
            }
            if inClosingTable {
                closings.append(try LegacyExport.closing(record, ordinal: closings.count))
            } else {
                switch LegacyExport.transaction(record, ordinal: ordinal) {
                case .success(let transaction): transactions.append(transaction)
                case .failure(let invalid): invalidRows.append(invalid)
                }
                ordinal += 1
            }
        }
    }

    /// The ten transaction columns in the order a row is read, as the observed export labels
    /// them.
    static let transactionColumns = [
        "DATE", "TYPE", "FROM ACCOUNT", "TO ACCOUNT / TO CATEGORY", "AMOUNT", "CURRENCY", "AMOUNT 2",
        "CURRENCY 2", "TAGS", "NOTES",
    ]

    /// The same ten columns under their Russian labels.
    private static let russianTransactionColumns = [
        "ДАТА", "ТИП", "СО СЧЁТА", "НА СЧЁТ / В КАТЕГОРИЮ", "СУММА", "ВАЛЮТА", "СУММА 2", "ВАЛЮТА 2",
        "МЕТКИ", "ЗАМЕТКИ",
    ]

    /// Match all ten column labels in their order. A header with other labels, or with these
    /// in another order, needs explicit column mapping before its rows can be read.
    private static func isTransactionHeader(_ record: [String]) -> Bool {
        let labels = LegacyExport.labels(record)
        return labels == transactionColumns || labels == russianTransactionColumns
    }

    private static func labels(_ record: [String]) -> [String] {
        record.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    }

    /// Whether a record met in the transaction table cannot be one of its rows.
    ///
    /// A record that starts with a date is a transaction whatever its length: cut down to
    /// three fields it is set aside like any bad row, and its day still counts toward the
    /// cutoff. Without a date, a transaction still fills the ten columns with more than three
    /// leading values. Anything else is the closing table's framing: its header or a balance,
    /// possibly with a trailing comma, another column count, or padding to the width of the
    /// transaction table, as a spreadsheet saves it.
    private static func isOutsideTransactionTable(_ record: [String]) -> Bool {
        guard LedgerDay(legacyCSV: record[0]) == nil else { return false }
        return record.count != 10 || record.dropFirst(3).allSatisfy(\.isEmpty)
            || isClosingHeader(Array(record.prefix(3)))
    }

    /// Match all three column labels. A word such as "unknown" can be a bad balance.
    /// Unfamiliar headers need explicit mapping before they can be skipped safely.
    private static func isClosingHeader(_ record: [String]) -> Bool {
        let labels = LegacyExport.labels(record)
        return labels == ["NAME", "BALANCE", "CURRENCY"]
            || labels == ["ИМЯ", "БАЛАНС", "ВАЛЮТА"]
            || labels == ["NAAM", "SALDO", "VALUTA"]
    }

    private static func transaction(_ record: [String], ordinal: Int) -> Result<Transaction, InvalidRow> {
        let day = record.first.flatMap(LedgerDay.init(legacyCSV:))
        func invalid(_ reason: String) -> Result<Transaction, InvalidRow> {
            .failure(InvalidRow(ordinal: ordinal, source: record, reason: reason, day: day))
        }
        guard record.count == 10 else { return invalid("Expected 10 fields, found \(record.count)") }
        guard let day else { return invalid("Unreadable date “\(record[0])”") }
        guard let kind = Kind(token: record[1]) else { return invalid("Unknown type “\(record[1])”") }
        guard !record[2].isEmpty else { return invalid("Missing account") }
        guard !record[3].isEmpty else { return invalid("Missing category or receiving account") }
        guard let amount = magnitude(record[4]) else { return invalid("Unreadable amount “\(record[4])”") }
        let currency = record[5].uppercased()
        guard CurrencyCode.isValid(currency) else { return invalid("Unreadable currency “\(record[5])”") }
        guard let amount2 = magnitude(record[6]) else { return invalid("Unreadable second amount “\(record[6])”") }
        let currency2 = record[7].uppercased()
        guard CurrencyCode.isValid(currency2) else { return invalid("Unreadable second currency “\(record[7])”") }
        // Accounts are told apart by name and currency, so this transfer would put both legs
        // on one account. Either the row is wrong or it names two accounts this version
        // cannot tell apart.
        guard kind != .transfer || record[2] != record[3] || currency != currency2 else {
            return invalid("Transfer from an account to itself")
        }

        let canonical = [
            day.iso, kind.rawValue, record[2], record[3], amount.text, currency, amount2.text, currency2,
            record[8], record[9],
        ]
        return .success(Transaction(
            ordinal: ordinal, source: record, day: day, kind: kind, fromAccount: record[2],
            destination: record[3], amount: amount, currency: currency, amount2: amount2,
            currency2: currency2, tags: record[8], notes: record[9],
            fingerprint: ImportIdentity.fingerprint(canonical)
        ))
    }

    private static func closing(_ record: [String], ordinal: Int) throws -> Closing {
        func invalid(_ field: String, _ value: String) -> LegacyExportError {
            .invalidClosingRow(record: ordinal + 1, field: field, value: value)
        }
        guard record.count == 3 else { throw invalid("field count", "\(record.count)") }
        guard !record[0].isEmpty else { throw invalid("name", record[0]) }
        guard let balance = Amount(text: record[1]), balance.isWithinInputBounds else {
            throw invalid("balance", record[1])
        }
        let currency = record[2].uppercased()
        guard CurrencyCode.isValid(currency) else { throw invalid("currency", record[2]) }
        return Closing(ordinal: ordinal, name: record[0], balance: balance, currency: currency)
    }

    /// An unsigned amount within the accepted bounds.
    private static func magnitude(_ text: String) -> Amount? {
        guard !text.hasPrefix("-"), let amount = Amount(text: text), amount.isWithinInputBounds else {
            return nil
        }
        return amount
    }
}
