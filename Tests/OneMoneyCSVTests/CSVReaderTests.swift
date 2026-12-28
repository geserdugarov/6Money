import Foundation
import LedgerCore
import Testing
@testable import OneMoneyCSV

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Suite struct CSVReaderTests {
    @Test func readsQuotesCommasAndEmbeddedNewlines() throws {
        let records = try CSVReader.records(try fixture("legacy-parser-cases.csv"))
        #expect(records.count == 10)
        #expect(records[0].count == 10)
        #expect(records[1][9] == "  keep \"both\"\nlines  ")
        #expect(records[2][9] == "Intermission")
        #expect(records[4] == ["", ""])
        #expect(records[6] == ["NAME", "BALANCE", "CURRENCY"])
        #expect(records[9] == ["", ""])
    }

    @Test func recordTerminatorsAndByteOrderMarkAreFraming() throws {
        let plain = try fixture("legacy-parser-cases.csv")
        let expected = try CSVReader.records(plain)
        let text = try #require(String(data: plain, encoding: .utf8))

        // Only the terminators outside quotes change. The note keeps its own line feed.
        var crlf = ""
        var inQuotes = false
        for character in text {
            if character == "\"" { inQuotes.toggle() }
            crlf += character == "\n" && !inQuotes ? "\r\n" : String(character)
        }
        #expect(try CSVReader.records(Data(crlf.utf8)) == expected)
        #expect(try CSVReader.records(Data([0xEF, 0xBB, 0xBF]) + plain) == expected)
    }

    @Test func handlesEdgesOfTheFormat() throws {
        #expect(try CSVReader.records(Data("a,b".utf8)) == [["a", "b"]])
        #expect(try CSVReader.records(Data("a,b\n".utf8)) == [["a", "b"]])
        #expect(try CSVReader.records(Data("a\n\nb\n".utf8)) == [["a"], [""], ["b"]])
        #expect(try CSVReader.records(Data("\"\",x\n".utf8)) == [["", "x"]])
        #expect(try CSVReader.records(Data()) == [])
        #expect(throws: CSVError.unterminatedQuote) {
            try CSVReader.records(Data("\"open".utf8))
        }
        #expect(throws: CSVError.notUTF8) {
            try CSVReader.records(Data([0xFF, 0xFE, 0x41]))
        }
    }

    /// `Jar,"5"6,USD` used to read as a balance of 56.
    @Test func quotedFieldEndsAtItsClosingQuote() throws {
        #expect(throws: CSVError.textAfterQuotedField(record: 1)) {
            try CSVReader.records(Data("Jar,\"5\"6,USD\n".utf8))
        }
        #expect(throws: CSVError.textAfterQuotedField(record: 3)) {
            try CSVReader.records(Data("a,b\n\n\"x\" ,y\n".utf8))
        }
        #expect(throws: CSVError.textAfterQuotedField(record: 1)) {
            try CSVReader.records(Data("\"\"x".utf8))
        }
        // A quote that opens right after the closing one is not a second field either.
        #expect(throws: CSVError.textAfterQuotedField(record: 1)) {
            try CSVReader.records(Data("\"5\" \"6\"\n".utf8))
        }

        // A comma, either terminator, and the end of the file all end the field.
        #expect(try CSVReader.records(Data("\"a\",\"b\"\r\n\"c\"\n\"d\"".utf8)) == [["a", "b"], ["c"], ["d"]])
        #expect(try CSVReader.records(Data("\"a\"\r\"b\"".utf8)) == [["a"], ["b"]])
        // A doubled quote is still a quote inside the field, and a quote inside an unquoted
        // field is kept as it is, where the amount check then refuses it.
        #expect(try CSVReader.records(Data("\"5\"\"6\",x".utf8)) == [["5\"6", "x"]])
        #expect(try CSVReader.records(Data("5\"6,x".utf8)) == [["5\"6", "x"]])

        let export = exportData(rows: [], closings: ["Jar,\"5\"6,USD"])
        #expect(throws: CSVError.textAfterQuotedField(record: 4)) {
            try LegacyExport(data: export)
        }
    }

    @Test func keepsTextAroundANulCharacter() throws {
        #expect(try CSVReader.records(Data("start\u{0}end,x\n".utf8)) == [["start\u{0}end", "x"]])
    }
}

@Suite struct ImportIdentityTests {
    struct Vectors: Decodable {
        struct File: Decodable {
            struct Vector: Decodable {
                let tag: String
                let key: [String]
                let uuid: String
            }

            let fixture: String
            let sha256: String
            let vectors: [Vector]
        }

        let namespace: String
        let files: [File]
    }

    @Test func recordIDsMatchTheTrackedVectors() throws {
        let vectors = try JSONDecoder().decode(Vectors.self, from: try fixture("import-identity-v1.json"))
        #expect(ImportIdentity.namespace.uuidString.lowercased() == vectors.namespace)
        var checked = 0
        for file in vectors.files {
            #expect(ImportIdentity.sha256Hex(try fixture(file.fixture)) == file.sha256)
            for vector in file.vectors {
                let id = ImportIdentity.recordID(tag: vector.tag, fileDigest: file.sha256, key: vector.key)
                #expect(id.uuidString.lowercased() == vector.uuid, "\(vector.tag) \(vector.key)")
                checked += 1
            }
        }
        #expect(checked == 19)
    }

    @Test func fingerprintsMatchThePlan() {
        let transfer = ["2024-03-02", "Transfer", "Envelope USD", "Pocket EUR", "10", "USD", "8", "EUR", "", ""]
        #expect(ImportIdentity.fingerprint(transfer)
            == "3565c3d103fb8948683b33ccf4c7c3d8c8a9633c11196a5a64aa441f718c7b03")
    }
}
