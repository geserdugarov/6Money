import Foundation
import Testing
@testable import LedgerCore

@Suite struct SearchTests {
    @Test func keysFoldCaseInFullAndNormalize() {
        // Lowercasing alone leaves ß, so STRASSE would not find Straße.
        #expect(SearchKey.make("Straße") == "strasse")
        #expect(SearchKey.make("STRASSE") == SearchKey.make("Straße"))
        // The capital sharp s lowercases to ß and does not uppercase to SS. Only folding
        // brings all three spellings together.
        #expect(SearchKey.make("STRAẞE") == "strasse")
        #expect(SearchKey.make("Maut, STRAẞE 7").contains(SearchKey.make("Straße")))
        // Every sigma folds to one letter, so a word's ending matches inside a longer word.
        #expect(SearchKey.make("ΣΟΣΙ").contains(SearchKey.make("ΣΟΣ")))
        #expect(SearchKey.make("όσος") == SearchKey.make("ΌΣΟΣ"))
        #expect(SearchKey.make("İstanbul") == SearchKey.make("i\u{0307}STANBUL"))
        #expect(SearchKey.make("ПРОБА") == SearchKey.make("проба"))
        #expect(SearchKey.make("ΌΣΟΣ") == SearchKey.make("όσος"))
        #expect(SearchKey.make("ﬁlm") == SearchKey.make("FILM"))
        // A decomposed é matches the precomposed one.
        #expect(SearchKey.make("Cafe\u{0301}") == SearchKey.make("CAFÉ"))
        #expect(SearchKey.make("") == "")
    }

    @Test func searchFindsFoldedLabelsAndNotes() throws {
        let account = Account(id: UUID(), name: "Geldbörse", currency: "EUR", icon: "bag", color: "red", position: 0)
        let category = Category(id: UUID(), kind: .expense, name: "Straße", icon: "car", color: "sky", position: 0)
        let day = try #require(LedgerDay(iso: "2024-03-02"))
        let five = try #require(Amount(text: "-5"))
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "EUR", accounts: [account], categories: [category],
            entries: [
                Entry(
                    id: UUID(), day: day, sequence: 0, kind: .expense,
                    postings: [Posting(accountID: account.id, amount: five)], categoryID: category.id,
                    reportingAmount: five, note: "Maut, Weißwurst"
                ),
            ]
        )
        func found(_ query: String) -> Int {
            snapshot.dayGroups(in: .allTime, scope: .all, settings: PeriodSettings(), matching: query)
                .reduce(0) { $0 + $1.entries.count }
        }
        #expect(found("STRASSE") == 1)
        #expect(found("straße") == 1)
        #expect(found("STRAẞE") == 1)
        #expect(found("weiẞwurst") == 1)
        #expect(found("WEISSWURST") == 1)
        #expect(found("geldBÖRSE") == 1)
        #expect(found("  maut ") == 1)
        #expect(found("gasse") == 0)
    }
}
