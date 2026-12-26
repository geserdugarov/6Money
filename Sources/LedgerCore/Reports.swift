import Foundation

/// What a report covers: every account in the reporting currency, or one account in its own.
public enum ReportScope: Sendable, Hashable {
    case all
    case account(UUID)
}

/// The value of the listed accounts' balances in the reporting currency at confirmed rates.
/// Archived accounts are not listed and do not count.
public struct Holdings: Sendable, Equatable {
    public var total: Amount
    /// Currencies that hold a nonzero balance and have no rate. Their balances are left out.
    public var missingRates: [String]
}

public struct CategoryTotal: Sendable, Equatable, Identifiable {
    public var category: Category
    /// A positive amount for money spent or earned in the category.
    public var total: Amount

    public var id: UUID { category.id }
}

public struct PeriodSummary: Sendable, Equatable {
    public var currency: String
    public var starting: Amount
    public var ending: Amount
    /// Categorized income as a positive amount.
    public var income: Amount
    /// Categorized spending as a positive amount.
    public var expense: Amount
    /// Signed balance corrections.
    public var adjustments: Amount
    /// Signed net of transfer legs. Always zero across all accounts.
    public var transfers: Amount

    public var net: Amount { income - expense + adjustments + transfers }
}

public struct DayGroup: Sendable, Equatable, Identifiable {
    public var day: LedgerDay
    /// The signed change the day's entries make within the scope.
    public var net: Amount
    /// Newest first.
    public var entries: [Entry]

    public var id: LedgerDay { day }
}

extension LedgerSnapshot {
    public func holdings(on day: LedgerDay? = nil) -> Holdings {
        var total = Amount.zero
        var missing: [String] = []
        let balances = balances(through: day)
        for account in accounts where !account.isArchived {
            let balance = balances[account.id] ?? .zero
            if balance.isZero { continue }
            if let rate = rate(for: account.currency, on: day) {
                total += balance.multiplied(by: rate)
            } else if !missing.contains(account.currency) {
                missing.append(account.currency)
            }
        }
        return Holdings(total: total, missingRates: missing)
    }

    public func currency(of scope: ReportScope) -> String {
        switch scope {
        case .all: return reportingCurrency
        case .account(let id): return account(id)?.currency ?? reportingCurrency
        }
    }

    /// The account a new entry starts on in a scope: the scoped account while it is active.
    /// An archived account stays open for browsing its history and takes no new entries.
    public func entryAccountID(in scope: ReportScope) -> UUID? {
        guard case .account(let id) = scope, let account = account(id), !account.isArchived else {
            return nil
        }
        return id
    }

    /// The signed change an entry makes within a scope, or nil when it lies outside it.
    /// Across all accounts a transfer changes nothing and still belongs to the history.
    public func flow(_ entry: Entry, in scope: ReportScope) -> Amount? {
        switch scope {
        case .all: return entry.reportingAmount
        case .account(let id): return entry.movement(on: id)
        }
    }

    /// The balance before the first recorded movement.
    public func openingBalance(_ scope: ReportScope) -> Amount {
        switch scope {
        case .all: return reportingOpening?.amount ?? .zero
        case .account(let id): return openings[id] ?? .zero
        }
    }

    /// Entries of a period within a scope, newest first.
    public func entries(in period: Period, scope: ReportScope, settings: PeriodSettings) -> [Entry] {
        let bounds = period.bounds(settings)
        return entries.filter { entry in
            if let bounds, !bounds.contains(entry.day) { return false }
            return flow(entry, in: scope) != nil
        }
    }

    public func summary(of period: Period, scope: ReportScope, settings: PeriodSettings) -> PeriodSummary {
        let bounds = period.bounds(settings)
        var starting = openingBalance(scope)
        var summary = PeriodSummary(
            currency: currency(of: scope), starting: .zero, ending: .zero, income: .zero,
            expense: .zero, adjustments: .zero, transfers: .zero
        )
        for entry in entries {
            guard let flow = flow(entry, in: scope) else { continue }
            if let bounds {
                if entry.day < bounds.lowerBound {
                    starting += flow
                    continue
                }
                if entry.day > bounds.upperBound { continue }
            }
            switch entry.kind {
            case .income: summary.income += flow
            case .expense: summary.expense -= flow
            case .adjustment: summary.adjustments += flow
            case .transfer: summary.transfers += flow
            }
        }
        summary.starting = starting
        summary.ending = starting + summary.net
        return summary
    }

    /// Totals for each top-level category of one kind, in display order. A subcategory's
    /// entries count toward its parent. Archived categories appear only when they have a total.
    public func categoryTotals(
        _ kind: CategoryKind, period: Period, scope: ReportScope, settings: PeriodSettings
    ) -> [CategoryTotal] {
        let totals = totalsByCategory(kind, period: period, scope: scope, settings: settings) { id in
            rootCategory(of: id)?.id
        }
        return topLevelCategories(kind, includeArchived: true).compactMap { category in
            let total = totals[category.id] ?? .zero
            if category.isArchived && total.isZero { return nil }
            return CategoryTotal(category: category, total: total)
        }
    }

    /// Totals for a top-level category's own entries and each of its subcategories.
    public func subcategoryTotals(
        of parentID: UUID, period: Period, scope: ReportScope, settings: PeriodSettings
    ) -> [CategoryTotal] {
        guard let parent = category(parentID) else { return [] }
        let totals = totalsByCategory(parent.kind, period: period, scope: scope, settings: settings) { $0 }
        return ([parent] + subcategories(of: parentID, includeArchived: true)).compactMap { category in
            let total = totals[category.id] ?? .zero
            if total.isZero && (category.isArchived || category.id == parentID) { return nil }
            return CategoryTotal(category: category, total: total)
        }
    }

    private func totalsByCategory(
        _ kind: CategoryKind, period: Period, scope: ReportScope, settings: PeriodSettings,
        key: (UUID) -> UUID?
    ) -> [UUID: Amount] {
        let bounds = period.bounds(settings)
        let entryKind: EntryKind = kind == .income ? .income : .expense
        var totals: [UUID: Amount] = [:]
        for entry in entries where entry.kind == entryKind {
            if let bounds, !bounds.contains(entry.day) { continue }
            guard let flow = flow(entry, in: scope), let categoryID = entry.categoryID,
                  let key = key(categoryID) else { continue }
            totals[key, default: .zero] += kind == .income ? flow : flow.negated
        }
        return totals
    }

    /// A period's history grouped by day, newest first. A query keeps only matching entries.
    public func dayGroups(
        in period: Period, scope: ReportScope, settings: PeriodSettings, matching query: String = ""
    ) -> [DayGroup] {
        let needle = SearchKey.make(query.trimmingCharacters(in: .whitespacesAndNewlines))
        var groups: [DayGroup] = []
        for entry in entries(in: period, scope: scope, settings: settings) {
            if !needle.isEmpty, !searchText(for: entry).contains(needle) { continue }
            let flow = flow(entry, in: scope) ?? .zero
            if groups.last?.day == entry.day {
                groups[groups.count - 1].net += flow
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append(DayGroup(day: entry.day, net: flow, entries: [entry]))
            }
        }
        return groups
    }

    /// The folded text a search matches against: note, tags, category, and account names.
    public func searchText(for entry: Entry) -> String {
        var parts = [entry.note, entry.tags]
        if let categoryID = entry.categoryID {
            parts.append(categoryLabel(categoryID))
        }
        for posting in entry.postings {
            parts.append(account(posting.accountID)?.name ?? "")
        }
        return SearchKey.make(parts.joined(separator: "\n"))
    }
}

public enum SearchKey {
    /// A locale-independent key: case-folded and NFC-normalized.
    ///
    /// Unicode case folding maps every case variant of a letter to one form, so `Straße`,
    /// `STRASSE`, and `STRAẞE` share the key `strasse`. Changing case there and back does not:
    /// lowercasing leaves `ß`, and uppercasing leaves the capital `ẞ`. The text is decomposed
    /// first so that an accent typed as a separate mark folds like a precomposed letter.
    public static func make(_ text: String) -> String {
        text.decomposedStringWithCanonicalMapping
            .folding(options: .caseInsensitive, locale: nil)
            .precomposedStringWithCanonicalMapping
    }
}
