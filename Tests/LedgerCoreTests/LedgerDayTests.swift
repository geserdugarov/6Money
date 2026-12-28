import Testing
@testable import LedgerCore

@Suite struct LedgerDayTests {
    @Test func parsesBothTextForms() throws {
        let day = try #require(LedgerDay(legacyCSV: "02.03.2024"))
        #expect(day.iso == "2024-03-02")
        #expect(LedgerDay(iso: "2024-03-02") == day)
        #expect(LedgerDay(legacyCSV: "2.3.2024") == nil)
        #expect(LedgerDay(legacyCSV: "31.02.2024") == nil)
        #expect(LedgerDay(iso: "2023-02-29") == nil)
        #expect(LedgerDay(iso: "2024-02-29") != nil)
    }

    @Test func ordinalsRoundTripAcrossLeapYears() throws {
        #expect(LedgerDay(ordinal: 0).iso == "1970-01-01")
        #expect(LedgerDay(iso: "2000-03-01")?.ordinal == 11_017)
        var day = try #require(LedgerDay(iso: "1999-12-25"))
        for _ in 0..<1_600 {
            #expect(LedgerDay(ordinal: day.ordinal) == day)
            let next = day.adding(days: 1)
            #expect(next > day)
            day = next
        }
        #expect(LedgerDay(iso: "2024-02-28")?.adding(days: 1).iso == "2024-02-29")
        #expect(LedgerDay(iso: "2023-02-28")?.adding(days: 1).iso == "2023-03-01")
        #expect(LedgerDay(iso: "2024-01-01")?.adding(days: -1).iso == "2023-12-31")
    }

    @Test func weekdayIsISO() {
        #expect(LedgerDay(iso: "1970-01-01")?.weekday == 4)
        #expect(LedgerDay(iso: "2024-03-02")?.weekday == 6)
        #expect(LedgerDay(iso: "2026-11-23")?.weekday == 1)
        #expect(LedgerDay(iso: "2026-11-29")?.weekday == 7)
    }

    @Test func splitsCategoryLabels() {
        #expect(CategoryLabel.split("Travel (Hotels (EU))").parent == "Travel")
        #expect(CategoryLabel.split("Travel (Hotels (EU))").child == "Hotels (EU)")
        #expect(CategoryLabel.split("Sample books (Print)").child == "Print")
        for whole in ["Travel ()", "Travel (Hotels (EU)", "Allowance", "Travel(Hotels)", " (Hotels)", "A) (B"] {
            let split = CategoryLabel.split(whole)
            #expect(split.parent == whole)
            #expect(split.child == nil)
        }
    }
}
