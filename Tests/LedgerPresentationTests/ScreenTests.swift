import Foundation
import LedgerCore
import Testing
@testable import LedgerPresentation

/// A small fictional ledger valued in USD: one USD account, one EUR account, and four entries.
struct Sample {
    let envelope = Account(
        id: UUID(), name: "Envelope", currency: "USD", icon: "banknote", color: "green", position: 0,
        isDefault: true
    )
    let pocket = Account(id: UUID(), name: "Pocket", currency: "EUR", icon: "wallet.bifold", color: "blue", position: 1)
    let closed = Account(
        id: UUID(), name: "Old jar", currency: "USD", icon: "bag", color: "gray", position: 2, isArchived: true
    )
    let books = LedgerCore.Category(id: UUID(), kind: .expense, name: "Books", icon: "book", color: "sky", position: 0)
    let travel = LedgerCore.Category(id: UUID(), kind: .expense, name: "Travel", icon: "airplane", color: "teal", position: 2)
    let pay = LedgerCore.Category(id: UUID(), kind: .income, name: "Pay", icon: "banknote", color: "mint", position: 3)
    let today = day("2024-03-02")
    let settings = PeriodSettings()

    var print: LedgerCore.Category {
        LedgerCore.Category(id: printID, kind: .expense, parentID: books.id, name: "Print", icon: "book", color: "sky", position: 1)
    }

    private let printID = UUID()

    var snapshot: LedgerSnapshot {
        let entries = [
            Entry(
                id: UUID(), day: day("2024-03-02"), sequence: 1, kind: .transfer,
                postings: [Posting(accountID: envelope.id, amount: amount("-10")), Posting(accountID: pocket.id, amount: amount("8"))],
                reportingAmount: .zero
            ),
            Entry(
                id: UUID(), day: day("2024-03-02"), sequence: 0, kind: .expense,
                postings: [Posting(accountID: pocket.id, amount: amount("-3"))], categoryID: printID,
                reportingAmount: amount("-4.5"), note: "Paperback"
            ),
            Entry(
                id: UUID(), day: day("2024-03-01"), sequence: 1, kind: .adjustment,
                postings: [Posting(accountID: envelope.id, amount: amount("-0.25"))],
                reportingAmount: amount("-0.25"), origin: .manual
            ),
            Entry(
                id: UUID(), day: day("2024-03-01"), sequence: 0, kind: .income,
                postings: [Posting(accountID: envelope.id, amount: amount("1250"))], categoryID: pay.id,
                reportingAmount: amount("1250")
            ),
        ]
        return LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [envelope, pocket, closed],
            categories: [books, print, travel, pay], entries: entries,
            openings: [pocket.id: amount("4"), closed.id: amount("99")],
            reportingOpening: ReportingOpening(
                id: UUID(), currency: "USD", amount: amount("5"), cutoffDay: day("2024-02-29"),
                cutoffValue: amount("5"), method: .rates
            ),
            rates: [Rate(currency: "EUR", day: day("2024-02-29"), value: amount("1.25"))]
        )
    }
}

private let thin = AmountFormat.groupSeparator
private let gap = "\u{00A0}"

@Suite struct ScreenTests {
    private let sample = Sample()

    @Test func accountsListBalancesAndTheirValue() {
        let snapshot = sample.snapshot
        let screen = AccountsScreen(snapshot: snapshot)
        #expect(screen.rows.map(\.name) == ["Envelope", "Pocket"])
        #expect(screen.rows.map(\.balance) == ["1\(thin)239,75\(gap)$", "9\(gap)€"])
        #expect(screen.rows.map(\.isDefault) == [true, false])
        #expect(screen.archived.map(\.name) == ["Old jar"])
        // 1239.75 USD plus 9 EUR at 1.25. The archived account does not count.
        #expect(screen.subtotal == "1\(thin)251\(gap)$")

        let header = HeaderModel(snapshot: snapshot, scope: .all)
        #expect(header.title == "All accounts")
        #expect(header.total == "1\(thin)251\(gap)$")
        let scoped = HeaderModel(snapshot: snapshot, scope: .account(sample.pocket.id))
        #expect(scoped.title == "Pocket")
        #expect(scoped.total == "9\(gap)€")
    }

    @Test func accountsUseTodaysPostingsAndRatesWhileReportsKeepTheirPeriod() {
        let today = sample.today
        let tomorrow = today.adding(days: 1)
        let account = sample.pocket
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [account], categories: [sample.pay],
            entries: [tomorrow, today].map { day in
                Entry(
                    id: UUID(), day: day, sequence: 0, kind: .income,
                    postings: [Posting(accountID: account.id, amount: Amount(90))], categoryID: sample.pay.id,
                    reportingAmount: Amount(180)
                )
            },
            rates: [Rate(currency: "EUR", day: today, value: Amount(2)),
                    Rate(currency: "EUR", day: tomorrow, value: Amount(3))]
        )
        let screen = AccountsScreen(snapshot: snapshot, today: today)
        #expect(screen.rows.first?.balance == "90\(gap)€")
        #expect(screen.subtotal == "180\(gap)$")
        #expect(HeaderModel(snapshot: snapshot, scope: .all, today: today).total == screen.subtotal)
        #expect(HeaderModel(snapshot: snapshot, scope: .account(account.id), today: today).total == screen.rows.first?.balance)
        #expect(BalanceForm(accountID: account.id, day: today, snapshot: snapshot).target == Amount(90))
        #expect(AccountsScreen(snapshot: snapshot, today: tomorrow).subtotal == "540\(gap)$")
        #expect(snapshot.summary(of: .allTime, scope: .account(account.id), settings: sample.settings).ending == Amount(180))
    }

    /// A balance and a rate with 19 fraction digits each are valued exactly, and the header
    /// still adds the other accounts to that value.
    @Test func headerTotalsALongValuation() {
        let long = amount("1.0000000000000000001")
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [sample.envelope, sample.pocket],
            openings: [sample.envelope.id: amount("10"), sample.pocket.id: long],
            rates: [Rate(currency: "EUR", day: day("2024-02-29"), value: long)]
        )
        #expect(snapshot.holdings().total.text == "11.00000000000000000020000000000000000001")
        #expect(HeaderModel(snapshot: snapshot, scope: .all).total == "11\(gap)$")
        #expect(AccountsScreen(snapshot: snapshot).subtotal == "11\(gap)$")
        #expect(AccountsScreen(snapshot: snapshot).rows.map(\.balance) == ["10\(gap)$", "1\(gap)€"])
    }

    @Test func missingRateReplacesTheTotal() {
        let base = sample.snapshot
        let snapshot = LedgerSnapshot(
            ledgerID: base.ledgerID, reportingCurrency: "USD", accounts: base.accounts,
            categories: base.categories, entries: base.entries, openings: base.openings
        )
        #expect(AccountsScreen(snapshot: snapshot).subtotal == nil)
        let header = HeaderModel(snapshot: snapshot, scope: .all)
        #expect(header.missingRates == ["EUR"])
        #expect(header.total == "Rate needed: EUR")
    }

    /// An import dates its rates on the balance day, which a scheduled row puts in the
    /// future. That quote was used for today's total, as if it were already in effect.
    @Test func quoteDatedLaterLeavesTodaysTotalWithoutARate() {
        let today = sample.today
        let later = today.adding(days: 30)
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [sample.envelope, sample.pocket],
            openings: [sample.envelope.id: amount("5"), sample.pocket.id: amount("10")],
            rates: [Rate(currency: "EUR", day: later, value: amount("1.2"))]
        )
        let header = HeaderModel(snapshot: snapshot, scope: .all, today: today)
        #expect(header.missingRates == ["EUR"])
        #expect(header.total == "Rate needed: EUR")
        #expect(AccountsScreen(snapshot: snapshot, today: today).subtotal == nil)
        #expect(AccountsScreen(snapshot: snapshot, today: today).rows.map(\.balance) == ["5\(gap)$", "10\(gap)€"])
        // One account in its own currency needs no rate.
        #expect(HeaderModel(snapshot: snapshot, scope: .account(sample.pocket.id), today: today).total == "10\(gap)€")
        // From its day on, the quote counts.
        #expect(HeaderModel(snapshot: snapshot, scope: .all, today: later.adding(days: -1)).total == "Rate needed: EUR")
        #expect(HeaderModel(snapshot: snapshot, scope: .all, today: later).total == "17\(gap)$")
        #expect(AccountsScreen(snapshot: snapshot, today: later).subtotal == "17\(gap)$")
    }

    /// Settings listed and prefilled the newest quote of all, and Save wrote one for today.
    /// With a quote dated later, the list went on showing that one whatever was saved.
    @Test func ratesShowTheQuoteInEffectOnTheDayTheyAreSavedFor() {
        let today = sample.today
        let kroner = Account(id: UUID(), name: "Tin", currency: "SEK", icon: "bag", color: "red", position: 3)
        func screen(_ rates: [Rate], day: LedgerDay = today) -> RatesScreen {
            RatesScreen(
                snapshot: LedgerSnapshot(
                    ledgerID: UUID(), reportingCurrency: "USD",
                    accounts: [sample.envelope, sample.pocket, sample.closed, kroner], rates: rates
                ),
                day: day
            )
        }
        let later = Rate(currency: "EUR", day: day("2099-03-02"), value: amount("1.2"))
        let waiting = screen([later])
        #expect(waiting.reportingCurrency == "USD")
        #expect(waiting.day == today)
        #expect(waiting.rows.map(\.currency) == ["EUR", "SEK"])
        #expect(waiting.rows[0] == RatesScreen.Row(
            currency: "EUR", rate: nil, fieldText: "", upcoming: "1,2\(gap)$ from 2 March 2099"
        ))
        #expect(waiting.rows[1] == RatesScreen.Row(currency: "SEK", rate: nil, fieldText: "", upcoming: nil))

        // A rate saved for today is the one shown and offered, and the later one is still named.
        let saved = screen([Rate(currency: "EUR", day: today, value: amount("1.25")), later])
        #expect(saved.row(for: "EUR") == RatesScreen.Row(
            currency: "EUR", rate: "1,25\(gap)$", fieldText: "1,25", upcoming: "1,2\(gap)$ from 2 March 2099"
        ))

        // An earlier quote stays in effect until the next one, and on that day the list moves on.
        let earlier = Rate(currency: "EUR", day: day("2024-02-29"), value: amount("1.1875"))
        let nextWeek = Rate(currency: "EUR", day: today.adding(days: 7), value: amount("1.3"))
        #expect(screen([earlier, nextWeek]).row(for: "EUR") == RatesScreen.Row(
            currency: "EUR", rate: "1,1875\(gap)$", fieldText: "1,1875", upcoming: "1,3\(gap)$ from 9 March"
        ))
        #expect(screen([earlier, nextWeek], day: nextWeek.day).row(for: "EUR") == RatesScreen.Row(
            currency: "EUR", rate: "1,3\(gap)$", fieldText: "1,3", upcoming: nil
        ))
        #expect(screen([earlier]).row(for: "USD") == nil)
    }

    /// An import into a dollar ledger with one GBP account valued an expense that the file
    /// records in euros, so it asked for a GBP rate and a EUR rate and saved both. Settings
    /// listed the currencies of the accounts, and the euro rate was on no screen.
    @Test func ratesListEveryStoredQuote() {
        let pounds = Account(id: UUID(), name: "Tin", currency: "GBP", icon: "bag", color: "red", position: 0)
        let dollars = Account(id: UUID(), name: "Jar", currency: "USD", icon: "bag", color: "blue", position: 1)
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [pounds, dollars],
            rates: [
                Rate(currency: "CHF", day: sample.today.adding(days: 7), value: amount("1.1")),
                Rate(currency: "EUR", day: day("2024-03-01"), value: amount("1.25")),
                Rate(currency: "GBP", day: day("2024-03-01"), value: amount("1.5")),
            ]
        )
        #expect(snapshot.foreignCurrencies == ["GBP"])
        #expect(snapshot.rateCurrencies == ["GBP", "CHF", "EUR"])
        let screen = RatesScreen(snapshot: snapshot, day: sample.today)
        #expect(screen.rows == [
            RatesScreen.Row(currency: "GBP", rate: "1,5\(gap)$", fieldText: "1,5", upcoming: nil),
            // A quote that waits for its day is listed like one in effect.
            RatesScreen.Row(
                currency: "CHF", rate: nil, fieldText: "", upcoming: "1,1\(gap)$ from 9 March", hasAccount: false
            ),
            RatesScreen.Row(currency: "EUR", rate: "1,25\(gap)$", fieldText: "1,25", upcoming: nil, hasAccount: false),
        ])
        // The form opens on the stored quote and names it, as for an account's currency.
        let form = RateForm(currency: "EUR", day: sample.today, snapshot: snapshot)
        #expect(form.text == "1,25")
        #expect(form.takesQuote(in: snapshot))

        // The reporting currency has no quote, and a ledger without either has no rows.
        let plain = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD", accounts: [dollars])
        #expect(plain.rateCurrencies.isEmpty)
        #expect(RatesScreen(snapshot: plain, day: sample.today).rows.isEmpty)
    }

    /// Archiving the last account brought back the first-run screen, import button included,
    /// for a ledger that refuses an import.
    @Test func accountsTellAnArchivedOnlyLedgerFromAnEmptyOne() {
        func screen(accounts: [Account] = [], categories: [LedgerCore.Category] = []) -> AccountsScreen {
            AccountsScreen(
                snapshot: LedgerSnapshot(
                    ledgerID: UUID(), reportingCurrency: "USD", accounts: accounts, categories: categories
                ),
                today: sample.today
            )
        }
        #expect(screen().emptyState == .noAccounts(offersImport: true))
        // A ledger with a category and no account takes no import, so none is offered.
        #expect(screen(categories: [sample.books]).emptyState == .noAccounts(offersImport: false))
        let archivedOnly = screen(accounts: [sample.closed])
        #expect(archivedOnly.emptyState == .allArchived)
        #expect(archivedOnly.rows.isEmpty)
        #expect(archivedOnly.archived.map(\.name) == ["Old jar"])
        #expect(screen(accounts: [sample.envelope, sample.closed]).emptyState == nil)
        #expect(AccountsScreen(snapshot: sample.snapshot).emptyState == nil)
    }

    /// Two incomes of 1 EUR at 1,004 USD on consecutive days. The second day starts at 1,004
    /// and ends at 2,008, shown as 1 and 2,01 around a change of 1 with nothing between.
    @Test func periodBalancesNameWhatRoundingLeavesOver() {
        let (first, second) = (day("2024-03-01"), day("2024-03-02"))
        func income(_ day: LedgerDay, _ sequence: Int = 0) -> Entry {
            Entry(
                id: UUID(), day: day, sequence: sequence, kind: .income,
                postings: [Posting(accountID: sample.pocket.id, amount: Amount(1))], categoryID: sample.pay.id,
                reportingAmount: amount("1.004")
            )
        }
        func ledger(_ entries: [Entry]) -> LedgerSnapshot {
            LedgerSnapshot(
                ledgerID: UUID(), reportingCurrency: "USD", accounts: [sample.pocket], categories: [sample.pay, sample.books],
                entries: entries, rates: [Rate(currency: "EUR", day: first, value: amount("1.004"))]
            )
        }
        let snapshot = ledger([income(second), income(first)])
        func overview(_ snapshot: LedgerSnapshot, _ period: Period, _ scope: ReportScope = .all) -> OverviewScreen {
            OverviewScreen(snapshot: snapshot, period: period, scope: scope, settings: sample.settings)
        }
        func lines(_ lines: [OverviewScreen.Line]) -> [String] {
            lines.map { "\($0.label) \($0.value)" }
        }

        let day = overview(snapshot, .day(second))
        #expect(lines(day.flows) == ["Income 1\(gap)$", "Spending 0\(gap)$", "Net change 1\(gap)$"])
        #expect(lines(day.balances) == ["Starting balance 1\(gap)$", "Rounding +0,01\(gap)$", "Ending balance 2,01\(gap)$"])
        #expect(day.balances[1].tone == .neutral)
        #expect(day.roundingNote != nil)

        // Over both days the income itself is 2,008, and every line agrees.
        let both = overview(snapshot, .allTime)
        #expect(lines(both.flows) == ["Income 2,01\(gap)$", "Spending 0\(gap)$", "Net change 2,01\(gap)$"])
        #expect(lines(both.balances) == ["Starting balance 0\(gap)$", "Ending balance 2,01\(gap)$"])
        #expect(both.roundingNote == nil)
        // In the account's own currency there is nothing to round.
        #expect(overview(snapshot, .day(second), .account(sample.pocket.id)).roundingNote == nil)
        #expect(lines(overview(snapshot, .day(second), .account(sample.pocket.id)).balances)
            == ["Starting balance 1\(gap)€", "Ending balance 2\(gap)€"])

        // The flows can miss their own total the same way: income of 1,004 and a correction
        // of 1,004 make a change of 2,008.
        let correction = Entry(
            id: UUID(), day: second, sequence: 1, kind: .adjustment,
            postings: [Posting(accountID: sample.pocket.id, amount: Amount(1))], reportingAmount: amount("1.004"),
            origin: .manual
        )
        let mixed = overview(ledger([correction, income(second)]), .day(second))
        #expect(lines(mixed.flows) == [
            "Income 1\(gap)$", "Spending 0\(gap)$", "Balance adjustments 1\(gap)$", "Rounding +0,01\(gap)$",
            "Net change 2,01\(gap)$",
        ])
        #expect(lines(mixed.balances) == ["Starting balance 0\(gap)$", "Ending balance 2,01\(gap)$"])
        #expect(mixed.roundingNote != nil)

        // Spending it again leaves the cent on the other side.
        let expense = Entry(
            id: UUID(), day: second.adding(days: 1), sequence: 0, kind: .expense,
            postings: [Posting(accountID: sample.pocket.id, amount: Amount(-1))], categoryID: sample.books.id,
            reportingAmount: amount("-1.004")
        )
        let spent = overview(ledger([expense, income(second), income(first)]), .day(expense.day))
        #expect(lines(spent.flows) == ["Income 0\(gap)$", "Spending 1\(gap)$", "Net change \(AmountFormat.minus)1\(gap)$"])
        #expect(lines(spent.balances) == [
            "Starting balance 2,01\(gap)$", "Rounding \(AmountFormat.minus)0,01\(gap)$", "Ending balance 1\(gap)$",
        ])

        // The Transactions cards sit above day totals that are rounded one by one.
        func transactions(_ period: Period, _ scope: ReportScope = .all, query: String = "") -> TransactionsScreen {
            TransactionsScreen(
                snapshot: snapshot, period: period, scope: scope, settings: sample.settings, today: second,
                query: query
            )
        }
        let list = transactions(.day(second))
        #expect(list.startingBalance == "1\(gap)$")
        #expect(list.endingBalance == "2,01\(gap)$")
        #expect(list.sections.map(\.net) == ["1\(gap)$"])
        #expect(list.roundingRemainder == "+0,01\(gap)$")
        #expect(transactions(.allTime).sections.map(\.net) == ["1\(gap)$", "1\(gap)$"])
        #expect(transactions(.allTime).roundingRemainder == "+0,01\(gap)$")
        // A search lists some of the days, so its totals are not meant to add up.
        #expect(transactions(.allTime, query: "Pay").roundingRemainder == nil)
        #expect(transactions(.allTime, query: "  ").roundingRemainder == "+0,01\(gap)$")
        #expect(transactions(.allTime, .account(sample.pocket.id)).roundingRemainder == nil)
        #expect(TransactionsScreen(
            snapshot: sample.snapshot, period: .month(year: 2024, month: 3), scope: .all,
            settings: sample.settings, today: sample.today, query: ""
        ).roundingRemainder == nil)
    }

    @Test func transactionsGroupByDayWithCards() {
        let screen = TransactionsScreen(
            snapshot: sample.snapshot, period: .month(year: 2024, month: 3), scope: .all,
            settings: sample.settings, today: sample.today
        )
        #expect(screen.startingBalance == "5\(gap)$")
        #expect(screen.endingBalance == "1\(thin)250,25\(gap)$")
        #expect(screen.sections.map(\.dayNumber) == ["2", "1"])
        #expect(screen.sections.map(\.relative) == ["TODAY", "YESTERDAY"])
        #expect(screen.sections[0].monthYear == "MARCH 2024")
        #expect(screen.sections[0].net == "\(AmountFormat.minus)4,50\(gap)$")
        #expect(screen.sections[0].netTone == .expense)
        #expect(screen.sections[1].net == "1\(thin)249,75\(gap)$")

        let transfer = screen.sections[0].rows[0]
        #expect(transfer.title == "Pocket")
        #expect(transfer.subtitle == "Envelope")
        #expect(transfer.amount == "10\(gap)$")
        #expect(transfer.tone == .neutral)
        #expect(transfer.isAccountTile)
        #expect(transfer.accessibilityLabel == "Transfer from Envelope to Pocket, 10\(gap)$")

        let expense = screen.sections[0].rows[1]
        #expect(expense.title == "Books (Print)")
        #expect(expense.subtitle == "Pocket")
        #expect(expense.amount == "\(AmountFormat.minus)3\(gap)€")
        #expect(expense.note == "Paperback")
        #expect(expense.tone == .expense)
        #expect(!expense.isAccountTile)
        #expect(expense.accessibilityLabel == "Expense, Books (Print), Pocket, Paperback, \(AmountFormat.minus)3\(gap)€")

        let adjustment = screen.sections[1].rows[0]
        #expect(adjustment.title == "Balance adjustment")
        #expect(adjustment.amount == "\(AmountFormat.minus)0,25\(gap)$")
        #expect(adjustment.tone == .expense)
        #expect(adjustment.accessibilityLabel == "Balance adjustment, Envelope, \(AmountFormat.minus)0,25\(gap)$")
        let income = screen.sections[1].rows[1]
        #expect(income.tone == .income)
        #expect(income.amount == "+1\(thin)250\(gap)$")
        #expect(income.accessibilityLabel == "Income, Pay, Envelope, +1\(thin)250\(gap)$")
    }

    /// Income and an expense can share a category name, an account, and an amount. The sign
    /// and the spoken kind still tell them apart, with no help from color.
    @Test func incomeAndExpenseRowsDifferWithoutColor() {
        let account = sample.envelope
        let spent = LedgerCore.Category(id: UUID(), kind: .expense, name: "Refunds", icon: "cart", color: "sky", position: 0)
        let earned = LedgerCore.Category(id: UUID(), kind: .income, name: "Refunds", icon: "cart", color: "sky", position: 1)
        func entry(_ kind: EntryKind, _ category: LedgerCore.Category, _ text: String, _ sequence: Int) -> Entry {
            Entry(
                id: UUID(), day: sample.today, sequence: sequence, kind: kind,
                postings: [Posting(accountID: account.id, amount: amount(text))], categoryID: category.id,
                reportingAmount: amount(text)
            )
        }
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [account], categories: [spent, earned],
            entries: [entry(.income, earned, "20", 1), entry(.expense, spent, "-20", 0)]
        )
        let rows = TransactionsScreen(
            snapshot: snapshot, period: .allTime, scope: .all, settings: sample.settings, today: sample.today
        ).sections[0].rows
        #expect(rows.map(\.title) == ["Refunds", "Refunds"])
        #expect(rows.map(\.amount) == ["+20\(gap)$", "\(AmountFormat.minus)20\(gap)$"])
        #expect(rows.map(\.accessibilityLabel) == [
            "Income, Refunds, Envelope, +20\(gap)$", "Expense, Refunds, Envelope, \(AmountFormat.minus)20\(gap)$",
        ])
    }

    /// An expense and an income of 0,0005 both rounded to `0 ₿`, with only color between them.
    @Test func tinyMovementsKeepTheirDirection() {
        let coins = Account(id: UUID(), name: "Coins", currency: "BTC", icon: "bag", color: "amber", position: 0)
        let fees = LedgerCore.Category(id: UUID(), kind: .expense, name: "Fees", icon: "cart", color: "sky", position: 0)
        let mined = LedgerCore.Category(id: UUID(), kind: .income, name: "Mined", icon: "cart", color: "mint", position: 1)
        func entry(_ kind: EntryKind, _ category: LedgerCore.Category, _ text: String, _ sequence: Int) -> Entry {
            Entry(
                id: UUID(), day: sample.today, sequence: sequence, kind: kind,
                postings: [Posting(accountID: coins.id, amount: amount(text))], categoryID: category.id,
                reportingAmount: amount(text)
            )
        }
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "BTC", accounts: [coins], categories: [fees, mined],
            entries: [entry(.income, mined, "0.0005", 1), entry(.expense, fees, "-0.0005", 0)]
        )
        let section = TransactionsScreen(
            snapshot: snapshot, period: .allTime, scope: .all, settings: sample.settings, today: sample.today
        ).sections[0]
        #expect(section.rows.map(\.amount) == ["+0,0005\(gap)₿", "\(AmountFormat.minus)0,0005\(gap)₿"])
        #expect(section.rows[1].accessibilityLabel == "Expense, Fees, Coins, \(AmountFormat.minus)0,0005\(gap)₿")
        // The day's net is a total and rounds as before.
        #expect(section.net == "0\(gap)₿")
    }

    /// The CSV grammar takes an amount of zero. A zero has no sign, so income and an expense
    /// of nothing both read `0 $`, with only color between them.
    @Test func zeroIncomeAndExpenseKeepTheirDirection() {
        let account = sample.envelope
        func entry(_ kind: EntryKind, _ category: LedgerCore.Category, _ sequence: Int) -> Entry {
            Entry(
                id: UUID(), day: sample.today, sequence: sequence, kind: kind,
                postings: [Posting(accountID: account.id, amount: .zero)], categoryID: category.id,
                reportingAmount: .zero
            )
        }
        let transfer = Entry(
            id: UUID(), day: sample.today, sequence: 0, kind: .transfer,
            postings: [Posting(accountID: account.id, amount: amount("-2")), Posting(accountID: sample.pocket.id, amount: .zero)],
            reportingAmount: .zero
        )
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [account, sample.pocket],
            categories: [sample.books, sample.pay],
            entries: [entry(.income, sample.pay, 2), entry(.expense, sample.books, 1), transfer]
        )
        func rows(_ scope: ReportScope) -> [TransactionsScreen.Row] {
            TransactionsScreen(
                snapshot: snapshot, period: .allTime, scope: scope, settings: sample.settings, today: sample.today
            ).sections[0].rows
        }
        let zeros = ["+0\(gap)$", "\(AmountFormat.minus)0\(gap)$"]
        #expect(rows(.all).map(\.amount) == zeros + ["2\(gap)$"])
        #expect(rows(.all).prefix(2).map(\.accessibilityLabel) == [
            "Income, Pay, Envelope, +0\(gap)$", "Expense, Books, Envelope, \(AmountFormat.minus)0\(gap)$",
        ])
        #expect(rows(.account(account.id)).map(\.amount) == zeros + ["\(AmountFormat.minus)2\(gap)$"])
        // A transfer names its two accounts, so the side that received nothing stays a plain zero.
        #expect(rows(.account(sample.pocket.id)).map(\.amount) == ["0\(gap)€"])
        // A total of nothing is not a movement and takes no sign.
        #expect(TransactionsScreen(
            snapshot: snapshot, period: .allTime, scope: .all, settings: sample.settings, today: sample.today
        ).sections[0].net == "0\(gap)$")
    }

    /// An import takes two accounts of one name in two currencies. The scope menu then showed
    /// two identical items, and so did the account menu of the entry form.
    @Test func sameNamedAccountsAreToldApartInMenus() {
        func account(_ name: String, _ currency: String, _ position: Int, archived: Bool = false) -> Account {
            Account(
                id: UUID(), name: name, currency: currency, icon: "bag", color: "green", position: position,
                isArchived: archived
            )
        }
        let accounts = [
            account("Cash", "USD", 0), account("Card", "USD", 1), account("Cash", "EUR", 2),
            account("Card", "EUR", 3, archived: true), account(" Jar", "USD", 4), account("Jar ", "JPY", 5),
        ]
        let snapshot = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD", accounts: accounts)
        let choices = AccountChoice.active(in: snapshot)
        // The archived Card is not offered, so the active one needs no code.
        #expect(choices.map(\.title) == ["Cash (USD)", "Card", "Cash (EUR)", " Jar (USD)", "Jar  (JPY)"])
        #expect(choices.map(\.id) == accounts.filter { !$0.isArchived }.map(\.id))
        #expect(choices.map(\.icon) == Array(repeating: "bag", count: 5))
        // Every name on its own stays as it is.
        #expect(AccountChoice.active(in: sample.snapshot).map(\.title) == ["Envelope", "Pocket"])
    }

    /// Two accounts can be created or renamed into one name and one currency. Both then read
    /// `Cash (USD)` in the menus, and nothing showed which of them an entry would go to.
    @Test func accountsOfOneNameAndCurrencyAreNumberedInMenus() {
        func account(_ name: String, _ currency: String, _ position: Int, archived: Bool = false) -> Account {
            Account(
                id: UUID(), name: name, currency: currency, icon: "bag", color: "green", position: position,
                isArchived: archived
            )
        }
        let accounts = [
            account("Cash", "USD", 0), account("Card", "USD", 1), account("Cash", "EUR", 2),
            account("Cash", "USD", 3), account("Cash", "USD", 4, archived: true), account(" Cash ", "USD", 5),
            account("Jar", "JPY", 6), account("Jar", "JPY", 7),
        ]
        let snapshot = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD", accounts: accounts)
        let choices = AccountChoice.active(in: snapshot)
        // Numbered in the order of the account list, among the active accounts that read the
        // same. The euro account has a title of its own already.
        #expect(choices.map(\.title) == [
            "Cash (USD) #1", "Card", "Cash (EUR)", "Cash (USD) #2", " Cash  (USD) #3", "Jar (JPY) #1", "Jar (JPY) #2",
        ])
        #expect(Set(choices.map(\.title)).count == choices.count)
        #expect(choices.map(\.id) == accounts.filter { !$0.isArchived }.map(\.id))
        // The stored names are as they were.
        #expect(snapshot.accounts.map(\.name) == ["Cash", "Card", "Cash", "Cash", "Cash", " Cash ", "Jar", "Jar"])

        // Where a screen shows the choice that was made, it reads as the menu item did.
        #expect(AccountChoice.title(of: accounts[3].id, in: snapshot) == "Cash (USD) #2")
        #expect(HeaderModel(snapshot: snapshot, scope: .account(accounts[3].id)).title == "Cash (USD) #2")
        #expect(HeaderModel(snapshot: snapshot, scope: .account(accounts[1].id)).title == "Card")
        // An archived account is in no menu and keeps its name.
        #expect(AccountChoice.title(of: accounts[4].id, in: snapshot) == "Cash")
        #expect(HeaderModel(snapshot: snapshot, scope: .account(accounts[4].id)).title == "Cash")
        #expect(AccountChoice.title(of: UUID(), in: snapshot) == nil)
    }

    /// An account can be named like a title the menus make for two others. The three then
    /// read the same again, unless the titles are checked once more as a whole.
    @Test func accountNamedLikeAMenuTitleIsStillToldApart() {
        func account(_ name: String, _ currency: String, _ position: Int) -> Account {
            Account(id: UUID(), name: name, currency: currency, icon: "bag", color: "green", position: position)
        }
        let accounts = [
            account("Cash", "USD", 0), account("Cash", "USD", 1), account("Cash (USD) #1", "USD", 2),
            account("Card", "USD", 3), account("Card", "EUR", 4), account("Card (EUR)", "USD", 5),
            account("Jar", "JPY", 6),
        ]
        let titles = AccountChoice.choices(accounts).map(\.title)
        #expect(titles == [
            "Cash (USD) #1 #1", "Cash (USD) #2", "Cash (USD) #1 #2",
            "Card (USD)", "Card (EUR) #1", "Card (EUR) #2", "Jar",
        ])
        #expect(Set(titles).count == titles.count)
    }

    /// The scope menu lists every account together as `All accounts`, above the accounts.
    /// An account of that name made a second item that read the same, and the header showed
    /// one title for both scopes.
    @Test func accountNamedLikeEveryAccountTogetherIsToldApart() {
        func account(_ name: String, _ currency: String, _ position: Int, archived: Bool = false) -> Account {
            Account(
                id: UUID(), name: name, currency: currency, icon: "bag", color: "green", position: position,
                isArchived: archived
            )
        }
        #expect(AccountChoice.allAccountsTitle == "All accounts")
        let accounts = [account("All accounts", "USD", 0), account("Card", "USD", 1)]
        let snapshot = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD", accounts: accounts)
        #expect(AccountChoice.active(in: snapshot).map(\.title) == ["All accounts (USD)", "Card"])
        #expect(HeaderModel(snapshot: snapshot, scope: .all).title == "All accounts")
        #expect(HeaderModel(snapshot: snapshot, scope: .account(accounts[0].id)).title == "All accounts (USD)")
        // The stored name is the user's, and the Accounts list shows it as it is.
        #expect(snapshot.accounts.map(\.name) == ["All accounts", "Card"])
        #expect(AccountsScreen(snapshot: snapshot).rows.map(\.name) == ["All accounts", "Card"])

        // Padded, twice in one currency, in another one and archived: none reads like the
        // aggregate, in a menu or in the header.
        let several = [
            account(" All accounts ", "USD", 0), account("All accounts", "USD", 1), account("All accounts", "EUR", 2),
            account("All accounts", "JPY", 3, archived: true), account("all accounts", "USD", 4),
        ]
        let crowded = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD", accounts: several)
        let titles = AccountChoice.active(in: crowded).map(\.title)
        #expect(titles == [
            " All accounts  (USD) #1", "All accounts (USD) #2", "All accounts (EUR)", "all accounts",
        ])
        #expect(Set(titles).count == titles.count)
        #expect(AccountChoice.title(of: several[3].id, in: crowded) == "All accounts (JPY)")
        #expect(HeaderModel(snapshot: crowded, scope: .account(several[3].id)).title == "All accounts (JPY)")
        for account in several {
            #expect(AccountChoice.title(of: account.id, in: crowded) != AccountChoice.allAccountsTitle)
        }
    }

    /// An archived category stays on the grid while the period holds spending under it. Its
    /// tile read like any other one, and a tap on it did nothing.
    @Test func archivedCategoryTileSaysThatItIsArchived() {
        var shelved = sample.books
        shelved.isArchived = true
        var idle = sample.pay
        idle.kind = .expense
        idle.isArchived = true
        let expense = Entry(
            id: UUID(), day: sample.today, sequence: 0, kind: .expense,
            postings: [Posting(accountID: sample.envelope.id, amount: amount("-5"))], categoryID: shelved.id,
            reportingAmount: amount("-5")
        )
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [sample.envelope],
            categories: [shelved, sample.travel, idle], entries: [expense]
        )
        let screen = CategoriesScreen(snapshot: snapshot, period: .allTime, scope: .all, settings: sample.settings)
        // The archived category with a total is kept for it, and one without is left out.
        #expect(screen.tiles.map(\.name) == ["Books", "Travel"])
        #expect(screen.tiles.map(\.isArchived) == [true, false])
        #expect(screen.tiles.map(\.hasTotal) == [true, false])
        #expect(screen.tiles.map(\.accessibilityLabel) == ["Books, archived, 5\(gap)$", "Travel, 0\(gap)$"])
    }

    /// The rate form opens on the quote in effect on its day, and Save sends that quote
    /// along with the new rate, so the ledger can tell a rate entered over a stale one.
    @Test func rateFormNamesTheQuoteItStartedFrom() throws {
        let today = sample.today
        let ledgerID = UUID()
        func snapshot(_ rates: [Rate]) -> LedgerSnapshot {
            LedgerSnapshot(
                ledgerID: ledgerID, reportingCurrency: "USD", accounts: [sample.envelope, sample.pocket], rates: rates
            )
        }
        func sent(_ form: RateForm) throws -> (currency: String, day: LedgerDay, value: String, replacing: ReplacedQuote) {
            guard case .setRate(let currency, let day, let value, let replacing)? = form.command else {
                throw CancellationError()
            }
            return (currency, day, value.text, replacing)
        }
        let earlier = Rate(currency: "EUR", day: day("2024-02-29"), value: amount("1.1875"))
        let later = Rate(currency: "EUR", day: day("2099-03-02"), value: amount("1.2"))
        var form = RateForm(currency: "EUR", day: today, snapshot: snapshot([earlier, later]))
        #expect(form.text == "1,1875")
        #expect(form.seen == earlier)

        // Saved as it opened, the field repeats the quote, and says which one it repeats.
        var command = try sent(form)
        #expect(command.currency == "EUR")
        #expect(command.day == today)
        #expect(command.value == "1.1875")
        #expect(command.replacing == .quote(earlier, in: "USD"))
        form.text = "1,3"
        command = try sent(form)
        #expect(command.value == "1.3")
        #expect(command.replacing == .quote(earlier, in: "USD"))
        form.text = "about 1,3"
        #expect(form.command == nil)

        // After a refusal the field shows the quote another writer saved and starts from it.
        let newer = Rate(currency: "EUR", day: today, value: amount("2"))
        form.reload(from: snapshot([earlier, newer, later]))
        #expect(form.text == "2")
        #expect(form.seen == newer)
        #expect(try sent(form).replacing == .quote(newer, in: "USD"))

        // With no quote in effect the field is empty, and the first rate says that it saw none.
        var first = RateForm(currency: "EUR", day: today, snapshot: snapshot([later]))
        #expect(first.text == "")
        #expect(first.seen == nil)
        #expect(first.command == nil)
        first.text = "1,25"
        #expect(try sent(first).replacing == .quote(nil, in: "USD"))

        // The number in the field is dollars for a euro, and Save says so. With no quote
        // under either currency, nothing else would tell 1,25 $ from 1,25 ¥.
        #expect(first.reportingCurrency == "USD")
        let yen = LedgerSnapshot(ledgerID: ledgerID, reportingCurrency: "JPY", accounts: [sample.envelope, sample.pocket])
        #expect(try sent(first).replacing == .quote(nil, in: "USD"))
        // After a refusal the form starts again under the currency the ledger has by now.
        first.reload(from: yen)
        #expect(first.reportingCurrency == "JPY")
        first.text = "160"
        #expect(try sent(first).replacing == .quote(nil, in: "JPY"))
    }

    /// A euro rate form opens under dollars with 1,10 typed. Another writer makes the yen
    /// the default currency and saves a euro rate of 150. The Save here is refused, and the
    /// form then kept the 150 as the quote it had seen while its field was emptied: 120 typed
    /// into it replaced the 150 with no second refusal.
    @Test func rateFormShowsTheQuoteHeldInANewDefaultCurrency() throws {
        let today = sample.today
        let ledgerID = UUID()
        func snapshot(_ currency: String, _ rates: [Rate] = []) -> LedgerSnapshot {
            LedgerSnapshot(
                ledgerID: ledgerID, reportingCurrency: currency, accounts: [sample.envelope, sample.pocket], rates: rates
            )
        }
        func replaced(_ form: RateForm) throws -> ReplacedQuote {
            guard case .setRate(_, _, _, let replacing)? = form.command else { throw CancellationError() }
            return replacing
        }
        let theirs = Rate(currency: "EUR", day: today, value: amount("150"))

        var form = RateForm(currency: "EUR", day: today, snapshot: snapshot("USD"))
        form.text = "1,10"
        let message = form.reloadAfterCurrencyChange(from: snapshot("JPY", [theirs]))
        // The quote that the next Save names is the one in the field.
        #expect(form.reportingCurrency == "JPY")
        #expect(form.seen == theirs)
        #expect(form.text == "150")
        #expect(try replaced(form) == .quote(theirs, in: "JPY"))
        #expect(message == "The default currency was changed to JPY somewhere else while this rate was open, so nothing was saved. The field now shows the rate the ledger holds in JPY. Check it before you change it.")

        // With no quote in the new currency the field is empty, and the first rate there
        // says that it saw none. The dollars that were typed are not carried over as yen.
        var first = RateForm(currency: "EUR", day: today, snapshot: snapshot("USD"))
        first.text = "1,10"
        #expect(first.reloadAfterCurrencyChange(from: snapshot("JPY")) == "The default currency was changed to JPY somewhere else while this rate was open, so nothing was saved. Enter the rate in JPY.")
        #expect(first.text == "")
        #expect(first.command == nil)
        first.text = "160"
        #expect(try replaced(first) == .quote(nil, in: "JPY"))

        // When the file could not be read after the refusal, the form knows no new currency
        // and claims none. It starts again from the quote it opened on.
        let opened = Rate(currency: "EUR", day: today, value: amount("1.2"))
        var unread = RateForm(currency: "EUR", day: today, snapshot: snapshot("USD", [opened]))
        unread.text = "1,10"
        #expect(unread.reloadAfterCurrencyChange(from: snapshot("USD", [opened])) == LedgerError.currencyChanged.errorDescription)
        #expect(unread.text == "1,2")
        #expect(try replaced(unread) == .quote(opened, in: "USD"))
    }

    /// A euro rate form opens under dollars, and another writer makes the euro the default
    /// currency. The refusal filled the form in again as euros per euro, and each Save after
    /// that was refused with `EUR is not a currency code`.
    @Test func rateFormTakesNoQuoteOnceItsCurrencyIsTheDefault() {
        let ledgerID = UUID()
        func snapshot(_ currency: String) -> LedgerSnapshot {
            LedgerSnapshot(ledgerID: ledgerID, reportingCurrency: currency, accounts: [sample.envelope, sample.pocket])
        }
        var form = RateForm(currency: "EUR", day: sample.today, snapshot: snapshot("USD"))
        form.text = "1,25"
        #expect(form.takesQuote(in: snapshot("USD")))
        #expect(form.takesQuote(in: snapshot("JPY")), "Under yen the euro is still quoted")
        #expect(!form.takesQuote(in: snapshot("EUR")))
        #expect(form.noQuoteText == "EUR is now the default currency, which needs no rate. Nothing was saved.")
        // What the form still holds was entered as dollars, and names them: the ledger
        // refuses it for the currency, before it reads a quote of the euro in itself.
        guard case .setRate("EUR", _, _, .quote(nil, in: "USD"))? = form.command else {
            Issue.record("The form names the currency it opened under")
            return
        }
    }

    /// The import screen shows no rate the ledger holds. Refused over one, it names the
    /// rate, and the next import names it to the ledger.
    @Test func importNoticeNamesTheQuotesTheLedgerHolds() {
        let cutoff = day("2024-03-02")
        func batch(_ currency: String = "USD") -> ImportBatch {
            ImportBatch(
                receiptID: UUID(), fileDigest: "00", cutoffDay: cutoff, reportingCurrency: currency,
                accounts: [], categories: [], entries: [], openings: [], reportingOpening: nil,
                rates: [
                    Rate(currency: "EUR", day: cutoff, value: amount("1.25")),
                    Rate(currency: "GBP", day: cutoff, value: amount("1.5")),
                ],
                rows: [], closings: []
            )
        }
        func snapshot(_ rates: [Rate], currency: String = "USD") -> LedgerSnapshot {
            LedgerSnapshot(ledgerID: UUID(), reportingCurrency: currency, rates: rates)
        }
        let unseen = ReplacedValuation(reportingCurrency: "USD")
        let euro = Rate(currency: "EUR", day: cutoff, value: amount("2"))
        let pound = Rate(currency: "GBP", day: day("2024-02-20"), value: amount("1.1875"))
        let later = Rate(currency: "GBP", day: day("2024-03-05"), value: amount("3"))
        let yen = Rate(currency: "JPY", day: cutoff, value: amount("0.0067"))

        // One rate saved for the balance day. The later pound and the yen are not taken over.
        var notice = ImportRateNotice(batch: batch(), named: unseen, snapshot: snapshot([euro, later, yen]))
        #expect(notice.unseen == [euro])
        #expect(notice.shown == ReplacedValuation(reportingCurrency: "USD", rates: [euro]))
        #expect(notice.message == "The ledger already holds a rate saved somewhere else: 1 EUR = 2\(gap)$ from 2 March 2024. Importing puts the rate entered above in its place from the balance day on, so nothing was imported yet. Check the rates, then import again.")

        // Two, one of them in effect from an earlier day.
        notice = ImportRateNotice(batch: batch(), named: unseen, snapshot: snapshot([euro, pound, later]))
        #expect(notice.unseen == [euro, pound])
        #expect(notice.shown.rates == [euro, pound])
        #expect(notice.message == "The ledger already holds rates saved somewhere else: 1 EUR = 2\(gap)$ from 2 March 2024, 1 GBP = 1,1875\(gap)$ from 20 February 2024. Importing puts the rates entered above in their place from the balance day on, so nothing was imported yet. Check the rates, then import again.")
        // With the euro shown before, only the pound is news. Both are named from then on.
        notice = ImportRateNotice(
            batch: batch(), named: ReplacedValuation(reportingCurrency: "USD", rates: [euro]),
            snapshot: snapshot([euro, pound])
        )
        #expect(notice.unseen == [pound])
        #expect(notice.shown.rates == [euro, pound])

        // Nothing to name: the ledger on screen holds what the import named, as it does
        // when the file could not be read after the refusal.
        notice = ImportRateNotice(batch: batch(), named: unseen, snapshot: snapshot([later, yen]))
        #expect(notice.unseen.isEmpty)
        #expect(notice.message == nil)
        #expect(notice.shown == unseen)
        // Quotes under another default currency than the import's are not the ones it
        // takes over from.
        notice = ImportRateNotice(batch: batch("JPY"), named: unseen, snapshot: snapshot([euro]))
        #expect(notice.message == nil)
        #expect(notice.shown == unseen)
        notice = ImportRateNotice(batch: batch(), named: unseen, snapshot: snapshot([euro], currency: "CHF"))
        #expect(notice.message == nil)
        #expect(notice.shown == unseen)
    }

    /// The footer said that the rate applies from today. The form keeps the day it opened
    /// on, so after midnight Save wrote a rate for yesterday under that promise.
    @Test func rateFormNamesTheDayItsRateTakesEffect() {
        let opened = day("2026-12-31")
        let snapshot = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD", accounts: [sample.envelope, sample.pocket])
        let form = RateForm(currency: "EUR", day: opened, snapshot: snapshot)
        #expect(form.effectText(today: opened) == "Applies from today.")
        // Midnight passes with the form open. It still saves a rate for the day it opened on.
        #expect(form.day == opened)
        #expect(form.effectText(today: day("2027-01-01")) == "Applies from 31 December 2026, the day this form was opened.")
        let summer = RateForm(currency: "EUR", day: day("2026-06-30"), snapshot: snapshot)
        #expect(summer.effectText(today: day("2026-07-01")) == "Applies from 30 June, the day this form was opened.")
    }

    /// A transfer ran from an archived account to an active one, both named Pocket in USD.
    /// The archived one was titled on its own, so both cards of the editor read `Pocket`,
    /// and choosing the active one as the source reversed the transfer with nothing on
    /// screen changing.
    @Test func archivedAccountIsToldApartFromAnActiveNamesake() throws {
        func account(_ name: String, _ currency: String, _ position: Int, archived: Bool = false) -> Account {
            Account(
                id: UUID(), name: name, currency: currency, icon: "bag", color: "green", position: position,
                isArchived: archived
            )
        }
        func transfer(_ from: Account, _ to: Account, _ sequence: Int) -> Entry {
            Entry(
                id: UUID(), day: sample.today, sequence: sequence, kind: .transfer,
                postings: [Posting(accountID: from.id, amount: amount("-5")), Posting(accountID: to.id, amount: amount("5"))],
                reportingAmount: .zero
            )
        }
        let old = account("Pocket", "USD", 0, archived: true)
        let pocket = account("Pocket", "USD", 1)
        let card = account("Card", "USD", 2)
        let jar = account("Jar", "EUR", 3, archived: true)
        let secondJar = account("Jar", "EUR", 4, archived: true)
        let moved = transfer(old, pocket, 1)
        let shelved = transfer(jar, secondJar, 0)
        let accounts = [old, pocket, card, jar, secondJar]
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: accounts, entries: [moved, shelved]
        )
        // The menus list the active accounts as before.
        #expect(AccountChoice.active(in: snapshot).map(\.title) == ["Pocket", "Card"])

        var form = EntryForm(editing: moved, in: snapshot)
        #expect(form.accountTitle(in: snapshot) == "Pocket (archived)")
        #expect(form.counterAccountTitle(in: snapshot) == "Pocket")
        // Choosing the receiving account as the source reverses the transfer, and the cards
        // now say so.
        form.choose(account: pocket.id, in: snapshot)
        #expect(form.accountID == pocket.id)
        #expect(form.counterAccountID == old.id)
        #expect(form.accountTitle(in: snapshot) == "Pocket")
        #expect(form.counterAccountTitle(in: snapshot) == "Pocket (archived)")
        // Sent on to an account that reads like no other, that one keeps its plain name.
        form.choose(counterAccount: card.id, in: snapshot)
        #expect(form.counterAccountTitle(in: snapshot) == "Card")

        // The header names an archived account in scope the same way, beside the scope
        // menu that lists the active one.
        #expect(AccountChoice.title(of: old.id, in: snapshot) == "Pocket (archived)")
        #expect(HeaderModel(snapshot: snapshot, scope: .account(old.id)).title == "Pocket (archived)")
        #expect(HeaderModel(snapshot: snapshot, scope: .account(pocket.id)).title == "Pocket")
        // An archived account that reads like no active one keeps its name.
        #expect(AccountChoice.title(of: jar.id, in: snapshot) == "Jar")

        // Two archived accounts in one editor are told apart from each other, as active ones are.
        let between = EntryForm(editing: shelved, in: snapshot)
        #expect(between.accountTitle(in: snapshot) == "Jar (EUR) #1")
        #expect(between.counterAccountTitle(in: snapshot) == "Jar (EUR) #2")
        let shown = AccountChoice.shown(in: snapshot, holding: [secondJar.id, jar.id])
        #expect(shown.map(\.title) == ["Pocket", "Card", "Jar (EUR) #1", "Jar (EUR) #2"])
        #expect(shown.map(\.id) == [pocket.id, card.id, jar.id, secondJar.id])

        // An active account can be named like the marked title. No two titles read the same.
        let literal = account("Pocket (archived)", "USD", 5)
        let crowded = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: accounts + [literal], entries: [moved, shelved]
        )
        let titles = AccountChoice.shown(in: crowded, holding: [old.id]).map(\.title)
        #expect(titles == ["Pocket", "Card", "Pocket (archived)", "Pocket (archived) #1"])
        #expect(Set(titles).count == titles.count)

        // The stored names and the IDs are as they were.
        #expect(snapshot.accounts.map(\.name) == ["Pocket", "Pocket", "Card", "Jar", "Jar"])
        #expect(try form.draft(in: snapshot).accountID == pocket.id)
    }

    @Test func transactionRowCarriesTheRevisionItShows() throws {
        var entry = try #require(sample.snapshot.entries.first { $0.kind == .expense })
        entry.revision = 4
        #expect(TransactionsScreen.row(entry, snapshot: sample.snapshot, scope: .all).revision == 4)
    }

    /// Totals too large for a `Double` used to divide infinity by infinity and stop the app.
    @Test func overviewSharesSurviveHugeTotals() {
        let account = sample.envelope
        let huge = String(repeating: "9", count: 400)
        func entry(_ category: LedgerCore.Category, _ text: String, _ sequence: Int) -> Entry {
            Entry(
                id: UUID(), day: sample.today, sequence: sequence, kind: .expense,
                postings: [Posting(accountID: account.id, amount: amount("-1"))], categoryID: category.id,
                reportingAmount: amount("-" + text)
            )
        }
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [account], categories: [sample.books, sample.travel],
            entries: [entry(sample.books, huge, 1), entry(sample.travel, huge, 0)]
        )
        #expect(amount(huge).approximateValue == .greatestFiniteMagnitude)
        #expect(amount("-" + huge).approximateValue == -.greatestFiniteMagnitude)
        let screen = OverviewScreen(snapshot: snapshot, period: .allTime, scope: .all, settings: sample.settings)
        #expect(screen.spending.map(\.percent) == ["50%", "50%"])
        #expect(screen.spending.map(\.share) == [0.5, 0.5])
        let ring = CategoriesScreen(snapshot: snapshot, period: .allTime, scope: .all, settings: sample.settings)
        #expect(ring.segments.allSatisfy { $0.value.isFinite })
    }

    @Test func overviewRoundsPercentagesOnceAtTheHalfPercentBoundary() {
        func percentages(_ part: Int) -> [String] {
            func expense(_ category: LedgerCore.Category, _ value: Int) -> Entry {
                Entry(
                    id: UUID(), day: sample.today, sequence: category.position, kind: .expense,
                    postings: [Posting(accountID: sample.envelope.id, amount: Amount(-value))],
                    categoryID: category.id, reportingAmount: Amount(-value)
                )
            }
            let snapshot = LedgerSnapshot(
                ledgerID: UUID(), reportingCurrency: "USD", accounts: [sample.envelope],
                categories: [sample.books, sample.travel],
                entries: [expense(sample.travel, 100_000 - part), expense(sample.books, part)]
            )
            return OverviewScreen(snapshot: snapshot, period: .allTime, scope: .all, settings: sample.settings)
                .spending.map(\.percent)
        }
        #expect(percentages(499) == ["100%", "0%"])
        #expect(percentages(500) == ["100%", "1%"])
        #expect(percentages(501) == ["99%", "1%"])
    }

    @Test func accountScopeShowsNativeMovements() {
        let screen = TransactionsScreen(
            snapshot: sample.snapshot, period: .allTime, scope: .account(sample.pocket.id),
            settings: sample.settings, today: sample.today
        )
        #expect(screen.startingBalance == "4\(gap)€")
        #expect(screen.endingBalance == "9\(gap)€")
        #expect(screen.sections.count == 1)
        // Within one account a transfer has a direction too.
        #expect(screen.sections[0].rows.map(\.amount) == ["+8\(gap)€", "\(AmountFormat.minus)3\(gap)€"])
        #expect(screen.sections[0].rows[0].accessibilityLabel == "Transfer from Envelope to Pocket, +8\(gap)€")
        #expect(screen.sections[0].net == "5\(gap)€")

        let found = TransactionsScreen(
            snapshot: sample.snapshot, period: .allTime, scope: .all, settings: sample.settings,
            today: sample.today, query: "PAPER"
        )
        #expect(found.sections.flatMap(\.rows).map(\.title) == ["Books (Print)"])
    }

    @Test func categoriesRollSubcategoriesIntoTheRing() {
        let screen = CategoriesScreen(
            snapshot: sample.snapshot, period: .month(year: 2024, month: 3), scope: .all,
            settings: sample.settings
        )
        #expect(screen.tiles.map(\.name) == ["Books", "Travel"])
        #expect(screen.tiles.map(\.total) == ["5\(gap)$", "0\(gap)$"])
        #expect(screen.segments.map(\.id) == [sample.books.id])
        #expect(screen.expenseTotal == "5\(gap)$")
        #expect(screen.incomeTotal == "1\(thin)250\(gap)$")

        let income = CategoriesScreen(
            snapshot: sample.snapshot, kind: .income, period: .allTime, scope: .all, settings: sample.settings
        )
        #expect(income.tiles.map(\.name) == ["Pay"])
    }

    @Test func overviewListsFlowsAndShares() {
        let screen = OverviewScreen(
            snapshot: sample.snapshot, period: .month(year: 2024, month: 3), scope: .all,
            settings: sample.settings
        )
        #expect(screen.flows.map(\.label) == ["Income", "Spending", "Balance adjustments", "Net change"])
        #expect(screen.flows.map(\.value) == [
            "1\(thin)250\(gap)$", "4,50\(gap)$", "\(AmountFormat.minus)0,25\(gap)$", "1\(thin)245,25\(gap)$",
        ])
        #expect(screen.balances.map(\.value) == ["5\(gap)$", "1\(thin)250,25\(gap)$"])
        #expect(screen.spending.map(\.name) == ["Books"])
        #expect(screen.spending.first?.percent == "100%")
        #expect(screen.income.first?.share == 1)

        let native = OverviewScreen(
            snapshot: sample.snapshot, period: .allTime, scope: .account(sample.pocket.id),
            settings: sample.settings
        )
        #expect(native.flows.map(\.label) == ["Income", "Spending", "Transfers", "Net change"])
    }

    @Test func periodTitlesAndOptions() {
        let settings = PeriodSettings()
        let today = day("2026-11-25")
        #expect(PeriodText.title(.year(2026), settings: settings, today: today) == "YEAR 2026")
        #expect(PeriodText.title(.month(year: 2026, month: 11), settings: settings, today: today) == "NOVEMBER 2026")
        #expect(PeriodText.title(.week(start: day("2026-11-23")), settings: settings, today: today) == "23 – 29 NOV")
        #expect(PeriodText.title(.week(start: day("2025-12-29")), settings: settings, today: today) == "29 DEC 2025 – 4 JAN 2026")
        #expect(PeriodText.title(.day(today), settings: settings, today: today) == "TODAY")
        #expect(PeriodText.title(.day(day("2026-11-24")), settings: settings, today: today) == "24 NOVEMBER")
        #expect(PeriodText.title(.day(day("2025-11-24")), settings: settings, today: today) == "24 NOVEMBER 2025")
        #expect(PeriodText.title(.allTime, settings: settings, today: today) == "ALL TIME")
        #expect(PeriodText.title(.range(start: day("2026-01-01"), end: day("2026-12-31")), settings: settings, today: today)
            == "1 JAN – 31 DEC 2026")
        #expect(PeriodText.badge(.year(2026)) == "365")

        let options = PeriodOption.all(current: .year(2026), today: today, settings: settings)
        #expect(options.map(\.title) == ["Select range", "All time", "Select day", "Week", "Today", "Year", "Month"])
        #expect(options.map(\.subtitle) == [
            "1 Jan – 31 Dec 2026", "", "", "23 – 29 Nov", "25 November", "Year 2026", "November 2026",
        ])
        #expect(options.filter(\.isSelected).map(\.kind) == [.year])
        #expect(options[3].period == .week(start: day("2026-11-23")))
        let picked = PeriodOption.all(current: .day(day("2026-11-20")), today: today, settings: settings)
        #expect(picked.filter(\.isSelected).map(\.kind) == [.selectDay])
        #expect(picked[2].subtitle == "20 November")
    }

    /// After stepping back from this year to the last, the sheet marked `Year 2026` while
    /// the reports covered 2025. A tile was marked by its kind, and named today's period.
    @Test func periodSheetMarksTheDaysTheReportsCover() {
        let settings = PeriodSettings()
        let today = day("2026-11-25")
        func options(_ current: Period) -> [PeriodOption] {
            PeriodOption.all(current: current, today: today, settings: settings)
        }
        func marked(_ current: Period) -> [PeriodOption.Kind] {
            options(current).filter(\.isSelected).map(\.kind)
        }

        // Today's week, month and year are the ones the tiles name and select.
        #expect(marked(.week(start: day("2026-11-23"))) == [.week])
        #expect(marked(.month(year: 2026, month: 11)) == [.month])
        #expect(marked(.year(2026)) == [.year])
        #expect(marked(.day(today)) == [.today])
        #expect(marked(.allTime) == [.allTime])

        // Another one is named by no tile of its kind. The range tile shows its days.
        let stepped: [(Period, String)] = [
            (Period.year(2026).previous(settings), "1 Jan – 31 Dec 2025"),
            (Period.year(2026).next(settings), "1 Jan – 31 Dec 2027"),
            (Period.month(year: 2026, month: 11).previous(settings), "1 – 31 Oct 2026"),
            (Period.week(start: day("2026-11-23")).previous(settings), "16 – 22 Nov 2026"),
            (Period.week(start: day("2026-11-23")).next(settings), "30 Nov – 6 Dec 2026"),
            (.range(start: day("2026-11-01"), end: day("2026-11-10")), "1 – 10 Nov 2026"),
        ]
        for (period, days) in stepped {
            let choices = options(period)
            #expect(choices.filter(\.isSelected).map(\.kind) == [.range], "\(period)")
            #expect(choices[0].subtitle == days)
            // The other tiles still name today's periods, and a tap goes back to them.
            #expect(choices[5].subtitle == "Year 2026")
            #expect(choices[5].period == .year(2026))
            #expect(choices[6].subtitle == "November 2026")
            #expect(choices[3].period == .week(start: day("2026-11-23")))
        }
        // Stepping back again ends on today's period, and its tile is marked again.
        #expect(marked(Period.year(2026).previous(settings).next(settings)) == [.year])
    }
}
