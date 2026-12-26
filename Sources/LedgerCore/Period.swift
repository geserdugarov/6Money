import Foundation

private extension LedgerDay {
    static let first = LedgerDay(year: 1, month: 1, day: 1)!
    static let last = LedgerDay(year: 9999, month: 12, day: 31)!
}

public struct PeriodSettings: Sendable, Hashable {
    /// The ISO weekday that starts a week. Monday is 1.
    public var firstWeekday: Int
    /// The day that starts a month, clamped to each month's length.
    public var monthStartDay: Int

    public init(firstWeekday: Int = 1, monthStartDay: Int = 1) {
        self.firstWeekday = firstWeekday
        self.monthStartDay = monthStartDay
    }

    func monthStart(year: Int, month: Int) -> LedgerDay {
        // Include the first days of the calendar even with a late month start.
        if year == LedgerDay.first.year, month == 1 { return .first }
        return LedgerDay.clamped(year: year, month: month, day: monthStartDay)
    }

    fileprivate func weekOffset(_ day: LedgerDay) -> Int {
        (day.weekday - firstWeekday + 7) % 7
    }
}

/// The span of days a screen reports on.
public enum Period: Sendable, Hashable {
    case allTime
    case day(LedgerDay)
    case week(start: LedgerDay)
    case month(year: Int, month: Int)
    case year(Int)
    case range(start: LedgerDay, end: LedgerDay)

    public static func week(containing day: LedgerDay, settings: PeriodSettings) -> Period {
        let start = max(LedgerDay.first.ordinal, day.ordinal - settings.weekOffset(day))
        return .week(start: LedgerDay(ordinal: start))
    }

    public static func month(containing day: LedgerDay, settings: PeriodSettings) -> Period {
        if day < settings.monthStart(year: day.year, month: day.month) {
            let (year, month) = Period.shifted(year: day.year, month: day.month, by: -1)
            return .month(year: year, month: month)
        }
        return .month(year: day.year, month: day.month)
    }

    public static func year(containing day: LedgerDay, settings: PeriodSettings) -> Period {
        day < settings.monthStart(year: day.year, month: 1) ? .year(day.year - 1) : .year(day.year)
    }

    /// The first and last days, both included. Nil for all time.
    public func bounds(_ settings: PeriodSettings) -> ClosedRange<LedgerDay>? {
        switch self {
        case .allTime:
            return nil
        case .day(let day):
            return day...day
        case .week(let start):
            let clipped = start == .first ? settings.weekOffset(start) : 0
            let end = min(LedgerDay.last.ordinal, start.ordinal + 6 - clipped)
            return start...LedgerDay(ordinal: end)
        case .month(let year, let month):
            let start = settings.monthStart(year: year, month: month)
            if year == LedgerDay.last.year, month == 12 { return start...LedgerDay.last }
            let (nextYear, nextMonth) = Period.shifted(year: year, month: month, by: 1)
            return start...settings.monthStart(year: nextYear, month: nextMonth).adding(days: -1)
        case .year(let year):
            let start = settings.monthStart(year: year, month: 1)
            if year == LedgerDay.last.year { return start...LedgerDay.last }
            return start...settings.monthStart(year: year + 1, month: 1).adding(days: -1)
        case .range(let start, let end):
            return min(start, end)...max(start, end)
        }
    }

    public func contains(_ day: LedgerDay, settings: PeriodSettings) -> Bool {
        bounds(settings)?.contains(day) ?? true
    }

    public func next(_ settings: PeriodSettings) -> Period {
        stepped(by: 1, settings)
    }

    public func previous(_ settings: PeriodSettings) -> Period {
        stepped(by: -1, settings)
    }

    private func stepped(by direction: Int, _ settings: PeriodSettings) -> Period {
        guard let bounds = bounds(settings) else { return self }
        if direction > 0 ? bounds.upperBound == .last : bounds.lowerBound == .first { return self }
        switch self {
        case .allTime:
            return .allTime
        case .day(let day):
            return .day(day.adding(days: direction))
        case .week(let start):
            if direction > 0 { return .week(start: bounds.upperBound.adding(days: 1)) }
            return .week(start: LedgerDay(ordinal: max(LedgerDay.first.ordinal, start.ordinal - 7)))
        case .month(let year, let month):
            let (newYear, newMonth) = Period.shifted(year: year, month: month, by: direction)
            return .month(year: newYear, month: newMonth)
        case .year(let year):
            return .year(year + direction)
        case .range:
            let length = bounds.upperBound.ordinal - bounds.lowerBound.ordinal + 1
            let start = bounds.lowerBound.ordinal + length * direction
            let end = bounds.upperBound.ordinal + length * direction
            guard start >= LedgerDay.first.ordinal, end <= LedgerDay.last.ordinal else { return self }
            return .range(start: LedgerDay(ordinal: start), end: LedgerDay(ordinal: end))
        }
    }

    private static func shifted(year: Int, month: Int, by delta: Int) -> (Int, Int) {
        let index = year * 12 + (month - 1) + delta
        return (index / 12, index % 12 + 1)
    }
}
