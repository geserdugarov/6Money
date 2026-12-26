import Testing
@testable import LedgerCore

@Suite struct PeriodTests {
    private let standard = PeriodSettings()

    private func day(_ iso: String) -> LedgerDay {
        LedgerDay(iso: iso)!
    }

    private func bounds(_ period: Period, _ settings: PeriodSettings) -> [String] {
        let range = period.bounds(settings)!
        return [range.lowerBound.iso, range.upperBound.iso]
    }

    @Test func weekFollowsTheConfiguredStart() {
        let wednesday = day("2026-11-25")
        #expect(bounds(.week(containing: wednesday, settings: standard), standard) == ["2026-11-23", "2026-11-29"])
        let sundayStart = PeriodSettings(firstWeekday: 7)
        #expect(bounds(.week(containing: wednesday, settings: sundayStart), sundayStart) == ["2026-11-22", "2026-11-28"])
        #expect(bounds(.week(containing: day("2026-11-23"), settings: standard), standard) == ["2026-11-23", "2026-11-29"])
        #expect(bounds(.week(containing: day("2026-11-29"), settings: standard), standard) == ["2026-11-23", "2026-11-29"])
    }

    @Test func monthAndYearUseCalendarBoundsByDefault() {
        #expect(bounds(.month(year: 2024, month: 2), standard) == ["2024-02-01", "2024-02-29"])
        #expect(bounds(.month(year: 2023, month: 2), standard) == ["2023-02-01", "2023-02-28"])
        #expect(bounds(.year(2026), standard) == ["2026-01-01", "2026-12-31"])
        #expect(Period.month(containing: day("2026-11-25"), settings: standard) == .month(year: 2026, month: 11))
        #expect(Period.year(containing: day("2026-11-25"), settings: standard) == .year(2026))
    }

    @Test func monthStartClampsToEachMonth() {
        // With day 31 selected, February starts on its last day and March starts on the 31st.
        let late = PeriodSettings(monthStartDay: 31)
        #expect(bounds(.month(year: 2024, month: 2), late) == ["2024-02-29", "2024-03-30"])
        #expect(bounds(.month(year: 2023, month: 2), late) == ["2023-02-28", "2023-03-30"])
        #expect(bounds(.month(year: 2024, month: 3), late) == ["2024-03-31", "2024-04-29"])
        #expect(Period.month(containing: day("2024-03-30"), settings: late) == .month(year: 2024, month: 2))
        #expect(Period.month(containing: day("2024-03-31"), settings: late) == .month(year: 2024, month: 3))
        #expect(Period.month(containing: day("2024-01-15"), settings: late) == .month(year: 2023, month: 12))
        #expect(bounds(.year(2024), late) == ["2024-01-31", "2025-01-30"])
        #expect(Period.year(containing: day("2024-01-30"), settings: late) == .year(2023))
    }

    @Test func stepsForwardAndBack() {
        #expect(Period.day(day("2024-02-29")).next(standard) == .day(day("2024-03-01")))
        #expect(Period.week(start: day("2026-11-23")).previous(standard) == .week(start: day("2026-11-16")))
        #expect(Period.month(year: 2026, month: 12).next(standard) == .month(year: 2027, month: 1))
        #expect(Period.month(year: 2026, month: 1).previous(standard) == .month(year: 2025, month: 12))
        #expect(Period.year(2026).previous(standard) == .year(2025))
        #expect(Period.allTime.next(standard) == .allTime)
        let range = Period.range(start: day("2026-01-01"), end: day("2026-01-10"))
        #expect(range.next(standard) == .range(start: day("2026-01-11"), end: day("2026-01-20")))
        #expect(range.previous(standard) == .range(start: day("2025-12-22"), end: day("2025-12-31")))
    }

    @Test func lastMonthAndYearEndOnTheLastLedgerDay() {
        let december = Period.month(year: 9999, month: 12)
        let year = Period.year(9999)
        #expect(bounds(december, standard) == ["9999-12-01", "9999-12-31"])
        #expect(bounds(year, standard) == ["9999-01-01", "9999-12-31"])
        let late = PeriodSettings(monthStartDay: 31)
        #expect(bounds(december, late) == ["9999-12-31", "9999-12-31"])
        #expect(bounds(year, late) == ["9999-01-31", "9999-12-31"])
        #expect(bounds(december.previous(late), late) == ["9999-11-30", "9999-12-30"])
        #expect(bounds(year.previous(late), late) == ["9998-01-31", "9999-01-30"])
    }

    @Test func stepsStayInsideTheCalendar() {
        let first = day("0001-01-01")
        let last = day("9999-12-31")
        for settings in [standard, PeriodSettings(firstWeekday: 7, monthStartDay: 31)] {
            let initial: [Period] = [
                .day(first), .week(containing: first, settings: settings),
                .month(containing: first, settings: settings), .year(containing: first, settings: settings),
                .range(start: first, end: first.adding(days: 2)),
            ]
            for period in initial {
                #expect(period.bounds(settings)?.lowerBound == first)
                #expect(period.previous(settings) == period)
                #expect(period.next(settings).previous(settings) == period)
            }
            let final: [Period] = [
                .day(last), .week(containing: last, settings: settings),
                .month(containing: last, settings: settings), .year(containing: last, settings: settings),
                .range(start: last.adding(days: -2), end: last),
            ]
            for period in final {
                #expect(period.bounds(settings)?.upperBound == last)
                #expect(period.next(settings) == period)
                #expect(period.previous(settings).next(settings) == period)
            }
        }
        // A range moves by its full length or stays where it is.
        let early = Period.range(start: first.adding(days: 1), end: first.adding(days: 2))
        let late = Period.range(start: last.adding(days: -2), end: last.adding(days: -1))
        #expect(early.previous(standard) == early)
        #expect(late.next(standard) == late)
    }

    @Test func containsIncludesBothEnds() {
        let month = Period.month(year: 2024, month: 3)
        #expect(month.contains(day("2024-03-01"), settings: standard))
        #expect(month.contains(day("2024-03-31"), settings: standard))
        #expect(!month.contains(day("2024-04-01"), settings: standard))
        #expect(Period.allTime.contains(day("1999-01-01"), settings: standard))
        let backwards = Period.range(start: day("2024-03-10"), end: day("2024-03-01"))
        #expect(backwards.contains(day("2024-03-05"), settings: standard))
    }
}
