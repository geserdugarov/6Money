import Foundation
import LedgerCore

/// The amount keypad: digits plus a four-function calculator.
///
/// A chain of operations is worked out exactly. Its result so far is carried as a fraction,
/// so a division loses nothing: `1 ÷ 3 × 3` comes back to 1, `1,23 × 0,5 × 2` to 1,23, and
/// `1 ÷ 12 × 1,5` is the 0,125 that rounds to 0,13. The amount is rounded once, when the chain
/// ends: at the equals key, at Save, or when the last operation is erased. It then has two
/// fraction digits, or as many as the stored amount the chain started from.
public struct Keypad: Sendable, Equatable {
    public enum Operation: String, Sendable, CaseIterable {
        case add = "+"
        case subtract = "\u{2212}"
        case multiply = "\u{00D7}"
        case divide = "\u{00F7}"
    }

    public enum Key: Sendable, Equatable {
        case digit(Int)
        case decimal
        case backspace
        case clear
        case operation(Operation)
        case equals
    }

    public static let maxIntegerDigits = 12
    public static let maxFractionDigits = 2

    // Operands are plain digits with `.` as the separator. `left` can carry a minus after a result.
    private var left = ""
    private var operation: Operation?
    private var right = ""
    /// True while `left` holds a loaded or computed value, which the next digit replaces.
    private var leftIsResult = false
    /// The exact result of the operations so far, while another operation follows it.
    /// `left` then holds it rounded, for the field. Nil whenever no operation is pending.
    private var carry: Exact?
    /// How many fraction digits the result of the current chain keeps.
    private var resultScale = Keypad.maxFractionDigits

    public init() {}

    /// Starts from a stored amount. It stays exact until a key replaces it.
    public init(amount: Amount) {
        left = amount.text
        leftIsResult = true
    }

    public var isEmpty: Bool { left.isEmpty }

    /// True when an operation is waiting for the equals key.
    public var hasPendingOperation: Bool { operation != nil }

    /// The amount entered so far, with a pending operation applied and rounded as Save takes it.
    public var value: Amount? {
        guard let shown = Keypad.operand(left) else { return nil }
        guard let operation, let second = Keypad.operand(right) else { return shown }
        return (carry ?? Exact(shown)).applying(operation, second).flatMap(settled)
    }

    /// What the amount field shows: `1 250,5 + 30`.
    public var display: String {
        guard !left.isEmpty else { return "0" }
        var text = Keypad.formatted(left)
        if let operation {
            text += " \(operation.rawValue)"
            if !right.isEmpty {
                text += " " + Keypad.formatted(right)
            }
        }
        return text
    }

    public mutating func press(_ key: Key) {
        switch key {
        case .digit(let digit):
            guard (0...9).contains(digit) else { return }
            if operation == nil {
                if leftIsResult {
                    left = ""
                    leftIsResult = false
                }
                left = Keypad.appending(digit, to: left)
            } else {
                right = Keypad.appending(digit, to: right)
            }

        case .decimal:
            if operation == nil {
                if leftIsResult {
                    left = ""
                    leftIsResult = false
                }
                left = Keypad.appendingSeparator(to: left)
            } else {
                right = Keypad.appendingSeparator(to: right)
            }

        case .backspace:
            if operation != nil {
                if right.isEmpty {
                    // Erasing the operation ends the chain at the amount the field shows.
                    operation = nil
                    carry = nil
                } else {
                    right.removeLast()
                }
            } else if !left.isEmpty {
                leftIsResult = false
                left.removeLast()
                if left == "-" {
                    left = ""
                }
            }

        case .clear:
            self = Keypad()

        case .operation(let next):
            guard let shown = Keypad.operand(left) else { return }
            if let pending = operation, let second = Keypad.operand(right) {
                // Another operation follows, so the result so far stays exact. The field
                // shows it rounded.
                guard let result = (carry ?? Exact(shown)).applying(pending, second),
                      let rounded = settled(result) else { return }
                carry = result
                left = rounded.text
                right = ""
            } else if carry == nil {
                // A new chain. Its result keeps the digits of the amount it starts from.
                resultScale = min(
                    max(Keypad.maxFractionDigits, shown.digitCounts.fraction), Amount.maxFractionDigits
                )
            }
            operation = next
            leftIsResult = false

        case .equals:
            guard let pending = operation else { return }
            if right.isEmpty {
                operation = nil
                carry = nil
            } else if let shown = Keypad.operand(left), let second = Keypad.operand(right),
                      let result = (carry ?? Exact(shown)).applying(pending, second).flatMap(settled) {
                left = result.text
                right = ""
                operation = nil
                carry = nil
                leftIsResult = true
            }
        }
    }

    /// A chain's result as a fraction of two exact amounts. Rounding a quotient before the
    /// next operation can move the final cent, so nothing is divided until the chain ends.
    private struct Exact: Sendable, Equatable {
        var numerator: Amount
        var denominator: Amount

        init(_ amount: Amount) {
            numerator = amount
            denominator = .one
        }

        /// The result of one more operation. Nil for a division by zero.
        func applying(_ operation: Operation, _ operand: Amount) -> Exact? {
            var result = self
            switch operation {
            case .add: result.numerator += operand.multiplied(by: denominator)
            case .subtract: result.numerator -= operand.multiplied(by: denominator)
            case .multiply: result.numerator = numerator.multiplied(by: operand)
            case .divide:
                guard !operand.isZero else { return nil }
                result.denominator = denominator.multiplied(by: operand)
            }
            return result
        }
    }

    /// A result as the field shows it and Save takes it: the fraction divided out once and
    /// rounded half away from zero to the chain's fraction digits. Nil when it does not fit
    /// an amount.
    private func settled(_ result: Exact) -> Amount? {
        guard let rounded = result.numerator.divided(by: result.denominator, scale: resultScale),
              rounded.isWithinInputBounds else { return nil }
        return rounded
    }

    private static func operand(_ text: String) -> Amount? {
        guard !text.isEmpty else { return nil }
        return Amount(text: text.hasSuffix(".") ? String(text.dropLast()) : text)
    }

    private static func appending(_ digit: Int, to text: String) -> String {
        if text == "0" { return "\(digit)" }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count > 1 {
            return parts[1].count < maxFractionDigits ? text + "\(digit)" : text
        }
        return text.count < maxIntegerDigits ? text + "\(digit)" : text
    }

    private static func appendingSeparator(to text: String) -> String {
        if text.contains(".") { return text }
        return text.isEmpty ? "0." : text + "."
    }

    private static func formatted(_ operand: String) -> String {
        let negative = operand.hasPrefix("-")
        let parts = operand.drop(while: { $0 == "-" }).split(separator: ".", omittingEmptySubsequences: false)
        var text = ""
        for (offset, character) in parts[0].enumerated() {
            if offset > 0, (parts[0].count - offset) % 3 == 0 {
                text += AmountFormat.groupSeparator
            }
            text.append(character)
        }
        if parts.count > 1 {
            text += AmountFormat.decimalSeparator + parts[1]
        }
        return negative ? AmountFormat.minus + text : text
    }
}

/// The state of the entry sheet between opening it and Save.
public struct EntryForm: Sendable, Equatable {
    public enum Field: Sendable, Equatable {
        case amount
        case counterAmount
    }

    /// The entry being edited, or nil for a new one.
    public var entryID: UUID?
    /// The revision that entry had when the form was filled in from it. Save sends it along,
    /// and the ledger refuses the edit when the entry has been saved again since: the form
    /// still holds the earlier amounts and would put them back.
    public private(set) var entryRevision: Int?
    public var kind: EntryKind
    public var day: LedgerDay
    /// Set through `choose(account:in:)`.
    public private(set) var accountID: UUID?
    public var categoryID: UUID?
    /// Set through `choose(counterAccount:in:)`, which keeps the received amount in step.
    public private(set) var counterAccountID: UUID?
    public var amount: Keypad
    /// What a transfer's destination receives, in that account's currency.
    ///
    /// It is out of sight while the transfer shows one amount for both sides. A key typed
    /// into that amount drops what is held here, and a choice of account that brings the
    /// second field back fills it from the one amount. So the field never shows the amount
    /// the transfer was opened with beside a new one. While no key has been typed and the
    /// one amount is empty, what is held here comes back as it was. Emptied in any other
    /// way, it stays empty until it is entered: see `oneAmountIsTyped`.
    public var counterAmount: Keypad
    public var note: String
    public var activeField: Field = .amount
    /// The signed amount of an adjustment being edited. Its size is fixed.
    private var adjustmentAmount: Amount?
    /// The currency each amount was typed or stored in. A keypad holds digits only, and the
    /// account's currency is read from whichever snapshot is current. When that account no
    /// longer reads in this currency, because another account was chosen or another writer
    /// changed this one, the digits are not carried over: 5 USD never becomes 5 JPY.
    private var amountCurrency: String?
    private var counterAmountCurrency: String?
    /// The account each amount belongs to: the one it was stored for, the one its field
    /// stood beside when a key last changed it or a change of currency emptied it, or the
    /// one it was last shown beside between the two accounts of a stored transfer that
    /// keeps two amounts.
    ///
    /// A choice of account can leave an amount beside another account than its own. The
    /// amount sent stays in its field when the source changes within one currency, and so
    /// does the amount received when the receiving account does. While a transfer shows
    /// one amount, the other one is out of sight altogether. When the stored transfer is
    /// back between its own two accounts, each of them gets its amount back. An imported
    /// transfer of 10 from A that arrives as 9 on B, sent from C, then from B, then to A,
    /// came back as 10 sent and 9 received, where reversing it in one step sends 9 and
    /// receives 10.
    ///
    /// Each amount has an owner of its own. There was one for the received amount only,
    /// and the amount sent was taken to belong to the other account of the two. That did
    /// not hold by way of a euro account, which emptied the 9 and took the place of its
    /// owner: with B as the source and then A to receive, B sent A's 10 and A was asked.
    /// With B chosen to receive again before the two are reversed, B is asked and A
    /// receives its 10, and now it does by either way.
    private var amountAccountID: UUID?
    private var counterAmountAccountID: UUID?
    /// True while a transfer shows one amount for both sides and a key has been typed into
    /// it there. That key entered what both accounts move, so it dropped the received
    /// amount held out of sight, and a choice of account that brings a stored transfer back
    /// to its own two accounts hands the one amount to the second field. A key that the
    /// keypad does not take, such as the equals key with nothing to work out, is no such
    /// key.
    ///
    /// A received amount can be empty without that key: the receiving account was one in
    /// another currency for a while, a currency changed somewhere else, or the field's own
    /// keys erased it. The one amount is then only what the source sends, as it was before,
    /// and the second field comes back empty and is asked for. An imported transfer of 10
    /// that arrives as 9, sent to a euro account, then to a third dollar account and back,
    /// read 10 sent and 10 received with no key typed, and Save took it.
    private var oneAmountIsTyped = false
    /// The default currency when the amount was typed or stored. Income, an expense and an
    /// adjustment are valued in it as they are saved. When another writer changes it, the
    /// amount was entered for a valuation that no longer applies and is not carried over. A
    /// transfer is not valued, so its amounts stay, and this keeps the earlier currency
    /// until the form holds an amount that is.
    private var reportingCurrency: String

    /// A new entry. The starred account is preselected unless an active one is given. New
    /// entries leave archived accounts out, so an archived preset is dropped.
    public init(
        kind: EntryKind, snapshot: LedgerSnapshot, today: LedgerDay, accountID: UUID? = nil,
        categoryID: UUID? = nil, counterAccountID: UUID? = nil
    ) {
        func active(_ id: UUID?) -> UUID? {
            id.flatMap(snapshot.account).flatMap { $0.isArchived ? nil : $0.id }
        }
        self.kind = kind
        self.day = today
        self.accountID = active(accountID) ?? snapshot.defaultAccount?.id ?? snapshot.activeAccounts.first?.id
        self.categoryID = categoryID
        self.counterAccountID = active(counterAccountID)
        self.amount = Keypad()
        self.counterAmount = Keypad()
        self.note = ""
        reportingCurrency = snapshot.reportingCurrency
        keepAccountsDistinct(in: snapshot)
        amountCurrency = currency(in: snapshot)
        counterAmountCurrency = counterCurrency(in: snapshot)
        amountAccountID = self.accountID
        counterAmountAccountID = self.counterAccountID
    }

    /// An existing entry opened for editing, with its amounts in the currencies its accounts
    /// have in `snapshot`.
    public init(editing entry: Entry, in snapshot: LedgerSnapshot) {
        entryID = entry.id
        entryRevision = entry.revision
        reportingCurrency = snapshot.reportingCurrency
        kind = entry.kind
        day = entry.day
        accountID = entry.accountID
        categoryID = entry.categoryID
        counterAccountID = entry.counterPosting?.accountID
        amount = Keypad(amount: entry.postings[0].amount.magnitude)
        counterAmount = entry.counterPosting.map { Keypad(amount: $0.amount.magnitude) } ?? Keypad()
        note = entry.note
        adjustmentAmount = entry.kind == .adjustment ? entry.postings[0].amount : nil
        amountCurrency = currency(in: snapshot)
        counterAmountCurrency = counterCurrency(in: snapshot)
        amountAccountID = accountID
        counterAmountAccountID = counterAccountID
    }

    public var isNew: Bool { entryID == nil }

    /// An adjustment keeps the difference it was posted with.
    public var isAmountEditable: Bool { kind != .adjustment }

    public func currency(in snapshot: LedgerSnapshot) -> String? {
        accountID.flatMap(snapshot.account)?.currency
    }

    public func counterCurrency(in snapshot: LedgerSnapshot) -> String? {
        counterAccountID.flatMap(snapshot.account)?.currency
    }

    /// What the card of the entry's own account reads, or nil while none is chosen.
    ///
    /// The two cards are titled together, among the accounts the account menu offers. A
    /// stored entry can be on an archived account, which is in no menu: where it would read
    /// like an active account, or like the other card, it says that it is archived.
    public func accountTitle(in snapshot: LedgerSnapshot) -> String? {
        accountID.flatMap { title(of: $0, in: snapshot) }
    }

    /// What the card of a transfer's receiving account reads, or nil while none is chosen.
    public func counterAccountTitle(in snapshot: LedgerSnapshot) -> String? {
        counterAccountID.flatMap { title(of: $0, in: snapshot) }
    }

    private func title(of id: UUID, in snapshot: LedgerSnapshot) -> String? {
        let held = [accountID, counterAccountID].compactMap { $0 }
        return AccountChoice.shown(in: snapshot, holding: held).first { $0.id == id }?.title
    }

    /// True when the receiving side of a transfer has an amount of its own: the accounts
    /// differ in currency, or the stored transfer being edited credits a different amount than
    /// it debits and still runs between its two accounts. An import can hold such a transfer.
    public func needsCounterAmount(in snapshot: LedgerSnapshot) -> Bool {
        guard kind == .transfer, let from = currency(in: snapshot), let to = counterCurrency(in: snapshot) else {
            return false
        }
        if from != to { return true }
        // The ledger takes two amounts within one currency on the same condition.
        guard let entry = entryID.flatMap(snapshot.entry), let accountID, let counterAccountID else {
            return false
        }
        return entry.keepsTwoAmounts(between: accountID, and: counterAccountID)
    }

    /// The picker chose a category: the entry becomes income or an expense in it.
    public mutating func choose(category: LedgerCore.Category) {
        kind = category.kind == .income ? .income : .expense
        categoryID = category.id
        counterAccountID = nil
        counterAmount = Keypad()
        counterAmountCurrency = nil
        counterAmountAccountID = nil
        oneAmountIsTyped = false
        activeField = .amount
    }

    /// The account menu chose the entry's own account. Choosing a transfer's receiving
    /// account swaps the two, each side keeping its amount.
    public mutating func choose(account id: UUID, in snapshot: LedgerSnapshot) {
        guard kind != .adjustment else { return }
        if kind == .transfer, id == counterAccountID {
            swapAccounts(in: snapshot)
        } else {
            setSource(id, in: snapshot)
        }
    }

    /// True when a transfer shows one amount for both sides: it runs between two accounts
    /// that read in one currency, and it is not a stored transfer that keeps two amounts.
    private func showsOneAmount(in snapshot: LedgerSnapshot) -> Bool {
        guard kind == .transfer, accountID != counterAccountID,
              let from = currency(in: snapshot), from == counterCurrency(in: snapshot) else {
            return false
        }
        return !needsCounterAmount(in: snapshot)
    }

    /// The one amount a transfer shows for both sides, with its currency and the account it
    /// belongs to, or nil while the form shows two amounts or is no transfer between two
    /// accounts.
    private typealias SharedAmount = (amount: Keypad, currency: String, accountID: UUID?)

    private func sharedAmount(in snapshot: LedgerSnapshot) -> SharedAmount? {
        guard showsOneAmount(in: snapshot), let currency = amountCurrency, currency == counterCurrency(in: snapshot) else {
            return nil
        }
        return (amount, currency, amountAccountID)
    }

    /// Puts the two amounts of a transfer within one currency on their own accounts, after a
    /// choice of account that left both fields showing.
    ///
    /// Two fields within one currency are those of a stored transfer between its own two
    /// accounts. A choice of account can bring it back there with an amount on the wrong
    /// side: the transfer was turned around while it showed one amount, the account that
    /// sent was picked to receive and the other one took its place, or an amount stayed in
    /// its field while the account beside it changed. The amount received belongs to the
    /// source then, or the amount sent to the receiving account, and the two change places,
    /// as they do when the accounts are swapped in one step. Each account keeps the amount
    /// it had, a typed one as well. An amount that belongs to neither account stays on its
    /// side. Both are then the amounts of the accounts they are shown beside.
    ///
    /// Between two currencies both fields show all along. An amount follows its side there
    /// for as long as the currency stays, is emptied where it changes, and belongs to the
    /// same account as before: it is only on its way.
    ///
    /// An account keeps a field that was emptied as well. With 10 sent from A, and the 9
    /// that B receives erased, B as the source by way of a third account read 10 sent and
    /// asked for what A receives: only a held amount that had digits was moved. Turned
    /// around in one step, B is asked what it sends and A receives its 10. The one case in
    /// which nothing is held for either account is a key typed into the one amount. That
    /// key entered what both accounts move, so the amount stays where it is and
    /// `receive` hands it to the second field.
    private mutating func keepAmountsWithTheirAccounts(in snapshot: LedgerSnapshot) {
        guard needsCounterAmount(in: snapshot),
              let currency = currency(in: snapshot), currency == counterCurrency(in: snapshot),
              amountCurrency == currency, counterAmountCurrency == currency else { return }
        if !oneAmountIsTyped, counterAmountAccountID == accountID || amountAccountID == counterAccountID {
            (amount, counterAmount) = (counterAmount, amount)
        }
        amountAccountID = accountID
        counterAmountAccountID = counterAccountID
    }

    /// Hands the one amount a transfer showed to its receiving side, after a choice of
    /// account that gave that side a field of its own in the same currency.
    ///
    /// The one amount was what the other account would have received, and the amount held
    /// out of sight is from before it. Left there, it came back: a 100 USD transfer edited
    /// to 250 and then sent from a euro account showed 100 USD as received, and saved it.
    /// `replacing` is false where the choice returns a stored transfer to its own two
    /// accounts. The amount it stored as received is then still the one to show, unless a
    /// key has been typed into the one amount since. Only that key makes the one amount
    /// the received one as well. A second field that is empty for another reason, as after
    /// a receiving account in another currency, stays empty: the one amount was never
    /// entered for it, and the form asks for what arrives.
    ///
    /// An empty amount replaces nothing. A key that empties the one amount drops the amount
    /// held here as it is typed. The amount is also emptied without a key, when the source
    /// moves to another currency, and the held amount is then still the last one anybody
    /// entered for the receiving side: 750 JPY that arrive as 5 USD, sent from a dollar
    /// account and then from the yen account again, still arrive as 5 USD.
    private mutating func receive(_ shared: SharedAmount?, replacing: Bool, in snapshot: LedgerSnapshot) {
        defer { settleOneAmount(in: snapshot) }
        guard let shared, needsCounterAmount(in: snapshot), shared.currency == counterCurrency(in: snapshot) else {
            return
        }
        // Sent from another currency, the transfer still delivers the one amount it showed.
        // Back between its own accounts, it does so only where that amount was typed.
        guard replacing ? counterAmount.isEmpty || !shared.amount.isEmpty : counterAmount.isEmpty && oneAmountIsTyped else {
            return
        }
        counterAmount = shared.amount
        counterAmountCurrency = shared.currency
        // Moved over from the sending side, the amount is still the one its account had.
        // Typed for both accounts, it is the receiving account's as well.
        counterAmountAccountID = replacing ? shared.accountID : counterAccountID
    }

    /// Ends what `oneAmountIsTyped` says once the form no longer shows that one amount.
    private mutating func settleOneAmount(in snapshot: LedgerSnapshot) {
        if !showsOneAmount(in: snapshot) {
            oneAmountIsTyped = false
        }
    }

    /// A new source can reuse the keypad only when it has the currency the amount is in.
    private mutating func setSource(_ id: UUID?, in snapshot: LedgerSnapshot) {
        let shared = sharedAmount(in: snapshot)
        accountID = id
        let currency = self.currency(in: snapshot)
        let emptied = currency != amountCurrency
        if emptied {
            // An empty field for the new source, which is asked what it sends.
            amount = Keypad()
            amountCurrency = currency
            amountAccountID = id
            activeField = .amount
        }
        keepAmountsWithTheirAccounts(in: snapshot)
        receive(shared, replacing: emptied, in: snapshot)
    }

    /// The picker chose a receiving account: the entry becomes a transfer to it. When that
    /// account was the source, another active account takes its place.
    ///
    /// The received amount belongs to the currency it was entered or stored in. When the new
    /// account receives another currency the amount is cleared, so 5 USD is never carried
    /// over as 5 JPY, and the form asks for what the account receives.
    public mutating func choose(counterAccount id: UUID, in snapshot: LedgerSnapshot) {
        // Only while the source stays: an amount sent from an account is not what that
        // account receives once it is chosen as the other side.
        let shared = accountID == id ? nil : sharedAmount(in: snapshot)
        kind = .transfer
        categoryID = nil
        counterAccountID = id
        keepAccountsDistinct(in: snapshot)
        let currency = counterCurrency(in: snapshot)
        if currency != counterAmountCurrency {
            // An empty field for the new receiving account, which is asked what arrives.
            counterAmount = Keypad()
            counterAmountCurrency = currency
            counterAmountAccountID = id
        }
        activeField = .amount
        keepAmountsWithTheirAccounts(in: snapshot)
        receive(shared, replacing: false, in: snapshot)
    }

    /// The subcategory chips under the chosen category: the subcategories a save would take,
    /// in their order. Those are the active ones, while their parent is active too. While a
    /// stored entry is open, an archived subcategory that entry is filed under is among
    /// them, so the form shows where the entry is and can put it back there. A new entry is
    /// offered no archived subcategory.
    ///
    /// The subcategory the form holds is always among them. Another writer can archive it
    /// while the form is open, and a save is then refused. Its chip stays, marked as
    /// archived, so the form shows what it holds until another one is chosen.
    public func subcategoryChoices(in snapshot: LedgerSnapshot) -> [LedgerCore.Category] {
        guard kind == .income || kind == .expense,
              let root = categoryID.flatMap(snapshot.rootCategory) else { return [] }
        let stored = entryID.flatMap(snapshot.entry)?.categoryID
        return snapshot.subcategories(of: root.id, includeArchived: true).filter {
            $0.id == stored || $0.id == categoryID || (!$0.isArchived && !root.isArchived)
        }
    }

    /// The accounts a transfer can go to: the active accounts other than its source. Empty
    /// while no source is fixed and the ledger has fewer than two active accounts, when the
    /// only choice would be a transfer from an account to itself.
    public static func transferDestinations(in snapshot: LedgerSnapshot, from sourceID: UUID?) -> [Account] {
        let active = snapshot.activeAccounts
        if sourceID == nil, active.count < 2 { return [] }
        return active.filter { $0.id != sourceID }
    }

    /// Moves the source to another active account when it is missing or matches the
    /// receiving account.
    private mutating func keepAccountsDistinct(in snapshot: LedgerSnapshot) {
        guard let counterAccountID, accountID == nil || accountID == counterAccountID else { return }
        setSource(snapshot.activeAccounts.first { $0.id != counterAccountID }?.id, in: snapshot)
    }

    /// True when an amount is still in a currency its account no longer has, or was entered
    /// to be valued in a default currency the ledger no longer has. Such an amount cannot be
    /// saved: the digits would be booked in the account's new currency, or valued in the new
    /// default one without the refusal a ledger that had not been refreshed would give.
    ///
    /// The receiving side of a transfer counts with its field empty too. The form showed
    /// that field, or left it out, for the currency the account had. 9 USD sent to a euro
    /// account with nothing entered as received cannot be saved. Once another writer has
    /// made that account a dollar one, the same form is a whole transfer of 9 USD, which
    /// nobody was shown: Save read the file after its first refusal, checked the form
    /// again, and booked it. An empty amount on the entry's own account saves nothing in
    /// any currency, so it is not looked at, and neither is the receiving side while no
    /// account is chosen for it.
    public func hasStaleAmounts(in snapshot: LedgerSnapshot) -> Bool {
        if !amount.isEmpty, amountCurrency != currency(in: snapshot) { return true }
        if kind == .transfer {
            guard counterAccountID != nil || !counterAmount.isEmpty else { return false }
            return counterAmountCurrency != counterCurrency(in: snapshot)
        }
        return !amount.isEmpty && reportingCurrency != snapshot.reportingCurrency
    }

    /// Brings the form in line with a snapshot that replaced the one it was filled in
    /// against, after any command, its own or another writer's. An amount whose account now
    /// reads in another currency is emptied, and the fields take the currencies shown. So is
    /// the amount of income or an expense when the default currency it would be valued in
    /// has changed. Returns true when an amount was emptied, so the screen can say why.
    ///
    /// An adjustment's amount was never typed and cannot be typed again. It is left alone,
    /// and `draft(in:)` keeps refusing it.
    @discardableResult
    public mutating func dropStaleAmounts(in snapshot: LedgerSnapshot) -> Bool {
        guard isAmountEditable else { return false }
        var dropped = false
        let currency = self.currency(in: snapshot)
        if currency != amountCurrency {
            dropped = !amount.isEmpty
            amount = Keypad()
            amountCurrency = currency
            amountAccountID = accountID
        }
        let counterCurrency = self.counterCurrency(in: snapshot)
        if counterCurrency != counterAmountCurrency {
            dropped = dropped || (kind == .transfer && !counterAmount.isEmpty)
            counterAmount = Keypad()
            counterAmountCurrency = counterCurrency
            counterAmountAccountID = counterAccountID
        }
        if kind != .transfer, snapshot.reportingCurrency != reportingCurrency {
            dropped = dropped || !amount.isEmpty
            amount = Keypad()
            reportingCurrency = snapshot.reportingCurrency
        }
        if dropped {
            activeField = .amount
            oneAmountIsTyped = false
        }
        settleOneAmount(in: snapshot)
        return dropped
    }

    /// Empties both amounts, for a Save the ledger refused because a currency changed. The
    /// fields then take the currencies `snapshot` shows.
    public mutating func clearAmounts(in snapshot: LedgerSnapshot) {
        guard isAmountEditable else { return }
        amount = Keypad()
        counterAmount = Keypad()
        amountCurrency = currency(in: snapshot)
        counterAmountCurrency = counterCurrency(in: snapshot)
        amountAccountID = accountID
        counterAmountAccountID = counterAccountID
        reportingCurrency = snapshot.reportingCurrency
        oneAmountIsTyped = false
        activeField = .amount
    }

    public mutating func press(_ key: Keypad.Key, in snapshot: LedgerSnapshot) {
        guard isAmountEditable else { return }
        // A key types into the currency on screen, never onto digits from another one.
        dropStaleAmounts(in: snapshot)
        // A key that changes an amount enters it for the account its field stands beside,
        // whichever account it was on its way from: 10 that A sent, shown beside B and made
        // 20 there, is what B sends. A key the keypad does not take enters nothing.
        if activeField == .counterAmount, needsCounterAmount(in: snapshot) {
            let before = counterAmount
            counterAmount.press(key)
            if counterAmount != before {
                counterAmountAccountID = counterAccountID
            }
        } else {
            activeField = .amount
            let before = amount
            amount.press(key)
            guard amount != before else { return }
            amountAccountID = accountID
            // One amount moves on both sides, and this key changed it. The received amount
            // that is held out of sight is from before the key, and goes. A key the keypad
            // does not take changes nothing and drops nothing: the equals key with no
            // operation to work out, under an imported transfer that was shown for a moment
            // with another receiving account, made its 10 sent and 9 received into 10 and 10.
            if showsOneAmount(in: snapshot) {
                counterAmount = Keypad()
                oneAmountIsTyped = true
            }
        }
    }

    /// Swaps the two accounts of a transfer. The amounts trade places with them only when
    /// each side has its own. A transfer with one amount keeps it.
    public mutating func swapAccounts(in snapshot: LedgerSnapshot) {
        guard kind == .transfer else { return }
        let hasTwoAmounts = needsCounterAmount(in: snapshot)
        (accountID, counterAccountID) = (counterAccountID, accountID)
        if hasTwoAmounts {
            (amount, counterAmount) = (counterAmount, amount)
            (amountCurrency, counterAmountCurrency) = (counterAmountCurrency, amountCurrency)
            (amountAccountID, counterAmountAccountID) = (counterAmountAccountID, amountAccountID)
        }
    }

    /// The command payload for Save. Throws the first thing still missing. Whether an amount
    /// is acceptable is the ledger's call: it wants more than zero for a new movement and
    /// keeps a zero that an imported entry already holds. An amount entered in a currency
    /// its account no longer has is refused here, whichever snapshot the caller passes.
    ///
    /// An edit is refused too once `snapshot` no longer holds the entry, or holds a later
    /// revision of it than the form was filled in from. The ledger makes the same check
    /// against the file when the command arrives.
    public func draft(in snapshot: LedgerSnapshot) throws -> EntryDraft {
        if let entryID {
            guard let entry = snapshot.entry(entryID) else { throw LedgerError.unknownEntry }
            guard entry.revision == entryRevision else { throw LedgerError.entryChanged }
        }
        guard let accountID else { throw LedgerError.unknownAccount }
        guard !hasStaleAmounts(in: snapshot) else { throw LedgerError.currencyChanged }
        var draft = EntryDraft(kind: kind, day: day, accountID: accountID, amount: .zero, note: note)
        switch kind {
        case .adjustment:
            guard let adjustmentAmount else { throw LedgerError.nothingToAdjust }
            draft.amount = adjustmentAmount
        case .income, .expense:
            guard let value = amount.value else { throw LedgerError.amountNotPositive }
            guard let categoryID else { throw LedgerError.categoryRequired }
            draft.amount = value
            draft.categoryID = categoryID
        case .transfer:
            guard let value = amount.value else { throw LedgerError.amountNotPositive }
            guard let counterAccountID else { throw LedgerError.unknownAccount }
            draft.amount = value
            draft.counterAccountID = counterAccountID
            if needsCounterAmount(in: snapshot) {
                guard let received = counterAmount.value else { throw LedgerError.counterAmountRequired }
                draft.counterAmount = received
            }
        }
        _ = try snapshot.resolve(draft, replacing: entryID.flatMap(snapshot.entry))
        return draft
    }

    /// Why Save is unavailable, or nil when the form is complete.
    public func problem(in snapshot: LedgerSnapshot) -> String? {
        do {
            _ = try draft(in: snapshot)
            return nil
        } catch let error as LedgerError {
            if kind == .transfer, counterAccountID == nil { return "Choose the receiving account." }
            return error.errorDescription
        } catch {
            return error.localizedDescription
        }
    }
}

/// Why the entry sheet has no new entry to offer: the ledger has no account that takes one.
///
/// A new entry starts on an active account. With none, the form opened without an account
/// and with an empty account menu, took an amount and a note, and then refused every Save
/// with `That account no longer exists.` Every account is archived after the last one is
/// archived, and after an import of a file without closing balances. The sheet says so in
/// place of the picker and the form and points to where an account is added or restored. An
/// entry that is already stored is not a new one: it stays open for editing on its archived
/// account.
public enum EntryObstacle: Sendable, Equatable {
    /// The ledger has no accounts at all.
    case noAccounts
    /// Every account is archived, and an archived account takes no new entries.
    case allArchived

    /// What stands in the way of a new entry in `snapshot`, or nil while an account takes it.
    public init?(newEntryIn snapshot: LedgerSnapshot) {
        guard snapshot.activeAccounts.isEmpty else { return nil }
        self = snapshot.accounts.isEmpty ? .noAccounts : .allArchived
    }

    /// What stands in the way of the entry a sheet holds: `form` is nil while its category
    /// or account is still being picked. An entry that is stored already is held back by
    /// nothing.
    public init?(for form: EntryForm?, in snapshot: LedgerSnapshot) {
        guard form?.isNew ?? true else { return nil }
        self.init(newEntryIn: snapshot)
    }

    public var title: String {
        switch self {
        case .noAccounts: return "No accounts yet"
        case .allArchived: return "Every account is archived"
        }
    }

    public var message: String {
        switch self {
        case .noAccounts:
            return "An entry is recorded on an account. Add one on the Accounts tab, then record the entry."
        case .allArchived:
            return "An archived account takes no new entries. Restore one on the Accounts tab or add a new account there, then record the entry."
        }
    }
}

/// The Balance sheet between opening it and Save: the balance read off the real account and
/// the day it was true.
public struct BalanceForm: Sendable, Equatable {
    public let accountID: UUID
    public private(set) var day: LedgerDay
    /// What the field holds. It starts at the ledger's balance through `day`.
    ///
    /// A text field also writes back the text it was given, when it takes the focus for
    /// one. Only a different text is an edit.
    public var text: String {
        get { editedText ?? prefilled }
        set {
            if newValue != text {
                editedText = newValue
            }
        }
    }
    private var editedText: String?
    private var prefilled: String
    /// The currency the account had when the field was last brought in line with the ledger.
    /// A typed balance is an amount of it.
    private var currency: String?
    /// The default currency at that time. The adjustment a typed balance posts is valued in
    /// it as it is saved.
    private var reportingCurrency: String

    public init(accountID: UUID, day: LedgerDay, snapshot: LedgerSnapshot) {
        self.accountID = accountID
        self.day = day
        currency = snapshot.account(accountID)?.currency
        reportingCurrency = snapshot.reportingCurrency
        prefilled = BalanceForm.fieldText(snapshot.balance(of: accountID, through: day))
    }

    /// Moves to another day. Saving posts the difference from the balance through that day,
    /// so a field the user has not edited follows it, and saving it unchanged posts nothing.
    public mutating func setDay(_ day: LedgerDay, in snapshot: LedgerSnapshot) {
        self.day = day
        follow(snapshot)
    }

    /// Takes in a snapshot that replaced the one the field was filled in from. A field the
    /// user has not edited follows the balance, as it follows the day. A typed one stays,
    /// as long as the account still has the currency it was typed in and the ledger the
    /// default currency it had then.
    ///
    /// The store refuses a balance when either currency is one it has not read yet. Once
    /// the app has read the change, for a command that failed or one that had nothing to do
    /// with it, nothing stood in the way: 500 typed as dollars was saved as 500 yen, and
    /// 10 typed for a euro account under dollars was booked as an adjustment of 1 600 yen.
    /// So a typed balance is emptied here when its account reads in another currency, or
    /// the ledger reports in another one. Returns true when that happened, so the sheet
    /// can say why.
    @discardableResult
    public mutating func follow(_ snapshot: LedgerSnapshot) -> Bool {
        var emptied = false
        let current = snapshot.account(accountID)?.currency
        if current != currency || snapshot.reportingCurrency != reportingCurrency {
            currency = current
            reportingCurrency = snapshot.reportingCurrency
            if let typed = editedText, !typed.isEmpty {
                editedText = ""
                emptied = true
            }
        }
        if editedText == nil {
            prefilled = BalanceForm.fieldText(snapshot.balance(of: accountID, through: day))
        }
        return emptied
    }

    /// True once the user has changed the field, also back to what it started with. Until
    /// then the field repeats the ledger's own balance and says nothing about the real
    /// account. Save posts no correction from it: the ledger may have moved on since, and
    /// the difference would be an adjustment nobody asked for.
    public var isEdited: Bool { editedText != nil }

    /// The balance in the field, or nil while it does not hold a number.
    public var target: Amount? { Amount(typed: text) }

    private static func fieldText(_ amount: Amount) -> String {
        amount.text.replacingOccurrences(of: ".", with: AmountFormat.decimalSeparator)
    }
}
