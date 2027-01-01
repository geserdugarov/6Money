import Foundation
import LedgerCore

/// The words a screen uses for days and periods. English only for now.
public enum PeriodText {
    static let months = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]
    static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    public static func monthName(_ month: Int) -> String {
        months[(month - 1) % 12]
    }

    static func shortMonth(_ month: Int) -> String {
        String(monthName(month).prefix(3))
    }

    /// `25 November`, with the year when it differs from `currentYear`.
    public static func longDay(_ day: LedgerDay, currentYear: Int? = nil) -> String {
        let text = "\(day.day) \(monthName(day.month))"
        return currentYear == nil || currentYear == day.year ? text : "\(text) \(day.year)"
    }

    /// `November 2026`.
    public static func monthYear(_ day: LedgerDay) -> String {
        "\(monthName(day.month)) \(day.year)"
    }

    /// `23 – 29 Nov`, `30 Nov – 6 Dec`, or `30 Dec 2025 – 5 Jan 2026`. The year is left off
    /// when both ends fall in `omittingYear`.
    public static func range(_ start: LedgerDay, _ end: LedgerDay, omittingYear: Int? = nil) -> String {
        let dash = " \u{2013} "
        if start.year != end.year {
            return "\(start.day) \(shortMonth(start.month)) \(start.year)\(dash)\(end.day) \(shortMonth(end.month)) \(end.year)"
        }
        let year = omittingYear == start.year ? "" : " \(start.year)"
        if start.month == end.month {
            return "\(start.day)\(dash)\(end.day) \(shortMonth(end.month))\(year)"
        }
        return "\(start.day) \(shortMonth(start.month))\(dash)\(end.day) \(shortMonth(end.month))\(year)"
    }

    /// The label on the period chip, in capitals: `YEAR 2026`.
    public static func title(_ period: Period, settings: PeriodSettings, today: LedgerDay) -> String {
        switch period {
        case .allTime:
            return "ALL TIME"
        case .day(let day):
            return day == today ? "TODAY" : longDay(day, currentYear: today.year).uppercased()
        case .week:
            guard let bounds = period.bounds(settings) else { return "" }
            return range(bounds.lowerBound, bounds.upperBound, omittingYear: today.year).uppercased()
        case .month(let year, let month):
            return "\(monthName(month)) \(year)".uppercased()
        case .year(let year):
            return "YEAR \(year)"
        case .range(let start, let end):
            return range(min(start, end), max(start, end)).uppercased()
        }
    }

    /// The small badge beside the chip label.
    public static func badge(_ period: Period) -> String {
        switch period {
        case .allTime: return "∞"
        case .day: return "1"
        case .week: return "7"
        case .month: return "30"
        case .year: return "365"
        case .range: return "…"
        }
    }

    /// `TODAY`, `YESTERDAY`, or the weekday in capitals.
    public static func relative(_ day: LedgerDay, today: LedgerDay) -> String {
        switch today.ordinal - day.ordinal {
        case 0: return "TODAY"
        case 1: return "YESTERDAY"
        default: return weekdays[day.weekday - 1].uppercased()
        }
    }
}

/// One choice in the period sheet.
public struct PeriodOption: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        case range, allTime, selectDay, week, today, year, month
    }

    public var kind: Kind
    public var title: String
    public var subtitle: String
    public var badge: String
    /// True for the one choice that names the days the reports cover.
    public var isSelected: Bool
    /// The period a tap selects. Nil when the choice needs a date picker first.
    public var period: Period?

    public var id: String { kind.rawValue }

    /// The choices in the order the sheet lays them out.
    ///
    /// Week, Month and Year name the ones `today` falls in, and a tap selects those. Each is
    /// marked only while it is the period in effect. After stepping back from 2027 to 2026
    /// the reports cover a year that no tile offers, as with a day other than today. Select
    /// range shows the first and last day of whatever is in effect, so it is the tile that
    /// is marked then, and it opens on those days.
    public static func all(current: Period, today: LedgerDay, settings: PeriodSettings) -> [PeriodOption] {
        let week = Period.week(containing: today, settings: settings)
        let month = Period.month(containing: today, settings: settings)
        let year = Period.year(containing: today, settings: settings)
        let weekBounds = week.bounds(settings)!
        let currentBounds = current.bounds(settings)

        let selected: Kind
        switch current {
        case .allTime: selected = .allTime
        case .day(let day): selected = day == today ? .today : .selectDay
        case .week: selected = current == week ? .week : .range
        case .month: selected = current == month ? .month : .range
        case .year: selected = current == year ? .year : .range
        case .range: selected = .range
        }

        let rangeSubtitle = currentBounds.map { PeriodText.range($0.lowerBound, $0.upperBound) } ?? "Any two days"
        var daySubtitle = ""
        if case .day(let day) = current, day != today {
            daySubtitle = PeriodText.longDay(day, currentYear: today.year)
        }
        var yearText = ""
        if case .year(let value) = year { yearText = "Year \(value)" }
        var monthText = ""
        if case .month(let value, let number) = month { monthText = "\(PeriodText.monthName(number)) \(value)" }

        return [
            PeriodOption(kind: .range, title: "Select range", subtitle: rangeSubtitle, badge: "…",
                         isSelected: selected == .range, period: nil),
            PeriodOption(kind: .allTime, title: "All time", subtitle: "", badge: "∞",
                         isSelected: selected == .allTime, period: .allTime),
            PeriodOption(kind: .selectDay, title: "Select day", subtitle: daySubtitle, badge: "▦",
                         isSelected: selected == .selectDay, period: nil),
            PeriodOption(kind: .week, title: "Week",
                         subtitle: PeriodText.range(weekBounds.lowerBound, weekBounds.upperBound, omittingYear: today.year),
                         badge: "7", isSelected: selected == .week, period: week),
            PeriodOption(kind: .today, title: "Today", subtitle: PeriodText.longDay(today), badge: "1",
                         isSelected: selected == .today, period: .day(today)),
            PeriodOption(kind: .year, title: "Year", subtitle: yearText, badge: "365",
                         isSelected: selected == .year, period: year),
            PeriodOption(kind: .month, title: "Month", subtitle: monthText, badge: "30",
                         isSelected: selected == .month, period: month),
        ]
    }
}
