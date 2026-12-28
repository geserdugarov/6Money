import Foundation

public enum CSVError: Error, Equatable, Sendable {
    case notUTF8
    case unterminatedQuote
    /// A quoted field is followed by something other than a comma or the end of the record.
    /// The record number counts from 1 and includes blank lines.
    case textAfterQuotedField(record: Int)
}

extension CSVError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notUTF8: return "The file is not UTF-8 text."
        case .unterminatedQuote: return "The file ends inside a quoted field."
        case .textAfterQuotedField(let record):
            return "Record \(record) of the file has text right after a closing quote, so its fields cannot be told apart. Nothing was imported."
        }
    }
}

public enum CSVReader {
    /// Splits comma-delimited UTF-8 text into records of decoded fields.
    ///
    /// Accepts a byte order mark, LF or CRLF record terminators, quoted commas, doubled quotes,
    /// and newlines inside quoted fields. A blank line yields a record with one empty field.
    ///
    /// A quoted field ends at its closing quote: only a comma, a record terminator, or the end
    /// of the file may follow. Taking further bytes into the field would read `"5"6` as 56.
    public static func records(_ data: Data) throws -> [[String]] {
        guard String(data: data, encoding: .utf8) != nil else { throw CSVError.notUTF8 }
        var bytes = Array(data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes.removeFirst(3)
        }

        let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ","), lineFeed = UInt8(ascii: "\n")
        let carriageReturn = UInt8(ascii: "\r")

        var records: [[String]] = []
        var fields: [String] = []
        var field: [UInt8] = []
        var inQuotes = false
        /// True from a field's closing quote until the comma or terminator that ends it.
        var afterQuotedField = false
        var recordStarted = false

        func endField() {
            fields.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            afterQuotedField = false
        }
        func endRecord() {
            endField()
            records.append(fields)
            fields.removeAll(keepingCapacity: true)
            recordStarted = false
        }

        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if inQuotes {
                if byte == quote {
                    if index + 1 < bytes.count, bytes[index + 1] == quote {
                        field.append(quote)
                        index += 1
                    } else {
                        inQuotes = false
                        afterQuotedField = true
                    }
                } else {
                    field.append(byte)
                }
            } else if byte == quote, field.isEmpty, !afterQuotedField {
                inQuotes = true
                recordStarted = true
            } else if byte == comma {
                endField()
                recordStarted = true
            } else if byte == lineFeed {
                endRecord()
            } else if byte == carriageReturn {
                if index + 1 < bytes.count, bytes[index + 1] == lineFeed {
                    index += 1
                }
                endRecord()
            } else if afterQuotedField {
                throw CSVError.textAfterQuotedField(record: records.count + 1)
            } else {
                field.append(byte)
                recordStarted = true
            }
            index += 1
        }

        guard !inQuotes else { throw CSVError.unterminatedQuote }
        if recordStarted {
            endRecord()
        }
        return records
    }
}
