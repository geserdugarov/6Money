import Foundation
import LedgerCore
import Testing
func day(_ iso: String) -> LedgerDay {
    LedgerDay(iso: iso)!
}

private let transactionHeader = "\"DATE\",\"TYPE\",\"FROM ACCOUNT\",\"TO ACCOUNT / TO CATEGORY\",\"AMOUNT\",\"CURRENCY\",\"AMOUNT 2\",\"CURRENCY 2\",\"TAGS\",\"NOTES\""
private let closingHeader = "\"NAME\",\"BALANCE\",\"CURRENCY\""

/// A fictional export built from unquoted rows, with both headers and the usual separators.
func exportData(rows: [String], closings: [String]) -> Data {
    let lines = [transactionHeader] + rows + [",", closingHeader] + closings + [","]
    return Data((lines.joined(separator: "\n") + "\n").utf8)
}
