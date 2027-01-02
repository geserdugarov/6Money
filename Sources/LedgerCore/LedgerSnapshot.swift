import Foundation

/// The committed state of a ledger. Screens and reports derive everything from one of these.
public struct LedgerSnapshot: Sendable {
    public let ledgerID: UUID
    public let reportingCurrency: String
    /// In display order.
    public let accounts: [Account]
    /// In display order.
    public let categories: [Category]
    /// Newest first: day, then sequence, then ID, all descending.
    public let entries: [Entry]
    /// The native balance of each account before its first posting.
    public let openings: [UUID: Amount]
    public let reportingOpening: ReportingOpening?
    /// Quotes in the reporting currency, ascending by currency, then day.
    public let rates: [Rate]
    /// True once a file import has been committed. Its receipt owns the openings.
    public let hasImportReceipt: Bool
    /// The change sequence of the command that produced this state.
    public let changeSequence: Int

    private let accountIndex: [UUID: Int]
    private let categoryIndex: [UUID: Int]
    private let entryIndex: [UUID: Int]

    public init(
        ledgerID: UUID, reportingCurrency: String, accounts: [Account] = [],
        categories: [Category] = [], entries: [Entry] = [], openings: [UUID: Amount] = [:],
        reportingOpening: ReportingOpening? = nil, rates: [Rate] = [],
        hasImportReceipt: Bool = false, changeSequence: Int = 0
    ) {
        self.ledgerID = ledgerID
        self.reportingCurrency = reportingCurrency
        self.accounts = accounts
        self.categories = categories
        self.entries = entries
        self.openings = openings
        self.reportingOpening = reportingOpening
        self.rates = rates
        self.hasImportReceipt = hasImportReceipt
        self.changeSequence = changeSequence
        self.accountIndex = Dictionary(uniqueKeysWithValues: accounts.enumerated().map { ($1.id, $0) })
        self.categoryIndex = Dictionary(uniqueKeysWithValues: categories.enumerated().map { ($1.id, $0) })
        self.entryIndex = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.id, $0) })
    }

    public func account(_ id: UUID) -> Account? {
        accountIndex[id].map { accounts[$0] }
    }

    public func category(_ id: UUID) -> Category? {
        categoryIndex[id].map { categories[$0] }
    }

    public func entry(_ id: UUID) -> Entry? {
        entryIndex[id].map { entries[$0] }
    }

    /// True when nothing financial has been recorded.
    public var hasNoMovements: Bool {
        entries.isEmpty && openings.isEmpty && reportingOpening == nil
    }

    /// True while a file import can still establish the ledger: nothing has been entered and
    /// no earlier import owns the openings.
    public var acceptsImport: Bool {
        accounts.isEmpty && categories.isEmpty && hasNoMovements && !hasImportReceipt
    }

    public var defaultAccount: Account? {
        accounts.first { $0.isDefault && !$0.isArchived }
    }

    public var activeAccounts: [Account] {
        accounts.filter { !$0.isArchived }
    }

    /// Top-level categories of one kind, in display order.
    public func topLevelCategories(_ kind: CategoryKind, includeArchived: Bool = false) -> [Category] {
        categories.filter { $0.kind == kind && $0.parentID == nil && (includeArchived || !$0.isArchived) }
    }

    public func subcategories(of parentID: UUID, includeArchived: Bool = false) -> [Category] {
        categories.filter { $0.parentID == parentID && (includeArchived || !$0.isArchived) }
    }

    /// The top-level category that a category rolls up to.
    public func rootCategory(of id: UUID) -> Category? {
        guard let category = category(id) else { return nil }
        guard let parentID = category.parentID else { return category }
        return self.category(parentID) ?? category
    }

    /// `Parent (Child)` for a subcategory, or the plain name.
    public func categoryLabel(_ id: UUID) -> String {
        guard let category = category(id) else { return "" }
        guard let parentID = category.parentID, let parent = self.category(parentID) else {
            return category.name
        }
        return "\(parent.name) (\(category.name))"
    }

    /// Reporting units per unit of `currency`: the latest quote effective on or before `day`,
    /// or the latest of all when no day is given. Nil when no quote is in effect by then. A
    /// quote dated later says nothing about that day, so a balance is never valued with it.
    public func rate(for currency: String, on day: LedgerDay? = nil) -> Amount? {
        if currency == reportingCurrency { return .one }
        return quote(for: currency, on: day)?.value
    }

    /// The stored quote behind `rate(for:on:)`, with the day it took effect. Nil while none
    /// is in effect, and for the reporting currency, which has no quote.
    public func quote(for currency: String, on day: LedgerDay? = nil) -> Rate? {
        var latest: Rate?
        for rate in rates where rate.currency == currency {
            if let day, rate.day > day { break }
            latest = rate
        }
        return latest
    }

    /// The rate a movement on `day` is booked at: the quote in effect that day, or the
    /// earliest later one when the movement is dated before every quote, so an entry can be
    /// backdated past the first rate. Holdings never use this fallback.
    public func bookingRate(for currency: String, on day: LedgerDay) -> Amount? {
        rate(for: currency, on: day) ?? rates.first { $0.currency == currency }?.value
    }

    /// The first quote for `currency` that takes effect after `day`, if one is stored.
    public func upcomingRate(for currency: String, after day: LedgerDay) -> Rate? {
        rates.first { $0.currency == currency && $0.day > day }
    }

    /// Currencies that need a rate: every account currency other than the reporting one, in
    /// account order.
    public var foreignCurrencies: [String] {
        var seen: Set<String> = [reportingCurrency]
        return accounts.map(\.currency).filter { seen.insert($0).inserted }
    }

    /// Currencies that need a rate or have one: the foreign account currencies, then every
    /// other currency a quote is stored for, by code.
    ///
    /// A quote can be for a currency no account is in. An import saves one for each currency
    /// it converts, and values an expense from its category-side amount: for a GBP account
    /// with an expense the file records as euros it asks for a EUR rate and keeps it. Listed
    /// by accounts alone, that rate was stored where no screen showed it or could change it.
    public var rateCurrencies: [String] {
        let needed = foreignCurrencies
        var seen = Set(needed + [reportingCurrency])
        return needed + rates.map(\.currency).filter { seen.insert($0).inserted }
    }

    /// The native balance of every account, through `day` inclusive or through all entries.
    public func balances(through day: LedgerDay? = nil) -> [UUID: Amount] {
        var result = openings
        for account in accounts where result[account.id] == nil {
            result[account.id] = .zero
        }
        for entry in entries {
            if let day, entry.day > day { continue }
            for posting in entry.postings {
                result[posting.accountID, default: .zero] += posting.amount
            }
        }
        return result
    }

    public func balance(of accountID: UUID, through day: LedgerDay? = nil) -> Amount {
        var result = openings[accountID] ?? .zero
        for entry in entries {
            if let day, entry.day > day { continue }
            if let movement = entry.movement(on: accountID) {
                result += movement
            }
        }
        return result
    }

    /// Validates a draft and turns it into signed postings and a reporting contribution.
    /// Pass the stored entry when editing so an unchanged movement keeps its booked value.
    ///
    /// A new movement needs an amount above zero within the input bounds. An edit that leaves
    /// the postings as they are stored keeps them as they are, so a zero that came with an
    /// import survives a change of day or note. An archived account takes no new posting: only
    /// an entry already on it can stay there. An archived category takes no new entry in the
    /// same way. A balance adjustment keeps the posting the ledger worked out for it: an edit
    /// changes its day and note and nothing else, and no other entry can be turned into one.
    ///
    /// A transfer between two accounts in one currency moves one amount. A draft that names
    /// two is refused, unless it edits a transfer that already holds two and still runs
    /// between its two accounts, which only an import leaves behind.
    public func resolve(_ draft: EntryDraft, replacing existing: Entry? = nil) throws -> ResolvedEntry {
        guard let account = account(draft.accountID) else { throw LedgerError.unknownAccount }
        if let existing, (existing.kind == .adjustment) != (draft.kind == .adjustment) {
            throw LedgerError.adjustmentIsFixed
        }
        try checkTakesPosting(account, from: existing)
        // A note the edit left alone keeps its original text, padding included. An imported
        // note is part of its source row. New and changed notes are trimmed.
        let note = draft.note == existing?.note
            ? draft.note : draft.note.trimmingCharacters(in: .whitespacesAndNewlines)

        switch draft.kind {
        case .income, .expense:
            guard draft.amount.isWithinInputBounds else { throw LedgerError.amountOutOfBounds }
            let signed = draft.kind == .income ? draft.amount : draft.amount.negated
            let posting = Posting(accountID: account.id, amount: signed)
            let unchanged = existing?.kind == draft.kind && existing?.postings == [posting]
            guard draft.amount.isPositive || (draft.amount.isZero && unchanged) else {
                throw LedgerError.amountNotPositive
            }
            guard let categoryID = draft.categoryID else { throw LedgerError.categoryRequired }
            guard let category = category(categoryID) else { throw LedgerError.unknownCategory }
            guard category.kind.rawValue == draft.kind.rawValue else {
                throw LedgerError.categoryKindMismatch
            }
            try checkTakesEntry(category, from: existing)
            return ResolvedEntry(
                kind: draft.kind, day: draft.day, postings: [posting], categoryID: categoryID,
                categoryAmount: unchanged ? existing?.categoryAmount : nil,
                reportingAmount: try reportingAmount(posting, account.currency, draft.day, existing),
                note: note, origin: nil
            )

        case .transfer:
            guard let counterID = draft.counterAccountID, let counter = self.account(counterID) else {
                throw LedgerError.unknownAccount
            }
            guard counter.id != account.id else { throw LedgerError.sameAccountTransfer }
            try checkTakesPosting(counter, from: existing)
            guard draft.amount.isWithinInputBounds else { throw LedgerError.amountOutOfBounds }
            let stored = existing?.kind == .transfer ? existing : nil
            let sent = Posting(accountID: account.id, amount: draft.amount.negated)
            let received: Amount
            if let amount = draft.counterAmount {
                guard amount.isWithinInputBounds else { throw LedgerError.amountOutOfBounds }
                received = amount
            } else if counter.currency != account.currency {
                throw LedgerError.counterAmountRequired
            } else if let stored, stored.postings.first == sent,
                      let kept = stored.counterPosting, kept.accountID == counter.id {
                // An imported transfer can credit less than it debits within one currency.
                // An edit that leaves the movement alone keeps both sides as they were.
                received = kept.amount
            } else {
                received = draft.amount
            }
            let postings = [sent, Posting(accountID: counter.id, amount: received)]
            if stored?.postings != postings {
                guard draft.amount.isPositive else { throw LedgerError.amountNotPositive }
                guard received.isPositive else { throw LedgerError.counterAmountRequired }
                // Crediting more than was debited within one currency would add money to the
                // accounts that no flow records: a transfer contributes nothing to the net
                // change. The form sends one amount here. A command from anywhere else is
                // held to the same.
                if counter.currency == account.currency, received != draft.amount {
                    guard let stored, stored.keepsTwoAmounts(between: account.id, and: counter.id) else {
                        throw LedgerError.transferAmountsDiffer
                    }
                }
            }
            return ResolvedEntry(
                kind: .transfer, day: draft.day, postings: postings,
                categoryID: nil, categoryAmount: nil, reportingAmount: .zero, note: note, origin: nil
            )

        case .adjustment:
            // An adjustment is the difference between two balances, which the ledger works
            // out. The input bounds belong to the balance that was typed, not to this.
            guard !draft.amount.isZero else { throw LedgerError.nothingToAdjust }
            let posting = Posting(accountID: account.id, amount: draft.amount)
            // The difference was derived when the balance was corrected. Typing another one
            // into an edit would post an amount that no balance was ever compared with.
            if let existing, existing.postings != [posting] {
                throw LedgerError.adjustmentIsFixed
            }
            return ResolvedEntry(
                kind: .adjustment, day: draft.day, postings: [posting], categoryID: nil,
                categoryAmount: nil,
                reportingAmount: try reportingAmount(posting, account.currency, draft.day, existing),
                // Where a stored adjustment came from is not the edit's to change either.
                note: note, origin: existing?.origin ?? draft.origin ?? .manual
            )
        }
    }

    /// An archived account keeps its history and takes nothing new. An entry that already
    /// posts to it can be edited there.
    private func checkTakesPosting(_ account: Account, from existing: Entry?) throws {
        guard account.isArchived else { return }
        guard let existing, existing.postings.contains(where: { $0.accountID == account.id }) else {
            throw LedgerError.accountArchived
        }
    }

    /// An archived category keeps its history and takes nothing new, and neither does a
    /// subcategory whose parent is archived: no picker offers either. An entry that is
    /// already filed under the category stays there through an edit.
    private func checkTakesEntry(_ category: Category, from existing: Entry?) throws {
        let parentIsArchived = category.parentID.flatMap(self.category)?.isArchived ?? false
        guard category.isArchived || parentIsArchived else { return }
        guard existing?.categoryID == category.id else { throw LedgerError.categoryArchived }
    }

    private func reportingAmount(
        _ posting: Posting, _ currency: String, _ day: LedgerDay, _ existing: Entry?
    ) throws -> Amount {
        if let existing, existing.postings == [posting] {
            return existing.reportingAmount
        }
        guard let rate = bookingRate(for: currency, on: day) else { throw LedgerError.missingRate(currency) }
        return posting.amount.multiplied(by: rate)
    }
}
