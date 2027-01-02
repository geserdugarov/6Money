import Foundation
import LedgerCore
import Testing
@testable import OneMoneyCSV

func fixtureText(_ name: String) throws -> String {
    try #require(String(data: try fixture(name), encoding: .utf8))
}

@Suite struct LegacyExportTests {
    @Test func decodesTheLedgerFixture() throws {
        let export = try LegacyExport(data: try fixture("legacy-ledger.csv"))
        #expect(export.fileDigest == "904fbba4ec591dcc6fab15bc793fa9c80de67d146c88ebe4118bc9b98fe08309")
        #expect(export.transactions.map(\.kind) == [.expense, .expense, .transfer, .income])
        #expect(export.transactions.map(\.ordinal) == [0, 1, 2, 3])
        #expect(export.invalidRows.isEmpty)
        #expect(export.transactions[0].notes == "ПРОБА, sample")
        #expect(export.transactions[0].fingerprint == export.transactions[1].fingerprint)
        #expect(export.transactions[2].fingerprint
            == "3565c3d103fb8948683b33ccf4c7c3d8c8a9633c11196a5a64aa441f718c7b03")
        #expect(export.closings.map(\.name) == ["Pocket EUR", "Envelope USD"])
        #expect(export.closings.map(\.balance.text) == ["6", "10"])

        let preview = ImportPlanner.preview(export)
        #expect(preview.expenseCount == 2)
        #expect(preview.incomeCount == 1)
        #expect(preview.transferCount == 1)
        #expect(preview.currencies == ["EUR", "USD"])
        #expect(preview.proposedReportingCurrency == "USD")
        #expect(preview.lastDay?.iso == "2024-03-02")
        #expect(preview.firstDay?.iso == "2024-03-01")
        #expect(ImportPlanner.requiredRates(export, reportingCurrency: "USD") == ["EUR"])
    }

    @Test func keepsQuotedContentAndFingerprintsCanonicalAmounts() throws {
        let text = try fixtureText("legacy-parser-cases.csv")
        let export = try LegacyExport(data: Data(text.utf8))
        let expense = "50cc22245dab84c57fccb9662e7f2cc03a62105bd7b88111c7c64a8a8f86668c"
        #expect(export.transactions.map(\.fingerprint) == [
            expense, "2ddac7489d8894f17cd39baf198aaaee4688aadf46ecbaf50b1f5288cddb2b45", expense,
        ])
        #expect(export.transactions[0].notes == "  keep \"both\"\nlines  ")
        #expect(export.closings.map(\.name) == ["Reserve tin", "Stage wallet"])

        // `3.50` and `3.5` are the same amount. A trimmed note is a different record.
        let shorter = try LegacyExport(data: Data(text.replacingOccurrences(of: "\"3.50\"", with: "\"3.5\"").utf8))
        #expect(shorter.transactions[0].fingerprint == expense)
        let trimmed = try LegacyExport(data: Data(text.replacingOccurrences(of: "\"  keep", with: "\"keep").utf8))
        #expect(trimmed.transactions[0].fingerprint != expense)
    }

    @Test func decodesLocalizedHeadersAndRussianTypes() throws {
        let text = try fixtureText("legacy-localized.csv")
        let export = try LegacyExport(data: Data(text.utf8))
        #expect(export.transactions.map(\.kind) == [.expense, .transfer, .income])
        #expect(export.transactions[0].fingerprint
            == "9fd306db755e50870c177b175c27a09e5d6ead432eb825ba97d7773e203408e6")
        #expect(export.transactions[0].amount2.text == "12.3456789012345678901")
        #expect(export.closings.first?.balance.text == "-120.5")
        #expect(export.closings.count == 3)

        // English headers and tokens describe the same records.
        let english = text
            .replacingOccurrences(of: "Расход", with: "Expense")
            .replacingOccurrences(of: "Перевод", with: "Transfer")
            .replacingOccurrences(of: "Доход", with: "Income")
        #expect(try LegacyExport(data: Data(english.utf8)).transactions.map(\.fingerprint)
            == export.transactions.map(\.fingerprint))
    }

    @Test func badClosingRowBlocksAndBadTransactionIsSetAside() throws {
        let text = try fixtureText("legacy-localized.csv")
        for broken in ["\"-120,50\"", "\"\""] {
            let data = Data(text.replacingOccurrences(of: "\"-120.50\"", with: broken).utf8)
            #expect(throws: LegacyExportError.self) {
                try LegacyExport(data: data)
            }
        }
        #expect(throws: LegacyExportError.invalidClosingRow(record: 1, field: "balance", value: "-120,50")) {
            try LegacyExport(data: Data(text.replacingOccurrences(of: "\"-120.50\"", with: "\"-120,50\"").utf8))
        }

        let negative = try LegacyExport(data: Data(text.replacingOccurrences(of: "\"10\",\"EUR\"", with: "\"-10\",\"EUR\"").utf8))
        #expect(negative.transactions.count == 2)
        #expect(negative.invalidRows.map(\.ordinal) == [0])
        #expect(negative.transactions.map(\.ordinal) == [1, 2])

        #expect(throws: LegacyExportError.noTables) {
            try LegacyExport(data: Data(",\n,\n".utf8))
        }
    }

    /// A three-field transaction used to vanish from the cutoff check when it was
    /// mistaken for the closing header.
    @Test func truncatedTransactionIsNotTheBalanceHeader() throws {
        let export = try LegacyExport(data: exportData(
            rows: [
                "06.02.2024,Expense,Wallet",
                "05.02.2024,Expense,Wallet,Props,3,USD,3,USD,,",
                "04.02.2024,Доход,Wallet",
            ],
            closings: ["Wallet,7,USD"]
        ))
        #expect(export.transactions.map(\.ordinal) == [1])
        #expect(export.invalidRows.map(\.ordinal) == [0, 2])
        // The header is the file's first row, so the first transaction is on its second.
        #expect(export.invalidRows.map(\.fileRow) == [2, 4])
        #expect(export.invalidRows.map(\.reason) == ["Expected 10 fields, found 3", "Expected 10 fields, found 3"])
        #expect(export.invalidRows.map(\.day) == [day("2024-02-06"), day("2024-02-04")])
        #expect(export.closings.map(\.name) == ["Wallet"])

        // The cut row still shows that the file reaches its day.
        #expect(ImportPlanner.preview(export).lastDay == day("2024-02-06"))
        #expect(throws: ImportPlanError.rowsAfterCutoff(count: 1, latest: day("2024-02-06"))) {
            try ImportPlanner.plan(export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-02-05")))
        }
        let batch = try ImportPlanner.plan(export, options: ImportOptions(reportingCurrency: "USD", cutoffDay: day("2024-02-06")))
        #expect(batch.rows.map(\.outcome) == [.skippedWithError, .applied, .skippedWithError])
        #expect(batch.closings.count == 1)
    }

    /// Rows are read by position. With the two account columns exchanged the file used to
    /// import cleanly and book its transfer backwards, and the openings worked out from the
    /// closing balances hid it.
    /// The import preview named a row that is set aside by its ordinal among the
    /// transactions, which counts from zero: the first one in the file was `Row 0`, which
    /// no spreadsheet has. The row keeps its number in the file beside that ordinal.
    @Test func setAsideRowKeepsItsRowInTheFile() throws {
        let lines = [
            "DATE,TYPE,FROM ACCOUNT,TO ACCOUNT / TO CATEGORY,AMOUNT,CURRENCY,AMOUNT 2,CURRENCY 2,TAGS,NOTES",
            "03.03.2024,Expense,Jar,Props,ten,USD,10,USD,,",
            "",
            // One record on two lines of text: a spreadsheet shows it on one row.
            "02.03.2024,Expense,Jar,Props,3,USD,3,USD,,\"two\nlines\"",
            "01.03.2024,Expense,Jar",
            ",",
            "NAME,BALANCE,CURRENCY",
            "Jar,7,USD",
        ]
        let text = lines.joined(separator: "\n") + "\n"
        let export = try LegacyExport(data: Data(text.utf8))
        #expect(export.transactions.map(\.ordinal) == [1])
        #expect(export.transactions.map(\.notes) == ["two\nlines"])
        // The header is row 1 and the blank line is row 3, so the two bad rows are 2 and 5.
        // Their ordinals, which the receipt rows are known by, stay 0 and 2.
        #expect(export.invalidRows.map(\.fileRow) == [2, 5])
        #expect(export.invalidRows.map(\.ordinal) == [0, 2])
        #expect(export.invalidRows.map(\.reason) == ["Unreadable amount “ten”", "Expected 10 fields, found 3"])

        // A byte order mark and CRLF line ends number the rows the same way, and the
        // receipt keeps the ordinals whatever the rows are called on screen.
        let windows = try LegacyExport(data: Data(("\u{FEFF}" + text.replacingOccurrences(of: "\n", with: "\r\n")).utf8))
        #expect(windows.invalidRows.map(\.fileRow) == [2, 5])
        let batch = try ImportPlanner.plan(export, options: ImportOptions(
            reportingCurrency: "USD", cutoffDay: day("2024-03-03")
        ))
        #expect(batch.rows.map(\.ordinal) == [0, 1, 2])
        #expect(batch.rows.map(\.outcome) == [.skippedWithError, .applied, .skippedWithError])
    }

    @Test func reorderedOrUnknownTransactionHeaderStopsTheImport() throws {
        let text = try fixtureText("legacy-ledger.csv")
        let header = "\"DATE\",\"TYPE\",\"FROM ACCOUNT\",\"TO ACCOUNT / TO CATEGORY\",\"AMOUNT\""
        #expect(text.hasPrefix(header))
        func replacingHeader(with other: String) -> Data {
            Data(text.replacingOccurrences(of: header, with: other).utf8)
        }

        let exchanged = "\"DATE\",\"TYPE\",\"TO ACCOUNT / TO CATEGORY\",\"FROM ACCOUNT\",\"AMOUNT\""
        let renamed = "\"DATE\",\"TYPE\",\"ACCOUNT\",\"TARGET\",\"AMOUNT\""
        let blank = "\"\",\"TYPE\",\"FROM ACCOUNT\",\"TO ACCOUNT / TO CATEGORY\",\"AMOUNT\""
        for other in [exchanged, renamed, blank] {
            #expect(throws: LegacyExportError.unrecognizedTransactionHeader) {
                try LegacyExport(data: replacingHeader(with: other))
            }
        }
        // The amount pairs trade places the same way.
        #expect(throws: LegacyExportError.unrecognizedTransactionHeader) {
            try LegacyExport(data: Data(text.replacingOccurrences(
                of: "\"AMOUNT\",\"CURRENCY\",\"AMOUNT 2\",\"CURRENCY 2\"",
                with: "\"AMOUNT 2\",\"CURRENCY 2\",\"AMOUNT\",\"CURRENCY\""
            ).utf8))
        }
        // A first row that is data, such as a transaction with an unreadable date, is no
        // header either.
        #expect(throws: LegacyExportError.unrecognizedTransactionHeader) {
            try LegacyExport(data: Data("someday,Expense,Wallet,Props,3,USD,3,USD,,\nNAME,BALANCE,CURRENCY\nWallet,7,USD\n".utf8))
        }

        // Case and padding around a label do not change the layout.
        let relaxed = try LegacyExport(data: replacingHeader(
            with: "\" date \",\"Type\",\"From account\",\"To Account / To Category\",\"amount\""
        ))
        #expect(relaxed.transactions.map(\.kind) == [.expense, .expense, .transfer, .income])
        #expect(relaxed.transactions[2].fromAccount == "Envelope USD")
        #expect(relaxed.transactions[2].destination == "Pocket EUR")
    }

    @Test func readsAFileWithOnlyBalances() throws {
        let export = try LegacyExport(data: Data("\"NAME\",\"BALANCE\",\"CURRENCY\"\n\"Tin\",\"5\",\"EUR\"\n,\n".utf8))
        #expect(export.transactions.isEmpty)
        #expect(export.closings.map(\.name) == ["Tin"])
        #expect(ImportPlanner.preview(export).lastDay == nil)
        #expect(ImportPlanner.preview(export).proposedReportingCurrency == "EUR")
    }

    /// A currency field was put in capitals as a whole before it was checked. Capitals of a
    /// long s are `S` and those of `ß` are `SS`, so `uſd` was read as USD and the two
    /// characters `ßD` as the code SSD: a row or a balance in a currency its field does not
    /// name.
    @Test func currencyFieldIsAsciiLettersBeforeItIsPutInCapitals() throws {
        #expect(CurrencyCode.legacyCSV("usd") == "USD")
        #expect(CurrencyCode.legacyCSV("Usd") == "USD")
        #expect(CurrencyCode.legacyCSV("USDT") == "USDT")
        #expect(CurrencyCode.legacyCSV("abcdef") == "ABCDEF")
        for field in [
            "u\u{017F}d", "\u{00DF}D", "u\u{00DF}", "\u{FB01}at", "us\u{0131}", "\u{FF35}SD", "USD ", " usd", "us",
            "abcdefg", "us1", "", "U.S", "u\u{0301}sd",
        ] {
            #expect(CurrencyCode.legacyCSV(field) == nil, "\(field.debugDescription)")
        }
        // A typed code loses the space around it and nothing else.
        #expect(CurrencyCode.typed(" usd ") == "USD")
        #expect(CurrencyCode.typed("u\u{017F}d") == "U\u{017F}D")
        #expect(!CurrencyCode.isValid(CurrencyCode.typed("u\u{017F}d")))
        #expect(!CurrencyCode.isValid(CurrencyCode.typed("\u{00DF}d")))

        // A transaction with such a field is set aside, with the field as the file has it.
        let export = try LegacyExport(data: exportData(
            rows: [
                "02.03.2024,Expense,Jar,Props,3,u\u{017F}d,3,USD,,",
                "02.03.2024,Expense,Jar,Props,3,USD,3,\u{00DF}D,,",
                "02.03.2024,Expense,Jar,Props,3,usd,3,Usd,,",
            ],
            closings: ["Jar,7,usd"]
        ))
        #expect(export.invalidRows.map(\.reason) == [
            "Unreadable currency “u\u{017F}d”", "Unreadable second currency “\u{00DF}D”",
        ])
        #expect(export.transactions.map(\.ordinal) == [2])
        #expect(export.transactions.map(\.currency) == ["USD"])
        #expect(export.transactions.map(\.currency2) == ["USD"])
        #expect(export.closings.map(\.currency) == ["USD"])

        // A balance with one stops the import, as any unreadable balance row does.
        for field in ["u\u{017F}d", "\u{00DF}D"] {
            #expect(throws: LegacyExportError.invalidClosingRow(record: 1, field: "currency", value: field)) {
                try LegacyExport(data: exportData(rows: [], closings: ["Jar,7,\(field)"]))
            }
        }
    }

    @Test func malformedFirstBalanceCannotStandInForTheClosingHeader() throws {
        let transactions = """
        DATE,TYPE,FROM ACCOUNT,TO ACCOUNT / TO CATEGORY,AMOUNT,CURRENCY,AMOUNT 2,CURRENCY 2,TAGS,NOTES
        02.03.2024,Income,Jar,Pay,2,USD,2,USD,,
        ,

        """
        for prefix in ["", transactions] {
            for row in ["Jar,N/A,USD", "Jar,unknown,usd", "Jar,-,USD", "Jar,BALANCE,USD", "Jar,BALANCE,CURRENCY"] {
                #expect(throws: LegacyExportError.missingClosingHeader) {
                    try LegacyExport(data: Data("\(prefix)\(row)\nSpare,10,USD\n".utf8))
                }
            }
            #expect(throws: LegacyExportError.invalidClosingRow(record: 1, field: "balance", value: "N/A")) {
                try LegacyExport(data: Data("\(prefix)Name, Balance, Currency\nJar,N/A,USD\nSpare,10,USD\n".utf8))
            }
        }
    }

    /// With a trailing comma on the balance header and on its rows, none of them has three
    /// fields. They used to be set aside as bad transactions, and the import went through
    /// with the account archived and opening at zero instead of at its exported balance.
    @Test func miscountedClosingTableStopsTheImport() throws {
        let transactions = """
        DATE,TYPE,FROM ACCOUNT,TO ACCOUNT / TO CATEGORY,AMOUNT,CURRENCY,AMOUNT 2,CURRENCY 2,TAGS,NOTES
        02.03.2024,Income,Jar,Pay,2,USD,2,USD,,
        ,

        """
        let tables = [
            // A trailing comma on every record.
            "NAME,BALANCE,CURRENCY,\nJar,7,USD,\n",
            // An extra or a missing column.
            "NAME,BALANCE,CURRENCY,NOTE\nJar,7,USD,kept\n",
            "NAME,BALANCE\nJar,7\n",
            // Padded to the width of the transaction table, as a spreadsheet saves the file.
            "NAME,BALANCE,CURRENCY,,,,,,,\nJar,7,USD,,,,,,,\n",
            "NAME,BALANCE,CURRENCY,NOTE,,,,,,\nJar,7,USD,kept,,,,,,\n",
            // The same rows with the header lost.
            "Jar,7,USD,\n",
            "Jar,7,USD,,,,,,,\n",
        ]
        for table in tables {
            #expect(throws: LegacyExportError.missingClosingHeader, "\(table)") {
                try LegacyExport(data: Data((transactions + table).utf8))
            }
        }
        #expect(throws: LegacyExportError.missingClosingHeader) {
            try LegacyExport(data: try fixture("legacy-trailing-commas.csv"))
        }
        // A file of balances alone is refused the same way.
        #expect(throws: LegacyExportError.missingClosingHeader) {
            try LegacyExport(data: Data("NAME,BALANCE,CURRENCY,\nJar,7,USD,\n".utf8))
        }
        // Under a good header a miscounted balance is named.
        #expect(throws: LegacyExportError.invalidClosingRow(record: 1, field: "field count", value: "4")) {
            try LegacyExport(data: Data((transactions + "NAME,BALANCE,CURRENCY\nJar,7,USD,\n").utf8))
        }

        // A transaction is still only set aside: one with an unreadable date and its ten
        // fields, and a dated one of any length.
        let export = try LegacyExport(data: Data((
            transactions + "someday,Expense,Jar,Props,3,USD,3,USD,,\n01.03.2024,Expense,Jar,Props,\n"
                + "NAME,BALANCE,CURRENCY\nJar,7,USD\n"
        ).utf8))
        #expect(export.transactions.count == 1)
        #expect(export.invalidRows.map(\.reason) == ["Unreadable date “someday”", "Expected 10 fields, found 5"])
        #expect(export.closings.map(\.balance.text) == ["7"])
    }

    /// Dropping the first row of a table as its header loses a transaction or a balance when
    /// the header is not there. Version 1 imported such an account archived, opening at zero.
    @Test func missingOrMiscountedHeaderStopsTheImport() throws {
        let text = try fixtureText("legacy-ledger.csv")
        let closingHeader = "\"NAME\",\"BALANCE\",\"CURRENCY\"\n"
        #expect(text.contains(closingHeader))

        // No closing header: the first balance would be the one dropped.
        #expect(throws: LegacyExportError.missingClosingHeader) {
            try LegacyExport(data: Data(text.replacingOccurrences(of: closingHeader, with: "").utf8))
        }
        // A header with an extra or a missing column is set aside as a bad transaction, which
        // again leaves the first balance in the header's place.
        for miscounted in ["\"NAME\",\"BALANCE\",\"CURRENCY\",\"NOTE\"\n", "\"NAME\",\"BALANCE\"\n"] {
            #expect(throws: LegacyExportError.missingClosingHeader) {
                try LegacyExport(data: Data(text.replacingOccurrences(of: closingHeader, with: miscounted).utf8))
            }
        }
        // A first balance too malformed to import still reads as data, not as a header.
        for balance in ["-120,50", ""] {
            let rows = "\"Tin\",\"\(balance)\",\"EUR\"\n\"Jar\",\"5\",\"EUR\"\n"
            #expect(throws: LegacyExportError.missingClosingHeader) {
                try LegacyExport(data: Data(rows.utf8))
            }
        }
        #expect(throws: LegacyExportError.missingClosingHeader) {
            try LegacyExport(data: Data("\"Tin\",\"40\",\"EUR\"\n".utf8))
        }

        // No transaction header: the newest transaction would be the one dropped.
        let headerEnd = try #require(text.firstIndex(of: "\n"))
        #expect(throws: LegacyExportError.missingTransactionHeader) {
            try LegacyExport(data: Data(text[text.index(after: headerEnd)...].utf8))
        }

        // A first row of three fields that starts with a date is a transaction cut short.
        #expect(throws: LegacyExportError.missingTransactionHeader) {
            try LegacyExport(data: Data("05.02.2024,Expense,Wallet\nNAME,BALANCE,CURRENCY\nTin,40,EUR\n".utf8))
        }

        // Known localized closing headers still pass.
        let localized = try LegacyExport(data: try fixture("legacy-localized.csv"))
        #expect(localized.closings.count == 3)
        let valuta = try LegacyExport(data: Data("\"NAAM\",\"SALDO\",\"VALUTA\"\n\"Tin\",\"40\",\"EUR\"\n".utf8))
        #expect(valuta.closings.map(\.balance.text) == ["40"])
    }
}
