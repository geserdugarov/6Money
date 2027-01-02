import Foundation
import LedgerCore

/// How an amount is colored: money in, money out, or neither.
public enum Tone: Sendable, Equatable {
    case income
    case expense
    case neutral

    static func of(_ amount: Amount) -> Tone {
        amount.isPositive ? .income : amount.isNegative ? .expense : .neutral
    }
}

/// What rounding each shown amount on its own leaves over.
///
/// A total and its parts add up at stored precision. Rounded to cents one by one they can
/// miss by a cent or more: 1,004 and 1,004 show as 1 and 1 beside a total of 2,01. A screen
/// shows this remainder as a line of its own, so the amounts on it still add up.
enum DisplayRounding {
    static let scale = 2

    /// The shown total minus the sum of the shown parts. Zero when they agree.
    static func remainder(of total: Amount, parts: [Amount]) -> Amount {
        var remainder = total.rounded(toScale: scale)
        for part in parts {
            remainder -= part.rounded(toScale: scale)
        }
        return remainder
    }

    /// The remainder with its sign, `+0,01 $`, or nil when there is none.
    static func text(of total: Amount, parts: [Amount], currency: String) -> String? {
        let remainder = remainder(of: total, parts: parts)
        return remainder.isZero ? nil : AmountFormat.string(remainder, currency: currency, showPlus: true)
    }
}

/// The bar at the top of every tab: what is in scope and what it is worth.
public struct HeaderModel: Sendable, Equatable {
    public var title: String
    public var total: String
    /// Currencies that need a rate before the total can be shown.
    public var missingRates: [String]

    public init(snapshot: LedgerSnapshot, scope: ReportScope, today: LedgerDay = .today()) {
        switch scope {
        case .all:
            let holdings = snapshot.holdings(on: today)
            title = AccountChoice.allAccountsTitle
            missingRates = holdings.missingRates
            total = holdings.missingRates.isEmpty
                ? AmountFormat.string(holdings.total, currency: snapshot.reportingCurrency, fraction: .whole)
                : "Rate needed: " + holdings.missingRates.joined(separator: ", ")
        case .account(let id):
            let account = snapshot.account(id)
            // The scope menu's own title for the account, so the choice reads as it was made.
            title = AccountChoice.title(of: id, in: snapshot) ?? "Account"
            missingRates = []
            total = AmountFormat.string(
                snapshot.balance(of: id, through: today), currency: account?.currency, fraction: .whole
            )
        }
    }
}

/// An account as a menu offers it: the scope menu in the header, the account menu of the
/// entry form and the list of accounts a transfer can go to. The choice is made by ID. The
/// title only has to tell the choices apart, and the stored name stays as it is.
public struct AccountChoice: Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The account's name. Where another account among the choices reads the same, the
    /// currency code follows: `Cash (EUR)`. An import takes two accounts of one name in two
    /// currencies, and a menu item shows no balance to tell them apart by. Two accounts can
    /// also be created or renamed into one name and one currency. Their place among the
    /// accounts that read the same then follows, in the order of the account list:
    /// `Cash (USD) #1` and `Cash (USD) #2`.
    ///
    /// The scope menu lists every account together beside them, as `allAccountsTitle`. An
    /// account of that name reads like it, so it takes its currency code as well:
    /// `All accounts (USD)`.
    public var title: String
    public var icon: String

    /// What the scope menu and the header call every account together. No account's title
    /// reads the same.
    public static let allAccountsTitle = "All accounts"

    /// The active accounts of a ledger, in their order.
    public static func active(in snapshot: LedgerSnapshot) -> [AccountChoice] {
        choices(snapshot.activeAccounts)
    }

    /// What a screen calls an account where it shows the choice that was made: the title the
    /// menus give it among the active accounts. An archived account is in no menu and keeps
    /// its plain name, unless that reads like every account together or like the title of an
    /// active account, as in `shown(in:holding:)`. Nil when the ledger has no such account.
    public static func title(of id: UUID, in snapshot: LedgerSnapshot) -> String? {
        shown(in: snapshot, holding: [id]).first { $0.id == id }?.title
    }

    /// What a screen says of an archived account whose title would read like another one
    /// beside it.
    static let archivedMark = "archived"

    /// The accounts a screen shows together: the active ones, titled as every menu lists
    /// them, and after them the archived accounts among `held`.
    ///
    /// An entry keeps the accounts it was booked on, so its editor can hold an archived one
    /// beside the active accounts of its menu. Titled on its own, an archived `Pocket` read
    /// like the active `Pocket` a transfer ran to: both cards said `Pocket`, and reversing
    /// the transfer changed neither. An archived account whose title reads like an active
    /// one therefore says so, `Pocket (archived)`. Two archived accounts are first told
    /// apart from each other the way active ones are, by currency and then by number. The
    /// active titles stay as the menus give them, and so do the stored names and the IDs.
    public static func shown(in snapshot: LedgerSnapshot, holding held: [UUID]) -> [AccountChoice] {
        func reads(_ title: String) -> String {
            title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var shown = active(in: snapshot)
        var taken = Set(shown.map { reads($0.title) })
        let archived = snapshot.accounts.filter { $0.isArchived && held.contains($0.id) }
        for var choice in choices(archived) {
            if taken.contains(reads(choice.title)) {
                let marked = "\(choice.title) (\(archivedMark))"
                choice.title = marked
                // An active account can itself be named like that. The next free number then.
                var number = 0
                while taken.contains(reads(choice.title)) {
                    number += 1
                    choice.title = "\(marked) #\(number)"
                }
            }
            taken.insert(reads(choice.title))
            shown.append(choice)
        }
        return shown
    }

    public static func choices(_ accounts: [Account]) -> [AccountChoice] {
        // Names that differ only in the space around them look the same on screen.
        struct Label: Hashable {
            var name: String
            var currency: String?
        }
        func label(_ account: Account, withCurrency: Bool) -> Label {
            Label(
                name: account.name.trimmingCharacters(in: .whitespacesAndNewlines),
                currency: withCurrency ? account.currency : nil
            )
        }
        // The aggregate stands among the accounts like one more of them, with no currency.
        var counts: [Label: Int] = [Label(name: allAccountsTitle, currency: nil): 1]
        for account in accounts {
            counts[label(account, withCurrency: false), default: 0] += 1
            counts[label(account, withCurrency: true), default: 0] += 1
        }
        var places: [Label: Int] = [:]
        var titles = accounts.map { account in
            var title = account.name
            if (counts[label(account, withCurrency: false)] ?? 0) > 1 {
                title += " (\(account.currency))"
                let sameCurrency = label(account, withCurrency: true)
                if (counts[sameCurrency] ?? 0) > 1 {
                    places[sameCurrency, default: 0] += 1
                    title += " #\(places[sameCurrency] ?? 1)"
                }
            }
            return title
        }

        // A name can itself read like a title made here: an account called `Cash (USD) #1`
        // beside two called `Cash`. A title that still reads like another one gets the next
        // number that no title has.
        func shown(_ title: String) -> String {
            title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var taken: [String: Int] = [:]
        for title in titles {
            taken[shown(title), default: 0] += 1
        }
        for index in titles.indices where (taken[shown(titles[index])] ?? 0) > 1 {
            var number = 0
            var candidate: String
            repeat {
                number += 1
                candidate = "\(titles[index]) #\(number)"
            } while taken[shown(candidate)] != nil
            taken[shown(candidate)] = 1
            titles[index] = candidate
        }
        return zip(accounts, titles).map { account, title in
            AccountChoice(id: account.id, title: title, icon: account.icon)
        }
    }
}

public struct AccountsScreen: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: UUID
        /// The revision of the account the row shows. Restore, sent from the row of an
        /// archived account, names it, so the ledger restores the account only as it was
        /// listed.
        public var revision: Int
        public var name: String
        public var icon: String
        public var color: String
        public var balance: String
        public var currency: String
        public var isDefault: Bool
        public var isNegative: Bool
    }

    /// Why no account is listed, which decides what the screen offers in the list's place.
    public enum EmptyState: Sendable, Equatable {
        /// The ledger has no accounts at all. `offersImport` is true while it still takes its
        /// one file import, which a ledger that already holds categories does not.
        case noAccounts(offersImport: Bool)
        /// Every account is archived. Their history is still there, so the ledger is not
        /// empty and takes no import. An account can be restored or a new one added.
        case allArchived
    }

    /// The value of the listed accounts, or nil while a rate is missing.
    public var subtotal: String?
    public var rows: [Row]
    public var archived: [Row]
    /// Nil while at least one account is listed.
    public var emptyState: EmptyState?

    public init(snapshot: LedgerSnapshot, today: LedgerDay = .today()) {
        let balances = snapshot.balances(through: today)
        func row(_ account: Account) -> Row {
            let balance = balances[account.id] ?? .zero
            return Row(
                id: account.id, revision: account.revision, name: account.name, icon: account.icon, color: account.color,
                balance: AmountFormat.string(balance, currency: account.currency), currency: account.currency,
                isDefault: account.isDefault, isNegative: balance.isNegative
            )
        }
        rows = snapshot.accounts.filter { !$0.isArchived }.map(row)
        archived = snapshot.accounts.filter(\.isArchived).map(row)
        if !rows.isEmpty {
            emptyState = nil
        } else if archived.isEmpty {
            emptyState = .noAccounts(offersImport: snapshot.acceptsImport)
        } else {
            emptyState = .allArchived
        }
        let holdings = snapshot.holdings(on: today)
        subtotal = holdings.missingRates.isEmpty
            ? AmountFormat.string(holdings.total, currency: snapshot.reportingCurrency)
            : nil
    }
}

public struct TransactionsScreen: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: UUID
        /// The revision of the entry the row shows. A delete sent from the row names it, so
        /// the ledger removes the entry only as it was listed.
        public var revision: Int
        public var title: String
        /// The account the entry belongs to, or a transfer's source.
        public var subtitle: String
        public var subtitleIcon: String
        public var note: String
        /// The movement with its sign, so money in and money out read differently without
        /// color. A transfer seen across all accounts moves nothing in or out and has no sign.
        public var amount: String
        public var tone: Tone
        public var icon: String
        public var color: String
        /// Accounts draw as rounded squares and categories as circles.
        public var isAccountTile: Bool
        /// What VoiceOver reads for the row. It starts with the kind of entry.
        public var accessibilityLabel: String
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public var day: LedgerDay
        public var dayNumber: String
        public var relative: String
        public var monthYear: String
        public var net: String
        public var netTone: Tone
        public var rows: [Row]

        public var id: LedgerDay { day }
    }

    public var startingBalance: String
    public var endingBalance: String
    /// What the day totals, each rounded on its own, leave between the two cards: `+0,01 $`.
    /// The starting balance, the day totals and this add up to the ending balance as shown.
    /// Nil when they already do, and while a search leaves some of the days out.
    public var roundingRemainder: String?
    public var sections: [Section]

    public init(
        snapshot: LedgerSnapshot, period: Period, scope: ReportScope, settings: PeriodSettings,
        today: LedgerDay, query: String = ""
    ) {
        let summary = snapshot.summary(of: period, scope: scope, settings: settings)
        startingBalance = AmountFormat.string(summary.starting, currency: summary.currency)
        endingBalance = AmountFormat.string(summary.ending, currency: summary.currency)
        let groups = snapshot.dayGroups(in: period, scope: scope, settings: settings, matching: query)
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            roundingRemainder = DisplayRounding.text(
                of: summary.ending, parts: [summary.starting] + groups.map(\.net), currency: summary.currency
            )
        }
        sections = groups.map { group in
            Section(
                day: group.day, dayNumber: "\(group.day.day)",
                relative: PeriodText.relative(group.day, today: today),
                monthYear: PeriodText.monthYear(group.day).uppercased(),
                net: AmountFormat.string(group.net, currency: summary.currency), netTone: .of(group.net),
                rows: group.entries.map { TransactionsScreen.row($0, snapshot: snapshot, scope: scope) }
            )
        }
    }

    static func row(_ entry: Entry, snapshot: LedgerSnapshot, scope: ReportScope) -> Row {
        let account = snapshot.account(entry.accountID)
        // Show what moved on the account in scope, or on the entry's own account.
        var shownAccount = account
        var movement = entry.postings[0].amount
        var showsDirection = entry.kind != .transfer
        if case .account(let id) = scope, let scoped = entry.movement(on: id) {
            shownAccount = snapshot.account(id)
            movement = scoped
            showsDirection = true
        }
        // The sign comes from the movement itself, also when it is too small for two digits.
        var amount = AmountFormat.string(
            showsDirection ? movement : movement.magnitude, currency: shownAccount?.currency,
            fraction: .upToTwoKeepingSmall, showPlus: showsDirection
        )
        // A zero has no sign of its own, and an import can hold income or an expense of zero.
        // Its kind signs it, so the two do not differ by color alone.
        if movement.isZero, entry.kind == .income || entry.kind == .expense {
            amount = (entry.kind == .income ? "+" : AmountFormat.minus) + amount
        }
        var row = Row(
            id: entry.id, revision: entry.revision, title: "", subtitle: account?.name ?? "",
            subtitleIcon: account?.icon ?? "creditcard",
            note: entry.note, amount: amount, tone: .neutral, icon: "questionmark", color: "gray",
            isAccountTile: false, accessibilityLabel: ""
        )
        var spoken: [String]

        switch entry.kind {
        case .income, .expense:
            let category = entry.categoryID.flatMap(snapshot.category)
            row.title = entry.categoryID.map(snapshot.categoryLabel) ?? "Uncategorized"
            row.icon = category?.icon ?? "questionmark"
            row.color = category?.color ?? "gray"
            row.tone = entry.kind == .income ? .income : .expense
            spoken = [entry.kind == .income ? "Income" : "Expense", row.title, row.subtitle]
        case .transfer:
            let destination = entry.counterPosting.flatMap { snapshot.account($0.accountID) }
            row.title = destination?.name ?? "Transfer"
            row.icon = destination?.icon ?? "arrow.right"
            row.color = destination?.color ?? "gray"
            row.isAccountTile = true
            spoken = ["Transfer from \(row.subtitle) to \(row.title)"]
        case .adjustment:
            row.title = "Balance adjustment"
            row.icon = "arrow.triangle.2.circlepath"
            row.color = account?.color ?? "gray"
            row.isAccountTile = true
            row.tone = .of(movement)
            spoken = [row.title, row.subtitle]
        }
        spoken += [row.note, row.amount]
        row.accessibilityLabel = spoken.filter { !$0.isEmpty }.joined(separator: ", ")
        return row
    }
}

public struct CategoriesScreen: Sendable, Equatable {
    public struct Tile: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var name: String
        public var icon: String
        public var color: String
        public var total: String
        /// False when nothing was booked to the category in the period.
        public var hasTotal: Bool
        /// An archived category stays on the grid while the period holds a total for it.
        /// It takes no new entry, so its tile starts none.
        public var isArchived: Bool

        /// What VoiceOver reads for the tile. An archived category says so before its total.
        public var accessibilityLabel: String {
            isArchived ? "\(name), archived, \(total)" : "\(name), \(total)"
        }
    }

    public struct Segment: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var color: String
        /// An approximate share for drawing the ring.
        public var value: Double
    }

    public var kind: CategoryKind
    public var tiles: [Tile]
    public var segments: [Segment]
    public var expenseTotal: String
    public var incomeTotal: String

    public init(
        snapshot: LedgerSnapshot, kind: CategoryKind = .expense, period: Period, scope: ReportScope,
        settings: PeriodSettings
    ) {
        let summary = snapshot.summary(of: period, scope: scope, settings: settings)
        let totals = snapshot.categoryTotals(kind, period: period, scope: scope, settings: settings)
        self.kind = kind
        tiles = totals.map { item in
            Tile(
                id: item.category.id, name: item.category.name, icon: item.category.icon,
                color: item.category.color,
                total: AmountFormat.string(item.total, currency: summary.currency, fraction: .whole),
                hasTotal: !item.total.isZero, isArchived: item.category.isArchived
            )
        }
        segments = totals.filter { $0.total.isPositive }.map { item in
            Segment(id: item.category.id, color: item.category.color, value: item.total.approximateValue)
        }
        expenseTotal = AmountFormat.string(summary.expense, currency: summary.currency, fraction: .whole)
        incomeTotal = AmountFormat.string(summary.income, currency: summary.currency, fraction: .whole)
    }
}

public struct OverviewScreen: Sendable, Equatable {
    public struct Line: Sendable, Equatable, Identifiable {
        public var label: String
        public var value: String
        public var tone: Tone

        public var id: String { label }
    }

    public struct Bar: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var name: String
        public var icon: String
        public var color: String
        public var total: String
        /// The category's part of its kind's total, from 0 to 1.
        public var share: Double
        public var percent: String
    }

    public static let roundingLabel = "Rounding"

    /// Income, spending and the other flows, then the net change they add up to. A
    /// `Rounding` line sits before the net change when the shown flows miss it.
    public var flows: [Line]
    /// The starting balance and the ending balance, which is the starting balance plus the
    /// net change. A `Rounding` line sits between them when the shown amounts miss that.
    public var balances: [Line]
    /// Says what a `Rounding` line is. Nil when the screen has none.
    public var roundingNote: String?
    public var spending: [Bar]
    public var income: [Bar]

    public init(snapshot: LedgerSnapshot, period: Period, scope: ReportScope, settings: PeriodSettings) {
        let summary = snapshot.summary(of: period, scope: scope, settings: settings)
        func text(_ amount: Amount) -> String {
            AmountFormat.string(amount, currency: summary.currency)
        }

        var flows = [
            Line(label: "Income", value: text(summary.income), tone: .income),
            Line(label: "Spending", value: text(summary.expense), tone: .expense),
        ]
        if !summary.transfers.isZero {
            flows.append(Line(label: "Transfers", value: text(summary.transfers), tone: .neutral))
        }
        if !summary.adjustments.isZero {
            flows.append(Line(label: "Balance adjustments", value: text(summary.adjustments), tone: .neutral))
        }
        // Each line is rounded on its own. Where that leaves the lines a cent apart from the
        // total under them, the difference gets a line, so both cards add up as shown.
        func rounding(of total: Amount, parts: [Amount]) -> Line? {
            DisplayRounding.text(of: total, parts: parts, currency: summary.currency).map {
                Line(label: OverviewScreen.roundingLabel, value: $0, tone: .neutral)
            }
        }
        let flowRounding = rounding(
            of: summary.net,
            parts: [summary.income, summary.expense.negated, summary.transfers, summary.adjustments]
        )
        let balanceRounding = rounding(of: summary.ending, parts: [summary.starting, summary.net])
        if let flowRounding {
            flows.append(flowRounding)
        }
        flows.append(Line(label: "Net change", value: text(summary.net), tone: .of(summary.net)))
        self.flows = flows
        balances = [Line(label: "Starting balance", value: text(summary.starting), tone: .neutral)]
        if let balanceRounding {
            balances.append(balanceRounding)
        }
        balances.append(Line(label: "Ending balance", value: text(summary.ending), tone: .neutral))
        if flowRounding != nil || balanceRounding != nil {
            roundingNote = "Amounts are rounded to two decimals, each on its own. Rounding is what that leaves over, so the lines above it add up to the one below."
        }

        func bars(_ kind: CategoryKind, _ whole: Amount) -> [Bar] {
            guard whole.isPositive else { return [] }
            return snapshot.categoryTotals(kind, period: period, scope: scope, settings: settings)
                .filter { $0.total.isPositive }
                .sorted { $0.total > $1.total }
                .map { item in
                    // Approximate only the bar. Round the label once, from the exact amounts.
                    let ratio = item.total.divided(by: whole, scale: 4)
                    let share = min(max(ratio?.approximateValue ?? 0, 0), 1)
                    let percent = item.total.multiplied(by: Amount(100)).divided(by: whole, scale: 0) ?? .zero
                    return Bar(
                        id: item.category.id, name: item.category.name, icon: item.category.icon,
                        color: item.category.color, total: text(item.total), share: share,
                        percent: "\(percent.text)%"
                    )
                }
        }
        spending = bars(.expense, summary.expense)
        income = bars(.income, summary.income)
    }
}

/// Settings' exchange rates: the quote in effect on one day, for each foreign currency an
/// account is in and for every other currency a quote is stored for.
///
/// The list, the edit field and Save all use that same day. A quote dated later is stored and
/// not yet in effect: it does not value today's balances, so it is not what the list shows or
/// what the field starts with, and saving today's rate does not overwrite it unawares.
public struct RatesScreen: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var currency: String
        /// The quote in effect on the day, as the list shows it. Nil when none is yet.
        public var rate: String?
        /// The same quote as the edit field starts with it. Empty when there is none.
        public var fieldText: String
        /// A stored quote that takes effect after the day: `1,2 $ from 2 March 2099`.
        public var upcoming: String?
        /// False when no account is in the currency. Its quote is one an import saved for
        /// amounts the file records in it, and the list says so.
        public var hasAccount = true

        public var id: String { currency }
    }

    public var reportingCurrency: String
    /// The day the quotes are read for, and the day a saved quote takes effect.
    public var day: LedgerDay
    public var rows: [Row]

    public init(snapshot: LedgerSnapshot, day: LedgerDay) {
        reportingCurrency = snapshot.reportingCurrency
        self.day = day
        let held = Set(snapshot.accounts.map(\.currency))
        rows = snapshot.rateCurrencies.map { currency in
            let rate = snapshot.rate(for: currency, on: day)
            func text(_ value: Amount) -> String {
                AmountFormat.string(value, currency: snapshot.reportingCurrency, fraction: .exact)
            }
            return Row(
                currency: currency, rate: rate.map(text), fieldText: rate.map(RatesScreen.fieldText) ?? "",
                upcoming: snapshot.upcomingRate(for: currency, after: day).map {
                    "\(text($0.value)) from \(PeriodText.longDay($0.day, currentYear: day.year))"
                },
                hasAccount: held.contains(currency)
            )
        }
    }

    public func row(for currency: String) -> Row? {
        rows.first { $0.currency == currency }
    }

    /// A quote as an edit field starts with it: its digits with the decimal separator.
    static func fieldText(_ value: Amount) -> String {
        value.text.replacingOccurrences(of: ".", with: AmountFormat.decimalSeparator)
    }
}
