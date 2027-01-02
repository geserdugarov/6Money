import Foundation
import LedgerCore
import Testing
@testable import LedgerPresentation

private let thin = AmountFormat.groupSeparator

private func typed(_ keys: String, into start: Keypad = Keypad()) -> Keypad {
    var keypad = start
    for character in keys {
        switch character {
        case "0"..."9": keypad.press(.digit(Int(String(character))!))
        case ".": keypad.press(.decimal)
        case "+": keypad.press(.operation(.add))
        case "-": keypad.press(.operation(.subtract))
        case "*": keypad.press(.operation(.multiply))
        case "/": keypad.press(.operation(.divide))
        case "=": keypad.press(.equals)
        case "<": keypad.press(.backspace)
        case "C": keypad.press(.clear)
        default: break
        }
    }
    return keypad
}

@Suite struct KeypadTests {
    @Test func typesDigitsWithLimits() {
        #expect(Keypad().display == "0")
        #expect(Keypad().value == nil)
        #expect(typed("1250.5").display == "1\(thin)250,5")
        #expect(typed("1250.5").value?.text == "1250.5")
        #expect(typed("0012").value?.text == "12")
        #expect(typed(".5").display == "0,5")
        #expect(typed("1.239").value?.text == "1.23")
        #expect(typed("1..2").value?.text == "1.2")
        #expect(typed("12.").display == "12,")
        #expect(typed("12.").value?.text == "12")
        #expect(typed("1234567890123456").value?.text == "123456789012")
    }

    @Test func calculates() {
        #expect(typed("12+30").display == "12 + 30")
        #expect(typed("12+30").value?.text == "42")
        #expect(typed("12+30=").display == "42")
        #expect(typed("100-30*2").value?.text == "140")
        #expect(typed("10/4=").value?.text == "2.5")
        #expect(typed("10/3=").value?.text == "3.33")
        #expect(typed("5-8=").display == "\(AmountFormat.minus)3")
        #expect(typed("5-8=").value?.isNegative == true)
        #expect(typed("7/0=").display == "7 ÷ 0")
        #expect(typed("7/0").value == nil)
        #expect(typed("+5").value?.text == "5")
        #expect(typed("8+").value?.text == "8")
        #expect(typed("8+=").display == "8")
    }

    /// Rounding each step to cents used to turn 1,23 × 0,5 × 2 into 1,24 and 1 ÷ 3 × 3 into 0,99.
    @Test func chainStaysExactUntilItEnds() {
        #expect(typed("1.23*0.5*2").value?.text == "1.23")
        #expect(typed("1.23*0.5*2=").display == "1,23")
        #expect(typed("1/3*3").value?.text == "1")
        #expect(typed("1/3*3=").display == "1")
        #expect(typed("2/3*3+1=").value?.text == "3")
        #expect(typed("100/7*7").value?.text == "100")

        // The field shows the amount so far in cents while the exact one is carried on.
        #expect(typed("1/3*").display == "0,33 \u{00D7}")
        #expect(typed("1/3*").value?.text == "0.33")
        #expect(typed("1.23*0.5*").display == "0,62 \u{00D7}")
        #expect(typed("1.23*0.5+").value?.text == "0.62")

        // A single operation still ends in cents, half away from zero.
        #expect(typed("1.23*0.5").value?.text == "0.62")
        #expect(typed("1.23*0.5=").display == "0,62")
        #expect(typed("0.01/3=").display == "0")

        // The equals key and erasing the operation both settle on the amount shown, so the
        // chain goes on from that.
        #expect(typed("1/3=*3=").value?.text == "0.99")
        #expect(typed("1/3*<*3=").value?.text == "0.99")
        #expect(typed("1/3*<").display == "0,33")
        #expect(typed("1/3*<").value?.text == "0.33")

        // A result too long for an amount is refused: the next operation and the equals key
        // leave the field as it is.
        let tooLong = "999\(thin)999\(thin)999\(thin)999 \u{00D7} 999\(thin)999\(thin)999\(thin)999"
        #expect(typed("999999999999*999999999999").value == nil)
        #expect(typed("999999999999*999999999999+").display == tooLong)
        #expect(typed("999999999999*999999999999=").display == tooLong)
    }

    /// 1 ÷ 12 × 1,5 is exactly 0,125. A quotient cut to a fixed number of digits made it
    /// 0,1249…, which the keypad showed and saved as 0,12.
    @Test func quotientIsNotRoundedBeforeTheNextOperation() {
        #expect(typed("1/12*1.5").value?.text == "0.13")
        #expect(typed("1/12*1.5=").display == "0,13")
        #expect(typed("1/12*1.5=").value?.text == "0.13")
        // Below zero the half goes away from zero as well.
        #expect(typed("0-1/12*1.5").value?.text == "-0.13")
        #expect(typed("0-1/12*1.5=").display == "\(AmountFormat.minus)0,13")
        // Divisions in a row, and a quotient that a later step brings to a half cent.
        #expect(typed("1/3/4*1.5").value?.text == "0.13")
        #expect(typed("5/12*1.5+0.37").value?.text == "1")
        #expect(typed("7/12*1.5=").display == "0,88")
        // The field still shows each step in cents.
        #expect(typed("1/12*").display == "0,08 \u{00D7}")
        #expect(typed("1/12*1.5").display == "0,08 \u{00D7} 1,5")
        // A division by zero leaves the field as it is and has no amount to save.
        #expect(typed("1/12/0*").display == "0,08 \u{00F7} 0")
        #expect(typed("1/12/0").value == nil)
    }

    @Test func erasesAndReplacesResults() {
        #expect(typed("12+3<").display == "12 +")
        #expect(typed("12+3<<").display == "12")
        #expect(typed("12<<").display == "0")
        #expect(typed("12<<<").isEmpty)
        #expect(typed("12+3C").isEmpty)
        // A digit after a result starts a new number. An operation continues from it.
        #expect(typed("2+3=7").value?.text == "7")
        #expect(typed("2+3=+7").value?.text == "12")
        #expect(typed("5-8=<").isEmpty)
    }

    @Test func loadedAmountStaysExactUntilEdited() throws {
        let stored = amount("12.3456789012345678901")
        #expect(Keypad(amount: stored).value == stored)
        #expect(typed("5", into: Keypad(amount: stored)).value?.text == "5")
        #expect(typed("+1", into: Keypad(amount: amount("2.5"))).value?.text == "3.5")
        #expect(typed("<", into: Keypad(amount: amount("2.5"))).display == "2,")
        // A calculation on a stored amount keeps that amount's digits.
        #expect(typed("+1=", into: Keypad(amount: stored)).value?.text == "13.3456789012345678901")
        #expect(typed("*2/2", into: Keypad(amount: stored)).value == stored)
        // A stored zero is an amount, not an empty field.
        #expect(Keypad(amount: .zero).value == .zero)
        #expect(Keypad(amount: .zero).display == "0")
    }
}

@Suite struct EntryFormTests {
    private let sample = Sample()

    @Test func newEntryPreselectsTheStarredAccount() throws {
        let snapshot = sample.snapshot
        var form = EntryForm(kind: .expense, snapshot: snapshot, today: sample.today, categoryID: sample.books.id)
        #expect(form.accountID == sample.envelope.id)
        #expect(form.day == sample.today)
        #expect(form.problem(in: snapshot) == "Enter an amount greater than zero.")

        form.press(.digit(7), in: snapshot)
        form.press(.decimal, in: snapshot)
        form.press(.digit(5), in: snapshot)
        form.note = "Atlas"
        #expect(form.problem(in: snapshot) == nil)
        let draft = try form.draft(in: snapshot)
        #expect(draft == EntryDraft(
            kind: .expense, day: sample.today, accountID: sample.envelope.id, amount: amount("7.5"),
            categoryID: sample.books.id, note: "Atlas"
        ))

        form.categoryID = sample.pay.id
        #expect(form.problem(in: snapshot) == "That category does not match the entry type.")
        form.categoryID = nil
        #expect(form.problem(in: snapshot) == "Choose a category.")
    }

    @Test func crossCurrencyTransferNeedsBothAmounts() throws {
        let snapshot = sample.snapshot
        var form = EntryForm(kind: .transfer, snapshot: snapshot, today: sample.today, accountID: sample.envelope.id)
        #expect(form.problem(in: snapshot) == "Choose the receiving account.")
        form.choose(counterAccount: sample.pocket.id, in: snapshot)
        #expect(form.needsCounterAmount(in: snapshot))
        form.press(.digit(1), in: snapshot)
        form.press(.digit(0), in: snapshot)
        #expect(form.problem(in: snapshot) == "Enter the amount the other account receives.")

        form.activeField = .counterAmount
        form.press(.digit(8), in: snapshot)
        let draft = try form.draft(in: snapshot)
        #expect(draft.amount.text == "10")
        #expect(draft.counterAmount?.text == "8")
        #expect(draft.counterAccountID == sample.pocket.id)

        form.swapAccounts(in: snapshot)
        let reversed = try form.draft(in: snapshot)
        #expect(reversed.accountID == sample.pocket.id)
        #expect(reversed.amount.text == "8")
        #expect(reversed.counterAmount?.text == "10")

        // Choosing the source as the destination moves the source, so the form never holds
        // one account twice. The ledger refuses such a draft from anywhere else.
        form.choose(counterAccount: sample.pocket.id, in: snapshot)
        #expect(form.accountID == sample.envelope.id)
        #expect(form.counterAccountID == sample.pocket.id)
        #expect(form.amount.isEmpty)
        #expect(throws: LedgerError.sameAccountTransfer) {
            try snapshot.resolve(EntryDraft(
                kind: .transfer, day: sample.today, accountID: sample.pocket.id, amount: amount("1"),
                counterAccountID: sample.pocket.id
            ))
        }
    }

    @Test func changingTheSourceCurrencyRequiresANewAmount() throws {
        let wallets = Wallets()
        let stored = Entry(
            id: UUID(), day: sample.today, sequence: 0, kind: .transfer,
            postings: [
                Posting(accountID: wallets.yen.id, amount: Amount(-750)),
                Posting(accountID: wallets.dollars.id, amount: Amount(5)),
            ], reportingAmount: .zero
        )
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: wallets.snapshot.accounts, entries: [stored]
        )
        var form = EntryForm(editing: stored, in: snapshot)
        form.choose(account: wallets.spareYen.id, in: snapshot)
        #expect(try form.draft(in: snapshot).amount == Amount(750))

        // A different dollar source collapses the two fields into one. The yen amount
        // must never become the amount of that dollar transfer.
        form.activeField = .counterAmount
        form.choose(account: wallets.spareDollars.id, in: snapshot)
        #expect(!form.needsCounterAmount(in: snapshot))
        #expect(form.activeField == .amount)
        #expect(form.amount.isEmpty)
        #expect(throws: LedgerError.amountNotPositive) { try form.draft(in: snapshot) }
        form.press(.digit(5), in: snapshot)
        let draft = try form.draft(in: snapshot)
        #expect(try snapshot.resolve(draft, replacing: stored).postings.map(\.amount) == [Amount(-5), Amount(5)])

        // The same rule applies when two fields become visible and to a non-transfer.
        form.choose(account: wallets.yen.id, in: snapshot)
        #expect(form.amount.isEmpty)
        #expect(form.counterAmount.value == Amount(5))
        var expense = EntryForm(
            kind: .expense, snapshot: snapshot, today: sample.today, accountID: wallets.dollars.id
        )
        expense.press(.digit(7), in: snapshot)
        expense.press(.operation(.add), in: snapshot)
        expense.choose(account: wallets.yen.id, in: snapshot)
        #expect(expense.amount == Keypad())
    }

    /// A transfer of 750 JPY that arrives as 5 USD is opened and sent from another dollar
    /// account instead. That empties the amount sent and leaves one field. Sent from the yen
    /// account again with nothing typed, the 5 USD were gone as well: the emptied field was
    /// handed to the receiving side, which had never changed.
    @Test func receivedAmountOutlivesASourceThatWasOnlyTriedOut() throws {
        let wallets = Wallets()
        let stored = Entry(
            id: UUID(), day: sample.today, sequence: 0, kind: .transfer,
            postings: [
                Posting(accountID: wallets.yen.id, amount: Amount(-750)),
                Posting(accountID: wallets.dollars.id, amount: Amount(5)),
            ], reportingAmount: .zero
        )
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: wallets.snapshot.accounts, entries: [stored]
        )
        var form = EntryForm(editing: stored, in: snapshot)
        form.choose(account: wallets.spareDollars.id, in: snapshot)
        #expect(!form.needsCounterAmount(in: snapshot))
        #expect(form.amount.isEmpty)
        form.choose(account: wallets.yen.id, in: snapshot)
        #expect(form.needsCounterAmount(in: snapshot))
        // The yen were emptied for the dollar account and are entered again. The dollars
        // that arrive are the ones the transfer stored.
        #expect(form.amount.isEmpty)
        #expect(form.counterAmount.value == Amount(5))
        for key in [Keypad.Key.digit(7), .digit(5), .digit(0)] {
            form.press(key, in: snapshot)
        }
        #expect(try snapshot.resolve(try form.draft(in: snapshot), replacing: stored).postings == stored.postings)

        // The same on the way through a third source, and for amounts typed into a new
        // transfer, where nothing is stored to fall back on.
        var twice = EntryForm(editing: stored, in: snapshot)
        twice.choose(account: wallets.spareDollars.id, in: snapshot)
        twice.choose(account: wallets.spareYen.id, in: snapshot)
        #expect(twice.amount.isEmpty)
        #expect(twice.counterAmount.value == Amount(5))
        var new = EntryForm(
            kind: .transfer, snapshot: snapshot, today: sample.today, accountID: wallets.yen.id,
            counterAccountID: wallets.dollars.id
        )
        new.press(.digit(9), in: snapshot)
        new.activeField = .counterAmount
        new.press(.digit(6), in: snapshot)
        new.choose(account: wallets.spareDollars.id, in: snapshot)
        new.choose(account: wallets.yen.id, in: snapshot)
        #expect(new.amount.isEmpty)
        #expect(new.counterAmount.value == Amount(6))

        // A key typed into the one field is a new amount for both sides, and the 5 go.
        // Emptied again with the keys, the field leaves nothing to be received.
        var retyped = EntryForm(editing: stored, in: snapshot)
        retyped.choose(account: wallets.spareDollars.id, in: snapshot)
        retyped.press(.digit(7), in: snapshot)
        var erased = retyped
        retyped.choose(account: wallets.yen.id, in: snapshot)
        #expect(retyped.counterAmount.value == Amount(7))
        erased.press(.backspace, in: snapshot)
        #expect(erased.amount.isEmpty)
        erased.choose(account: wallets.yen.id, in: snapshot)
        #expect(erased.counterAmount.isEmpty)
        #expect(erased.problem(in: snapshot) != nil)
    }

    /// Editing a 5 USD transfer and picking a JPY destination used to save 5 JPY as received.
    @Test func receivedAmountDoesNotMoveToAnotherCurrency() throws {
        let wallets = Wallets()
        let snapshot = wallets.snapshot
        var form = EntryForm(editing: try #require(snapshot.entry(wallets.transferID)), in: snapshot)
        #expect(!form.needsCounterAmount(in: snapshot))
        #expect(form.counterAmount.value?.text == "5")

        // Another account in the same currency keeps the transfer as it is.
        form.choose(counterAccount: wallets.spareDollars.id, in: snapshot)
        #expect(form.counterAmount.value?.text == "5")
        #expect(try form.draft(in: snapshot).counterAmount == nil)

        // A yen account receives yen, and nobody has said how many.
        form.choose(counterAccount: wallets.yen.id, in: snapshot)
        #expect(form.needsCounterAmount(in: snapshot))
        #expect(form.counterAmount.isEmpty)
        #expect(form.amount.value?.text == "5")
        #expect(form.problem(in: snapshot) == "Enter the amount the other account receives.")

        form.activeField = .counterAmount
        for key in [Keypad.Key.digit(7), .digit(5), .digit(0)] {
            form.press(key, in: snapshot)
        }
        #expect(try form.draft(in: snapshot).counterAmount?.text == "750")

        // The typed amount stays with its currency: on to another yen account, and through a
        // swap, where each side keeps its own.
        form.choose(counterAccount: wallets.spareYen.id, in: snapshot)
        #expect(form.counterAmount.value?.text == "750")
        form.swapAccounts(in: snapshot)
        #expect(form.accountID == wallets.spareYen.id)
        #expect(form.amount.value?.text == "750")
        #expect(form.counterAmount.value?.text == "5")
        form.choose(account: wallets.dollars.id, in: snapshot)
        #expect(form.accountID == wallets.dollars.id)
        #expect(form.counterAccountID == wallets.spareYen.id)
        #expect(form.amount.value?.text == "5")
        #expect(form.counterAmount.value?.text == "750")

        // Back to a dollar destination, the yen do not turn into dollars either.
        form.choose(counterAccount: wallets.spareDollars.id, in: snapshot)
        #expect(form.counterAmount.isEmpty)
        let draft = try form.draft(in: snapshot)
        #expect(draft.counterAmount == nil)
        #expect(try snapshot.resolve(draft, replacing: snapshot.entry(wallets.transferID)).postings.map(\.amount.text) == ["-5", "5"])
    }

    /// 750 typed as yen used to be saved as 750 dollars: another writer changed the unused
    /// account's currency, and a refresh for an unrelated command handed the open form the
    /// new snapshot, which it read the currency from at Save.
    @Test func typedAmountStaysInTheCurrencyItWasEnteredIn() throws {
        let wallets = Wallets()
        // `#expect` cannot call a mutating method, so the answer is taken first.
        var dropped: Bool
        let before = wallets.snapshot
        let after = wallets.snapshot(moving: wallets.spareYen.id, to: "USD")
        var form = EntryForm(
            kind: .expense, snapshot: before, today: sample.today, accountID: wallets.spareYen.id,
            categoryID: wallets.food.id
        )
        for key in [Keypad.Key.digit(7), .digit(5), .digit(0)] {
            form.press(key, in: before)
        }
        #expect(try form.draft(in: before).amount == Amount(750))

        // Against the new snapshot the yen amount is not an amount of that account any more.
        #expect(form.hasStaleAmounts(in: after))
        #expect(throws: LedgerError.currencyChanged) { try form.draft(in: after) }
        #expect(form.problem(in: after) == LedgerError.currencyChanged.errorDescription)
        #expect(!form.hasStaleAmounts(in: before))

        // A key does not add digits to it either.
        var typing = form
        typing.press(.digit(2), in: after)
        #expect(typing.amount.value == Amount(2))
        #expect(try typing.draft(in: after).amount == Amount(2))

        // The screen empties it once, says so, and takes a new amount in the new currency.
        dropped = form.dropStaleAmounts(in: after)
        #expect(dropped)
        #expect(form.amount.isEmpty)
        #expect(form.activeField == .amount)
        #expect(!form.hasStaleAmounts(in: after))
        dropped = form.dropStaleAmounts(in: after)
        #expect(!dropped)
        #expect(throws: LedgerError.amountNotPositive) { try form.draft(in: after) }
        form.press(.digit(5), in: after)
        #expect(try form.draft(in: after).amount == Amount(5))
        dropped = form.dropStaleAmounts(in: after)
        #expect(!dropped)
        #expect(form.amount.value == Amount(5))

        // An amount on an account that kept its currency is left alone.
        var untouched = EntryForm(
            kind: .expense, snapshot: before, today: sample.today, accountID: wallets.dollars.id,
            categoryID: wallets.food.id
        )
        untouched.press(.digit(5), in: before)
        #expect(!untouched.hasStaleAmounts(in: after))
        dropped = untouched.dropStaleAmounts(in: after)
        #expect(!dropped)
        #expect(try untouched.draft(in: after).amount == Amount(5))

        // An account that is gone has no currency for the amount to be in.
        let without = LedgerSnapshot(
            ledgerID: before.ledgerID, reportingCurrency: "USD",
            accounts: before.accounts.filter { $0.id != wallets.spareYen.id }, categories: before.categories,
            entries: before.entries, rates: before.rates
        )
        var orphan = EntryForm(
            kind: .expense, snapshot: before, today: sample.today, accountID: wallets.spareYen.id,
            categoryID: wallets.food.id
        )
        orphan.press(.digit(5), in: before)
        #expect(throws: LedgerError.currencyChanged) { try orphan.draft(in: without) }
        dropped = orphan.dropStaleAmounts(in: without)
        #expect(dropped)
    }

    /// Each side of a transfer keeps to its own currency, and an amount that was loaded
    /// from a stored entry counts as entered in the currency it was loaded in.
    @Test func transferAmountsFollowTheCurrencyOfTheirOwnSide() throws {
        let wallets = Wallets()
        // `#expect` cannot call a mutating method, so the answer is taken first.
        var dropped: Bool
        let before = wallets.snapshot
        let after = wallets.snapshot(moving: wallets.spareYen.id, to: "USD")
        var form = EntryForm(
            kind: .transfer, snapshot: before, today: sample.today, accountID: wallets.dollars.id,
            counterAccountID: wallets.spareYen.id
        )
        form.press(.digit(5), in: before)
        form.activeField = .counterAmount
        for key in [Keypad.Key.digit(7), .digit(5), .digit(0)] {
            form.press(key, in: before)
        }
        #expect(try form.draft(in: before).counterAmount == Amount(750))

        // The receiving account now holds dollars. 750 yen are not 750 dollars.
        #expect(form.hasStaleAmounts(in: after))
        #expect(throws: LedgerError.currencyChanged) { try form.draft(in: after) }
        dropped = form.dropStaleAmounts(in: after)
        #expect(dropped)
        #expect(form.amount.value == Amount(5))
        #expect(form.counterAmount.isEmpty)
        #expect(form.activeField == .amount)
        // It is now a transfer within one currency, which needs the one amount that is left.
        #expect(!form.needsCounterAmount(in: after))
        let draft = try form.draft(in: after)
        #expect(try after.resolve(draft).postings.map(\.amount.text) == ["-5", "5"])

        // The other way round, one amount turns into a transfer that needs two. The dollars
        // sent stay, and nothing is received until someone says how much.
        let split = wallets.snapshot(moving: wallets.spareDollars.id, to: "JPY")
        var even = EntryForm(
            kind: .transfer, snapshot: before, today: sample.today, accountID: wallets.dollars.id,
            counterAccountID: wallets.spareDollars.id
        )
        even.press(.digit(5), in: before)
        // The form showed no field for yen, so it is not saved as it stands. Nothing it
        // holds is emptied, and it then asks for what arrives.
        #expect(even.hasStaleAmounts(in: split))
        #expect(throws: LedgerError.currencyChanged) { try even.draft(in: split) }
        dropped = even.dropStaleAmounts(in: split)
        #expect(!dropped)
        #expect(!even.hasStaleAmounts(in: split))
        #expect(even.amount.value == Amount(5))
        #expect(throws: LedgerError.counterAmountRequired) { try even.draft(in: split) }

        // A stored transfer opened for editing: its received 5 was loaded as dollars.
        var stored = EntryForm(editing: try #require(before.entry(wallets.transferID)), in: before)
        #expect(stored.hasStaleAmounts(in: split))
        #expect(throws: LedgerError.currencyChanged) { try stored.draft(in: split) }
        dropped = stored.dropStaleAmounts(in: split)
        #expect(dropped)
        #expect(stored.amount.value == Amount(5))
        #expect(stored.counterAmount.isEmpty)

        // After a Save the ledger refused, both amounts go and the new currencies are taken.
        var refused = EntryForm(editing: try #require(before.entry(wallets.transferID)), in: before)
        refused.activeField = .counterAmount
        refused.clearAmounts(in: split)
        #expect(refused.amount.isEmpty)
        #expect(refused.counterAmount.isEmpty)
        #expect(refused.activeField == .amount)
        #expect(!refused.hasStaleAmounts(in: split))
        dropped = refused.dropStaleAmounts(in: split)
        #expect(!dropped)
    }

    /// 9 USD are sent to a yen account and nothing is entered as received, so Save refuses.
    /// Another writer then makes the unused yen account a dollar one. Save reads the file
    /// after a refusal and checks the form once more, and the same form was by then a whole
    /// transfer of 9 USD that no screen had shown: the empty field did not count as an
    /// amount in the earlier currency, and the transfer was booked at that tap.
    @Test func emptyReceivedFieldDoesNotFollowItsAccountIntoAnotherCurrency() throws {
        let wallets = Wallets()
        var dropped: Bool
        let before = wallets.snapshot
        let after = wallets.snapshot(moving: wallets.spareYen.id, to: "USD")
        var form = EntryForm(
            kind: .transfer, snapshot: before, today: sample.today, accountID: wallets.dollars.id,
            counterAccountID: wallets.spareYen.id
        )
        form.press(.digit(9), in: before)
        #expect(form.needsCounterAmount(in: before))
        #expect(form.counterAmount.isEmpty)
        #expect(!form.hasStaleAmounts(in: before))
        #expect(throws: LedgerError.counterAmountRequired) { try form.draft(in: before) }

        // The form as it was at the tap, against the ledger as it is by now.
        #expect(!form.needsCounterAmount(in: after))
        #expect(form.hasStaleAmounts(in: after))
        #expect(throws: LedgerError.currencyChanged) { try form.draft(in: after) }
        #expect(form.problem(in: after) == LedgerError.currencyChanged.errorDescription)

        // The screen empties the amounts after that refusal, as after one from the store,
        // and the transfer is entered again as one amount in dollars.
        var refused = form
        refused.clearAmounts(in: after)
        #expect(!refused.hasStaleAmounts(in: after))
        #expect(throws: LedgerError.amountNotPositive) { try refused.draft(in: after) }
        refused.press(.digit(9), in: after)
        let again = try refused.draft(in: after)
        #expect(again.counterAmount == nil)
        #expect(try after.resolve(again).postings.map(\.amount.text) == ["-9", "9"])

        // A form that was shown in the new currencies first is saved as it is shown: the
        // sent dollars stay, nothing was emptied, and Save is then a second tap.
        dropped = form.dropStaleAmounts(in: after)
        #expect(!dropped)
        #expect(form.amount.value == Amount(9))
        #expect(!form.hasStaleAmounts(in: after))
        #expect(try after.resolve(try form.draft(in: after)).postings.map(\.amount.text) == ["-9", "9"])

        // The source's currency is looked at as before: a filled amount counts, and an
        // empty one saves nothing whatever it is in.
        let moved = wallets.snapshot(moving: wallets.dollars.id, to: "JPY")
        var received = EntryForm(
            kind: .transfer, snapshot: before, today: sample.today, accountID: wallets.dollars.id,
            counterAccountID: wallets.spareYen.id
        )
        received.activeField = .counterAmount
        received.press(.digit(7), in: before)
        #expect(!received.hasStaleAmounts(in: moved))
        #expect(throws: LedgerError.amountNotPositive) { try received.draft(in: moved) }

        // No receiving account yet: there is no field whose currency could have changed.
        let open = EntryForm(kind: .transfer, snapshot: before, today: sample.today, accountID: wallets.dollars.id)
        #expect(open.counterAccountID == nil)
        #expect(!open.hasStaleAmounts(in: after))
        #expect(open.problem(in: after) == "Choose the receiving account.")
    }

    /// An adjustment's amount was never typed, so there is nothing to type again. It is
    /// neither emptied nor saved into the new currency.
    @Test func adjustmentIsNotSavedIntoAnotherCurrency() throws {
        let wallets = Wallets()
        let adjustment = Entry(
            id: UUID(), day: sample.today, sequence: 0, kind: .adjustment,
            postings: [Posting(accountID: wallets.spareYen.id, amount: Amount(750))],
            reportingAmount: amount("5.025"), origin: .manual
        )
        func snapshot(_ currency: String) -> LedgerSnapshot {
            let base = wallets.snapshot(moving: wallets.spareYen.id, to: currency)
            return LedgerSnapshot(
                ledgerID: base.ledgerID, reportingCurrency: "USD", accounts: base.accounts,
                categories: base.categories, entries: [adjustment], rates: base.rates
            )
        }
        var form = EntryForm(editing: adjustment, in: snapshot("JPY"))
        form.note = "counted"
        #expect(try form.draft(in: snapshot("JPY")).amount == Amount(750))
        #expect(throws: LedgerError.currencyChanged) { try form.draft(in: snapshot("USD")) }
        let dropped = form.dropStaleAmounts(in: snapshot("USD"))
        #expect(!dropped)
        form.clearAmounts(in: snapshot("USD"))
        #expect(form.amount.value == Amount(750))
        #expect(throws: LedgerError.currencyChanged) { try form.draft(in: snapshot("USD")) }
    }

    /// An import can hold a zero amount. The form shows it and saves around it, and still asks
    /// for a real amount once the movement itself changes.
    @Test func importedZeroSurvivesAChangeOfDayAndNote() throws {
        let wallets = Wallets()
        let snapshot = wallets.snapshot
        let stored = try #require(snapshot.entry(wallets.zeroCreditID))
        var form = EntryForm(editing: stored, in: snapshot)
        #expect(form.needsCounterAmount(in: snapshot))
        #expect(form.amount.value?.text == "2")
        #expect(form.counterAmount.value == .zero)
        form.day = day("2024-03-05")
        form.note = "returned"
        #expect(form.problem(in: snapshot) == nil)
        let resolved = try snapshot.resolve(try form.draft(in: snapshot), replacing: stored)
        #expect(resolved.postings == stored.postings)
        #expect(resolved.day == day("2024-03-05"))
        #expect(resolved.note == "returned")

        // A new sent amount is a new movement, and nothing is received yet.
        form.press(.digit(3), in: snapshot)
        #expect(form.problem(in: snapshot) == "Enter the amount the other account receives.")

        // The same for an expense of zero.
        let expense = try #require(snapshot.entry(wallets.zeroExpenseID))
        var expenseForm = EntryForm(editing: expense, in: snapshot)
        #expect(expenseForm.amount.display == "0")
        expenseForm.note = "sample"
        #expect(try snapshot.resolve(try expenseForm.draft(in: snapshot), replacing: expense).postings == expense.postings)
        expenseForm.choose(account: wallets.spareDollars.id, in: snapshot)
        #expect(expenseForm.problem(in: snapshot) == "Enter an amount greater than zero.")

        // A zero typed into a new entry is still refused.
        var new = EntryForm(kind: .expense, snapshot: snapshot, today: day("2024-03-05"), categoryID: wallets.food.id)
        new.press(.digit(0), in: snapshot)
        #expect(new.problem(in: snapshot) == "Enter an amount greater than zero.")
    }

    @Test func archivedAccountKeepsItsEntriesAndTakesNoNewOnes() throws {
        let wallets = Wallets()
        let snapshot = wallets.snapshot
        let stored = try #require(snapshot.entry(wallets.archivedExpenseID))
        var draft = EntryDraft(
            kind: .expense, day: day("2024-03-01"), accountID: wallets.closed.id, amount: amount("4"),
            categoryID: wallets.food.id
        )
        #expect(throws: LedgerError.accountArchived) { try snapshot.resolve(draft) }
        #expect(throws: LedgerError.accountArchived) {
            try snapshot.resolve(EntryDraft(
                kind: .transfer, day: day("2024-03-01"), accountID: wallets.dollars.id, amount: amount("4"),
                counterAccountID: wallets.closed.id
            ))
        }
        #expect(throws: LedgerError.accountArchived) {
            try snapshot.resolve(EntryDraft(kind: .adjustment, day: day("2024-03-01"), accountID: wallets.closed.id, amount: amount("4")))
        }
        // An entry from before can change its amount, day, and note, and can leave.
        #expect(try snapshot.resolve(draft, replacing: stored).postings.map(\.amount.text) == ["-4"])
        draft.accountID = wallets.dollars.id
        #expect(try snapshot.resolve(draft, replacing: stored).postings.map(\.accountID) == [wallets.dollars.id])
        // An entry from elsewhere cannot move in.
        let elsewhere = try #require(snapshot.entry(wallets.zeroExpenseID))
        draft.accountID = wallets.closed.id
        #expect(throws: LedgerError.accountArchived) { try snapshot.resolve(draft, replacing: elsewhere) }
    }

    @Test func sameCurrencyTransferUsesOneAmount() throws {
        let jars = Jars()
        let snapshot = jars.snapshot
        var form = EntryForm(
            kind: .transfer, snapshot: snapshot, today: sample.today, accountID: jars.first.id,
            counterAccountID: jars.third.id
        )
        #expect(!form.needsCounterAmount(in: snapshot))
        form.activeField = .counterAmount
        form.press(.digit(4), in: snapshot)
        #expect(form.activeField == .amount)
        #expect(try form.draft(in: snapshot).amount.text == "4")
        #expect(try form.draft(in: snapshot).counterAmount == nil)
    }

    /// A 100 USD transfer between two dollar accounts was opened and 250 typed over it. The
    /// received amount is out of sight there and kept the 100. With the source moved to a
    /// euro account the second field came back holding 100 USD, and Save took it.
    @Test func receivedAmountFollowsTheSingleAmountOfATransfer() throws {
        let dollars = Account(id: UUID(), name: "Dollars", currency: "USD", icon: "bag", color: "green", position: 0)
        let spare = Account(id: UUID(), name: "Spare dollars", currency: "USD", icon: "bag", color: "blue", position: 1)
        let third = Account(id: UUID(), name: "Third dollars", currency: "USD", icon: "bag", color: "teal", position: 2)
        let euros = Account(id: UUID(), name: "Euros", currency: "EUR", icon: "bag", color: "red", position: 3)
        func transfer(_ sent: String, _ received: String, to account: Account, _ sequence: Int) -> Entry {
            Entry(
                id: UUID(), day: sample.today, sequence: sequence, kind: .transfer,
                postings: [Posting(accountID: dollars.id, amount: amount("-" + sent)), Posting(accountID: account.id, amount: amount(received))],
                reportingAmount: .zero
            )
        }
        let stored = transfer("100", "100", to: spare, 1)
        let split = transfer("10", "9", to: spare, 0)
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [dollars, spare, third, euros], entries: [stored, split]
        )
        func keys(_ text: String, into form: inout EntryForm) {
            form.press(.clear, in: snapshot)
            for digit in text {
                form.press(.digit(Int(String(digit))!), in: snapshot)
            }
        }

        var form = EntryForm(editing: stored, in: snapshot)
        #expect(!form.needsCounterAmount(in: snapshot))
        keys("250", into: &form)
        #expect(form.amount.value?.text == "250")
        form.choose(account: euros.id, in: snapshot)
        // Two fields now: the euros sent are still to be entered, and the dollars received
        // are the 250 that were typed.
        #expect(form.needsCounterAmount(in: snapshot))
        #expect(form.amount.isEmpty)
        #expect(form.counterAmount.value?.text == "250")
        #expect(throws: LedgerError.amountNotPositive) { try form.draft(in: snapshot) }
        keys("230", into: &form)
        let draft = try form.draft(in: snapshot)
        #expect(draft.amount.text == "230")
        #expect(draft.counterAmount?.text == "250")
        #expect(try snapshot.resolve(draft, replacing: stored).postings.map(\.amount.text) == ["-230", "250"])

        // Emptied, the single amount leaves nothing behind to be received either.
        var emptied = EntryForm(editing: stored, in: snapshot)
        emptied.press(.clear, in: snapshot)
        emptied.choose(account: euros.id, in: snapshot)
        #expect(emptied.amount.isEmpty)
        #expect(emptied.counterAmount.isEmpty)
        #expect(emptied.problem(in: snapshot) != nil)

        // Opened and left as it is, the transfer still holds what it stored on both sides.
        var untouched = EntryForm(editing: stored, in: snapshot)
        untouched.choose(account: euros.id, in: snapshot)
        #expect(untouched.counterAmount.value?.text == "100")

        // A new transfer: the amount was typed before the receiving account was chosen.
        var new = EntryForm(kind: .transfer, snapshot: snapshot, today: sample.today, accountID: dollars.id)
        keys("40", into: &new)
        new.choose(counterAccount: spare.id, in: snapshot)
        #expect(!new.needsCounterAmount(in: snapshot))
        new.choose(account: euros.id, in: snapshot)
        #expect(new.amount.isEmpty)
        #expect(new.counterAmount.value?.text == "40")

        // A transfer stored with two amounts, 10 sent and 9 received, shows one amount once
        // it is sent on to a third account. Back between its own accounts, unchanged, it
        // is the stored transfer again.
        var moved = EntryForm(editing: split, in: snapshot)
        #expect(moved.needsCounterAmount(in: snapshot))
        moved.choose(counterAccount: third.id, in: snapshot)
        #expect(!moved.needsCounterAmount(in: snapshot))
        moved.choose(counterAccount: spare.id, in: snapshot)
        #expect(moved.amount.value?.text == "10")
        #expect(moved.counterAmount.value?.text == "9")
        #expect(try snapshot.resolve(try moved.draft(in: snapshot), replacing: split).postings == split.postings)
        // The one amount shown beside the third account is 10. A source in another currency
        // leaves that 10 to be received, not the 9 that is out of sight.
        moved.choose(counterAccount: third.id, in: snapshot)
        moved.choose(account: euros.id, in: snapshot)
        #expect(moved.counterAmount.value?.text == "10")
        // An amount typed beside the third account replaces both, here as well.
        var retyped = EntryForm(editing: split, in: snapshot)
        retyped.choose(counterAccount: third.id, in: snapshot)
        keys("25", into: &retyped)
        retyped.choose(counterAccount: spare.id, in: snapshot)
        #expect(retyped.amount.value?.text == "25")
        #expect(retyped.counterAmount.value?.text == "25")

        // Between two currencies each field keeps its own amount, as before.
        var apart = EntryForm(kind: .transfer, snapshot: snapshot, today: sample.today, accountID: euros.id, counterAccountID: dollars.id)
        keys("7", into: &apart)
        #expect(apart.counterAmount.isEmpty)
    }

    @Test func reversingASameCurrencyTransferKeepsItsAmount() throws {
        let jars = Jars()
        let snapshot = jars.snapshot
        var form = EntryForm(
            kind: .transfer, snapshot: snapshot, today: sample.today, accountID: jars.first.id,
            counterAccountID: jars.third.id
        )
        form.press(.digit(5), in: snapshot)
        form.swapAccounts(in: snapshot)
        #expect(form.accountID == jars.third.id)
        #expect(form.counterAccountID == jars.first.id)
        #expect(form.amount.value?.text == "5")
        #expect(try form.draft(in: snapshot).amount.text == "5")

        // An edited transfer loads both sides. A retyped amount survives the swap, and the
        // amount it replaced does not come back.
        var editing = EntryForm(editing: try #require(snapshot.entry(jars.evenTransferID)), in: snapshot)
        #expect(!editing.needsCounterAmount(in: snapshot))
        editing.press(.digit(7), in: snapshot)
        editing.swapAccounts(in: snapshot)
        let reversed = try editing.draft(in: snapshot)
        #expect(reversed.accountID == jars.third.id)
        #expect(reversed.amount.text == "7")
        #expect(reversed.counterAmount == nil)
    }

    @Test func transferWithTwoAmountsInOneCurrencyShowsAndKeepsBoth() throws {
        let jars = Jars()
        let snapshot = jars.snapshot
        let stored = try #require(snapshot.entry(jars.splitTransferID))
        var form = EntryForm(editing: stored, in: snapshot)
        #expect(form.needsCounterAmount(in: snapshot))
        #expect(form.amount.value?.text == "10")
        #expect(form.counterAmount.value?.text == "9")

        // Saving with only the note changed leaves both postings as they were.
        form.note = "fee taken"
        let draft = try form.draft(in: snapshot)
        #expect(draft.counterAmount?.text == "9")
        #expect(try snapshot.resolve(draft, replacing: stored).postings == stored.postings)

        // The same holds for a caller that sends no second amount.
        var bare = draft
        bare.counterAmount = nil
        #expect(try snapshot.resolve(bare, replacing: stored).postings == stored.postings)
        // A changed amount is a new movement, credited in full.
        bare.amount = amount("20")
        #expect(try snapshot.resolve(bare, replacing: stored).postings.map(\.amount.text) == ["-20", "20"])

        // Reversed, each side keeps its own amount. Sent elsewhere, one amount is enough.
        form.swapAccounts(in: snapshot)
        #expect(form.amount.value?.text == "9")
        #expect(form.counterAmount.value?.text == "10")
        // The ledger takes the two amounts the form shows, on the same condition.
        let reversed = try form.draft(in: snapshot)
        #expect(try snapshot.resolve(reversed, replacing: stored).postings.map(\.amount.text) == ["-9", "10"])
        #expect(throws: LedgerError.transferAmountsDiffer) { try snapshot.resolve(reversed) }
        form.choose(account: jars.third.id, in: snapshot)
        #expect(form.accountID == jars.third.id)
        #expect(!form.needsCounterAmount(in: snapshot))
        let moved = try form.draft(in: snapshot)
        #expect(moved.counterAmount == nil)
        #expect(try snapshot.resolve(moved, replacing: stored).postings.map(\.amount.text) == ["-9", "9"])
    }

    /// An imported transfer sends 10 from the first jar and 9 arrive in the second. Chosen as
    /// the source, the second jar sends the 9 and the first receives the 10. By way of the
    /// third jar the same transfer came out as 10 sent and 9 received: the 9 was out of
    /// sight while the accounts were turned around, and came back on the receiving side.
    @Test func splitTransferAmountsStayWithTheirAccountsByWayOfAThirdOne() throws {
        let jars = Jars()
        let snapshot = jars.snapshot
        let stored = try #require(snapshot.entry(jars.splitTransferID))
        func amounts(_ form: EntryForm) -> [String?] {
            [form.amount.value?.text, form.counterAmount.value?.text]
        }
        func opened() -> EntryForm {
            EntryForm(editing: stored, in: snapshot)
        }
        /// The form ends on the stored transfer turned around, with each jar's own amount.
        func expectReversed(_ form: EntryForm, _ sent: String = "9", _ received: String = "10") throws {
            #expect(form.accountID == jars.second.id)
            #expect(form.counterAccountID == jars.first.id)
            #expect(form.needsCounterAmount(in: snapshot))
            #expect(amounts(form) == [sent, received])
            let postings = try snapshot.resolve(try form.draft(in: snapshot), replacing: stored).postings
            #expect(postings == [
                Posting(accountID: jars.second.id, amount: amount("-" + sent)),
                Posting(accountID: jars.first.id, amount: amount(received)),
            ])
        }

        // In one step.
        var direct = opened()
        direct.choose(account: jars.second.id, in: snapshot)
        try expectReversed(direct)

        // The third jar as the source, then the second, then the first to receive.
        var around = opened()
        around.choose(account: jars.third.id, in: snapshot)
        #expect(!around.needsCounterAmount(in: snapshot))
        #expect(around.amount.value?.text == "10")
        around.choose(account: jars.second.id, in: snapshot)
        #expect(around.accountID == jars.second.id)
        #expect(around.counterAccountID == jars.third.id)
        around.choose(counterAccount: jars.first.id, in: snapshot)
        try expectReversed(around)
        // Turned around once more, it is the stored transfer.
        around.swapAccounts(in: snapshot)
        #expect(amounts(around) == ["10", "9"])
        #expect(try snapshot.resolve(try around.draft(in: snapshot), replacing: stored).postings == stored.postings)

        // The third jar to receive, the transfer turned around there, then the second as
        // the source.
        var across = opened()
        across.choose(counterAccount: jars.third.id, in: snapshot)
        across.swapAccounts(in: snapshot)
        #expect(across.accountID == jars.third.id)
        across.choose(account: jars.second.id, in: snapshot)
        try expectReversed(across)

        // The third jar on each side in turn.
        var twice = opened()
        twice.choose(account: jars.third.id, in: snapshot)
        twice.choose(counterAccount: jars.first.id, in: snapshot)
        #expect(!twice.needsCounterAmount(in: snapshot))
        twice.choose(account: jars.second.id, in: snapshot)
        try expectReversed(twice)

        // The first jar picked to receive: the second is the first other account, and takes
        // its place as the source.
        var picked = opened()
        picked.choose(counterAccount: jars.first.id, in: snapshot)
        try expectReversed(picked)

        // Sent from the third jar and then from the first again, nothing was turned around.
        var back = opened()
        back.choose(account: jars.third.id, in: snapshot)
        back.choose(account: jars.first.id, in: snapshot)
        #expect(amounts(back) == ["10", "9"])
        #expect(try snapshot.resolve(try back.draft(in: snapshot), replacing: stored).postings == stored.postings)

        // An amount typed for one jar stays with that jar too: 12 from the first, 9 into
        // the second.
        var retyped = opened()
        retyped.press(.clear, in: snapshot)
        retyped.press(.digit(1), in: snapshot)
        retyped.press(.digit(2), in: snapshot)
        #expect(amounts(retyped) == ["12", "9"])
        retyped.choose(account: jars.third.id, in: snapshot)
        retyped.choose(account: jars.second.id, in: snapshot)
        retyped.choose(counterAccount: jars.first.id, in: snapshot)
        try expectReversed(retyped, "9", "12")

        // An amount typed while one is shown replaces both, as before.
        var single = opened()
        single.choose(account: jars.third.id, in: snapshot)
        single.press(.clear, in: snapshot)
        single.press(.digit(7), in: snapshot)
        single.choose(account: jars.second.id, in: snapshot)
        single.choose(counterAccount: jars.first.id, in: snapshot)
        #expect(amounts(single) == ["7", "7"])
    }

    /// An imported transfer sends 10 from the first jar and 9 arrive in the second. With the
    /// third jar chosen to receive for a moment, the form shows one amount. The equals key
    /// has no operation to work out there and changes nothing, and it still counted as a
    /// key typed into that amount: the 9 held out of sight was dropped, the first choice
    /// came back as 10 sent and 10 received, and Save stored that.
    @Test func keyTheKeypadDoesNotTakeLeavesTheHeldAmount() throws {
        let jars = Jars()
        let snapshot = jars.snapshot
        let stored = try #require(snapshot.entry(jars.splitTransferID))
        func amounts(_ form: EntryForm) -> [String?] {
            [form.amount.value?.text, form.counterAmount.value?.text]
        }
        /// The stored transfer with the third jar as the receiving one, showing one amount.
        func detoured() -> EntryForm {
            var form = EntryForm(editing: stored, in: snapshot)
            form.choose(counterAccount: jars.third.id, in: snapshot)
            #expect(!form.needsCounterAmount(in: snapshot))
            #expect(form.amount.display == "10")
            return form
        }

        var ignored = detoured()
        let shown = ignored
        ignored.press(.equals, in: snapshot)
        #expect(ignored == shown)
        ignored.choose(counterAccount: jars.second.id, in: snapshot)
        #expect(amounts(ignored) == ["10", "9"])
        #expect(try snapshot.resolve(try ignored.draft(in: snapshot), replacing: stored).postings == stored.postings)

        // The same for the transfer turned around on the way, and for the equals key typed
        // more than once.
        var turned = detoured()
        turned.press(.equals, in: snapshot)
        turned.press(.equals, in: snapshot)
        turned.choose(account: jars.third.id, in: snapshot)
        turned.choose(account: jars.second.id, in: snapshot)
        #expect(turned.accountID == jars.second.id)
        #expect(turned.counterAccountID == jars.first.id)
        #expect(amounts(turned) == ["9", "10"])

        // An emptied amount takes no backspace, and no operation or equals key either.
        var emptied = detoured()
        emptied.press(.clear, in: snapshot)
        let empty = emptied
        for key in [Keypad.Key.backspace, .clear, .equals, .operation(.add)] {
            emptied.press(key, in: snapshot)
            #expect(emptied == empty)
        }

        // A key the keypad takes is an edit of the one amount, as before: a digit, an
        // operation, and the equals key that works one out.
        var digit = detoured()
        digit.press(.digit(7), in: snapshot)
        digit.choose(counterAccount: jars.second.id, in: snapshot)
        #expect(amounts(digit) == ["7", "7"])
        var chain = detoured()
        for key in [Keypad.Key.operation(.add), .digit(5), .equals] {
            chain.press(key, in: snapshot)
        }
        chain.choose(counterAccount: jars.second.id, in: snapshot)
        #expect(amounts(chain) == ["15", "15"])
    }

    /// An imported transfer sends 10 from the first jar and 9 arrive in the second. The 9 is
    /// erased, and the transfer is turned around by way of the third jar. The second jar
    /// then read 10 sent and the first was asked what it receives: the 10 had stayed on the
    /// sending side, because only a held amount with digits was moved to its account.
    /// Turned around in one step, the second jar is asked what it sends and the first
    /// receives its 10.
    @Test func erasedAmountStaysWithItsAccountByWayOfAThirdOne() throws {
        let jars = Jars()
        let snapshot = jars.snapshot
        let stored = try #require(snapshot.entry(jars.splitTransferID))
        func amounts(_ form: EntryForm) -> [String?] {
            [form.amount.value?.text, form.counterAmount.value?.text]
        }
        /// The stored transfer with what the second jar receives erased.
        func erased() -> EntryForm {
            var form = EntryForm(editing: stored, in: snapshot)
            form.activeField = .counterAmount
            form.press(.clear, in: snapshot)
            #expect(amounts(form) == ["10", nil])
            return form
        }
        /// The second jar sends, with nothing entered for it, and the first receives its 10.
        func expectReversed(_ form: EntryForm, _ route: Comment) throws {
            #expect(form.accountID == jars.second.id, route)
            #expect(form.counterAccountID == jars.first.id, route)
            #expect(form.needsCounterAmount(in: snapshot), route)
            #expect(amounts(form) == [nil, "10"], route)
            #expect(throws: LedgerError.amountNotPositive, route) { try form.draft(in: snapshot) }
            // With the 9 entered for the second jar again, it is the stored transfer
            // turned around.
            var entered = form
            entered.activeField = .amount
            entered.press(.digit(9), in: snapshot)
            let postings = try snapshot.resolve(try entered.draft(in: snapshot), replacing: stored).postings
            #expect(postings == [
                Posting(accountID: jars.second.id, amount: amount("-9")),
                Posting(accountID: jars.first.id, amount: amount("10")),
            ], route)
        }

        var direct = erased()
        direct.choose(account: jars.second.id, in: snapshot)
        try expectReversed(direct, "in one step")

        var around = erased()
        around.choose(account: jars.third.id, in: snapshot)
        #expect(!around.needsCounterAmount(in: snapshot))
        #expect(around.amount.value?.text == "10")
        around.choose(account: jars.second.id, in: snapshot)
        around.choose(counterAccount: jars.first.id, in: snapshot)
        try expectReversed(around, "the third jar as the source, then the second, then the first to receive")
        // Turned around once more, the first jar sends its 10 and the second is asked again.
        around.swapAccounts(in: snapshot)
        #expect(amounts(around) == ["10", nil])
        #expect(throws: LedgerError.counterAmountRequired) { try around.draft(in: snapshot) }

        var across = erased()
        across.choose(counterAccount: jars.third.id, in: snapshot)
        across.swapAccounts(in: snapshot)
        across.choose(account: jars.second.id, in: snapshot)
        try expectReversed(across, "the third jar to receive, turned around there, then the second as the source")

        var twice = erased()
        twice.choose(account: jars.third.id, in: snapshot)
        twice.choose(counterAccount: jars.first.id, in: snapshot)
        twice.choose(account: jars.second.id, in: snapshot)
        try expectReversed(twice, "the third jar on each side in turn")

        var picked = erased()
        picked.choose(counterAccount: jars.first.id, in: snapshot)
        try expectReversed(picked, "the first jar picked to receive")

        // Sent from the third jar and then from the first again, nothing was turned around.
        var back = erased()
        back.choose(account: jars.third.id, in: snapshot)
        back.choose(account: jars.first.id, in: snapshot)
        #expect(amounts(back) == ["10", nil])
        #expect(throws: LedgerError.counterAmountRequired) { try back.draft(in: snapshot) }

        // The amount that is sent, erased: the first jar is asked for it either way round.
        var unsent = EntryForm(editing: stored, in: snapshot)
        unsent.press(.clear, in: snapshot)
        #expect(amounts(unsent) == [nil, "9"])
        unsent.choose(account: jars.third.id, in: snapshot)
        unsent.choose(account: jars.second.id, in: snapshot)
        unsent.choose(counterAccount: jars.first.id, in: snapshot)
        #expect(unsent.accountID == jars.second.id)
        #expect(amounts(unsent) == ["9", nil])

        // A key typed into the one amount enters it for both jars, as before, also where
        // the second field had been erased first.
        var single = erased()
        single.choose(account: jars.third.id, in: snapshot)
        single.press(.clear, in: snapshot)
        single.press(.digit(7), in: snapshot)
        single.choose(account: jars.second.id, in: snapshot)
        single.choose(counterAccount: jars.first.id, in: snapshot)
        #expect(amounts(single) == ["7", "7"])
        // The one amount erased there leaves both to be entered.
        var cleared = erased()
        cleared.choose(account: jars.third.id, in: snapshot)
        cleared.press(.clear, in: snapshot)
        cleared.choose(account: jars.second.id, in: snapshot)
        cleared.choose(counterAccount: jars.first.id, in: snapshot)
        #expect(amounts(cleared) == [nil, nil])
    }

    /// An imported transfer sends 10 USD and 9 USD arrive. Its receiving account was changed
    /// to a euro account, then to a third dollar account, then back, with no key typed. The
    /// euro account emptied the 9, and on the way back the second field took the 10 that
    /// the one amount showed: the form read 10 sent and 10 received, and Save took it.
    @Test func receivedAmountEmptiedByAnotherCurrencyIsAskedForAgain() throws {
        let dollars = Account(id: UUID(), name: "Dollars", currency: "USD", icon: "bag", color: "green", position: 0)
        let spare = Account(id: UUID(), name: "Spare dollars", currency: "USD", icon: "bag", color: "blue", position: 1)
        let third = Account(id: UUID(), name: "Third dollars", currency: "USD", icon: "bag", color: "teal", position: 2)
        let euros = Account(id: UUID(), name: "Euros", currency: "EUR", icon: "bag", color: "red", position: 3)
        let stored = Entry(
            id: UUID(), day: sample.today, sequence: 0, kind: .transfer,
            postings: [Posting(accountID: dollars.id, amount: amount("-10")), Posting(accountID: spare.id, amount: amount("9"))],
            reportingAmount: .zero
        )
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [dollars, spare, third, euros], entries: [stored]
        )
        func amounts(_ form: EntryForm) -> [String?] {
            [form.amount.value?.text, form.counterAmount.value?.text]
        }
        func opened() -> EntryForm {
            EntryForm(editing: stored, in: snapshot)
        }
        /// The form is back between the stored accounts and has no received amount to save.
        func expectAsksForReceived(_ form: EntryForm, sent: String = "10") {
            #expect(form.needsCounterAmount(in: snapshot))
            #expect(amounts(form) == [sent, nil])
            #expect(throws: LedgerError.counterAmountRequired) { try form.draft(in: snapshot) }
            #expect(form.problem(in: snapshot) == "Enter the amount the other account receives.")
        }

        // By way of the euro account and the third dollar account.
        var detour = opened()
        detour.choose(counterAccount: euros.id, in: snapshot)
        #expect(amounts(detour) == ["10", nil])
        detour.choose(counterAccount: third.id, in: snapshot)
        #expect(!detour.needsCounterAmount(in: snapshot))
        #expect(detour.amount.value?.text == "10")
        detour.choose(counterAccount: spare.id, in: snapshot)
        expectAsksForReceived(detour)
        // Entered again, it is the stored transfer.
        detour.activeField = .counterAmount
        detour.press(.digit(9), in: snapshot)
        #expect(try snapshot.resolve(try detour.draft(in: snapshot), replacing: stored).postings == stored.postings)

        // Straight back from the euro account, as before.
        var direct = opened()
        direct.choose(counterAccount: euros.id, in: snapshot)
        direct.choose(counterAccount: spare.id, in: snapshot)
        expectAsksForReceived(direct)

        // The same by way of another source: the third account sends to the euro account,
        // then to the stored one, and the first account takes the transfer back.
        var bySource = opened()
        bySource.choose(counterAccount: euros.id, in: snapshot)
        bySource.choose(account: third.id, in: snapshot)
        bySource.choose(counterAccount: spare.id, in: snapshot)
        #expect(!bySource.needsCounterAmount(in: snapshot))
        bySource.choose(account: dollars.id, in: snapshot)
        expectAsksForReceived(bySource)

        // Turned around first: the spare account sends its 9, and the 10 that the first one
        // received went with the euro account.
        var reversed = opened()
        reversed.swapAccounts(in: snapshot)
        #expect(amounts(reversed) == ["9", "10"])
        reversed.choose(counterAccount: euros.id, in: snapshot)
        reversed.choose(counterAccount: third.id, in: snapshot)
        reversed.choose(counterAccount: dollars.id, in: snapshot)
        expectAsksForReceived(reversed, sent: "9")

        // Erased with the field's own keys, the received amount is not made up either.
        var erased = opened()
        erased.activeField = .counterAmount
        erased.press(.backspace, in: snapshot)
        #expect(amounts(erased) == ["10", nil])
        erased.choose(counterAccount: third.id, in: snapshot)
        erased.choose(counterAccount: spare.id, in: snapshot)
        expectAsksForReceived(erased)

        // A key typed into the one amount enters it for both sides, after the same detour.
        var typed = opened()
        typed.choose(counterAccount: euros.id, in: snapshot)
        typed.choose(counterAccount: third.id, in: snapshot)
        typed.press(.clear, in: snapshot)
        typed.press(.digit(2), in: snapshot)
        typed.press(.digit(5), in: snapshot)
        typed.choose(counterAccount: spare.id, in: snapshot)
        #expect(amounts(typed) == ["25", "25"])
        // Typed before the detour, it was entered for the account it then stood beside. The
        // euro account in between leaves the stored one to be asked for.
        var early = opened()
        early.choose(counterAccount: third.id, in: snapshot)
        early.press(.clear, in: snapshot)
        early.press(.digit(7), in: snapshot)
        early.choose(counterAccount: euros.id, in: snapshot)
        early.choose(counterAccount: third.id, in: snapshot)
        #expect(early.amount.value?.text == "7")
        early.choose(counterAccount: spare.id, in: snapshot)
        expectAsksForReceived(early, sent: "7")

        // Sent from a euro account, the third dollar account still receives the one amount
        // that the form showed for it.
        var onward = opened()
        onward.choose(counterAccount: euros.id, in: snapshot)
        onward.choose(counterAccount: third.id, in: snapshot)
        onward.choose(account: euros.id, in: snapshot)
        #expect(onward.amount.isEmpty)
        #expect(onward.counterAmount.value?.text == "10")
    }

    /// An imported transfer sends 10 USD from the first dollar account and 9 USD arrive in
    /// the second. A euro account chosen to receive empties the 9. With the second account
    /// then chosen as the source and the first to receive, the second sent 10 and the first
    /// was asked what it receives: the form knew whose the received amount was and took the
    /// other one to be the other account's, and the euro account had taken the place of the
    /// one that was asked. With the second account chosen to receive again before the two
    /// are reversed, it is asked what it sends and the first receives its 10.
    @Test func amountStaysWithItsAccountByWayOfAnotherCurrency() throws {
        let dollars = Account(id: UUID(), name: "Dollars", currency: "USD", icon: "bag", color: "green", position: 0)
        let spare = Account(id: UUID(), name: "Spare dollars", currency: "USD", icon: "bag", color: "blue", position: 1)
        let third = Account(id: UUID(), name: "Third dollars", currency: "USD", icon: "bag", color: "teal", position: 2)
        let euros = Account(id: UUID(), name: "Euros", currency: "EUR", icon: "bag", color: "red", position: 3)
        let stored = Entry(
            id: UUID(), day: sample.today, sequence: 0, kind: .transfer,
            postings: [Posting(accountID: dollars.id, amount: amount("-10")), Posting(accountID: spare.id, amount: amount("9"))],
            reportingAmount: .zero
        )
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [dollars, spare, third, euros], entries: [stored]
        )
        func amounts(_ form: EntryForm) -> [String?] {
            [form.amount.value?.text, form.counterAmount.value?.text]
        }
        func opened() -> EntryForm {
            EntryForm(editing: stored, in: snapshot)
        }
        /// The form runs from one account to another and shows a field for each.
        func expectRuns(_ form: EntryForm, from source: Account, to destination: Account, _ route: Comment) {
            #expect(form.accountID == source.id, route)
            #expect(form.counterAccountID == destination.id, route)
            #expect(form.needsCounterAmount(in: snapshot), route)
        }

        // The euro account to receive and back, then the two reversed.
        var returned = opened()
        returned.choose(counterAccount: euros.id, in: snapshot)
        #expect(amounts(returned) == ["10", nil])
        returned.choose(counterAccount: spare.id, in: snapshot)
        #expect(amounts(returned) == ["10", nil])
        returned.choose(account: spare.id, in: snapshot)
        expectRuns(returned, from: spare, to: dollars, "back to the second account, then reversed")
        #expect(amounts(returned) == [nil, "10"])

        // The euro account to receive, the second account as the source, the first to
        // receive. On the way the second account is shown sending the 10.
        var detour = opened()
        detour.choose(counterAccount: euros.id, in: snapshot)
        detour.choose(account: spare.id, in: snapshot)
        expectRuns(detour, from: spare, to: euros, "the second account sends to the euro account")
        #expect(amounts(detour) == ["10", nil])
        detour.choose(counterAccount: dollars.id, in: snapshot)
        expectRuns(detour, from: spare, to: dollars, "the second account as the source, then the first to receive")
        #expect(amounts(detour) == [nil, "10"])
        #expect(detour == returned, "Both ways end on the same form")
        #expect(throws: LedgerError.amountNotPositive) { try detour.draft(in: snapshot) }
        // With the 9 entered for the second account again, it is the stored transfer
        // turned around.
        detour.press(.digit(9), in: snapshot)
        #expect(try snapshot.resolve(try detour.draft(in: snapshot), replacing: stored).postings == [
            Posting(accountID: spare.id, amount: amount("-9")),
            Posting(accountID: dollars.id, amount: amount("10")),
        ])
        // Turned around once more, the first account sends its 10.
        detour.swapAccounts(in: snapshot)
        #expect(amounts(detour) == ["10", "9"])
        #expect(try snapshot.resolve(try detour.draft(in: snapshot), replacing: stored).postings == stored.postings)

        // The same by way of a third dollar account as the source of the euros.
        var further = opened()
        further.choose(counterAccount: euros.id, in: snapshot)
        further.choose(account: third.id, in: snapshot)
        #expect(amounts(further) == ["10", nil])
        further.choose(account: spare.id, in: snapshot)
        further.choose(counterAccount: dollars.id, in: snapshot)
        #expect(further == returned)

        // A key the keypad does not take enters nothing for the second account.
        var ignored = opened()
        ignored.choose(counterAccount: euros.id, in: snapshot)
        ignored.choose(account: spare.id, in: snapshot)
        ignored.press(.equals, in: snapshot)
        ignored.choose(counterAccount: dollars.id, in: snapshot)
        #expect(ignored == returned)

        // An amount typed while the second account sends is what that account sends.
        var typed = opened()
        typed.choose(counterAccount: euros.id, in: snapshot)
        typed.choose(account: spare.id, in: snapshot)
        typed.press(.clear, in: snapshot)
        typed.press(.digit(2), in: snapshot)
        typed.press(.digit(0), in: snapshot)
        typed.choose(counterAccount: dollars.id, in: snapshot)
        expectRuns(typed, from: spare, to: dollars, "20 typed for the second account")
        #expect(amounts(typed) == ["20", nil])
        #expect(throws: LedgerError.counterAmountRequired) { try typed.draft(in: snapshot) }
        // So is one that a key only changed there.
        var changed = opened()
        changed.choose(counterAccount: euros.id, in: snapshot)
        changed.choose(account: spare.id, in: snapshot)
        for key in [Keypad.Key.operation(.add), .digit(5), .equals] {
            changed.press(key, in: snapshot)
        }
        changed.choose(counterAccount: dollars.id, in: snapshot)
        #expect(amounts(changed) == ["15", nil])

        // The other way round: a euro account as the source empties the 10, and the 9 stays
        // in its field while the first account is chosen to receive. It is still what the
        // second account moves.
        var sourced = opened()
        sourced.choose(account: euros.id, in: snapshot)
        #expect(amounts(sourced) == [nil, "9"])
        sourced.choose(counterAccount: dollars.id, in: snapshot)
        expectRuns(sourced, from: euros, to: dollars, "the euro account sends to the first account")
        #expect(amounts(sourced) == [nil, "9"])
        sourced.choose(account: spare.id, in: snapshot)
        expectRuns(sourced, from: spare, to: dollars, "the euro account as the source, then the first to receive")
        #expect(amounts(sourced) == ["9", nil])
        #expect(throws: LedgerError.counterAmountRequired) { try sourced.draft(in: snapshot) }
        // As when the first account takes the transfer back before the two are reversed.
        var resumed = opened()
        resumed.choose(account: euros.id, in: snapshot)
        resumed.choose(account: dollars.id, in: snapshot)
        #expect(amounts(resumed) == [nil, "9"])
        resumed.choose(account: spare.id, in: snapshot)
        #expect(amounts(resumed) == ["9", nil])
        #expect(sourced == resumed)
        // An amount typed for the first account while it receives from the euro account is
        // what that account receives.
        var received = opened()
        received.choose(account: euros.id, in: snapshot)
        received.choose(counterAccount: dollars.id, in: snapshot)
        received.activeField = .counterAmount
        received.press(.clear, in: snapshot)
        received.press(.digit(7), in: snapshot)
        received.choose(account: spare.id, in: snapshot)
        #expect(amounts(received) == [nil, "7"])

        // The 10 on the receiving side of a euro transfer, and then beside the second
        // account there, goes back to the first account when it sends again.
        var turned = opened()
        turned.choose(counterAccount: euros.id, in: snapshot)
        turned.swapAccounts(in: snapshot)
        expectRuns(turned, from: euros, to: dollars, "turned around with the euro account")
        #expect(amounts(turned) == [nil, "10"])
        turned.choose(counterAccount: spare.id, in: snapshot)
        #expect(amounts(turned) == [nil, "10"])
        turned.choose(account: dollars.id, in: snapshot)
        expectRuns(turned, from: dollars, to: spare, "back between its own accounts")
        #expect(amounts(turned) == ["10", nil])
        #expect(throws: LedgerError.counterAmountRequired) { try turned.draft(in: snapshot) }

        // The one amount of a transfer to the third dollar account is still the first
        // account's 10 once a euro source has moved it to the receiving side.
        var handed = opened()
        handed.choose(counterAccount: third.id, in: snapshot)
        #expect(!handed.needsCounterAmount(in: snapshot))
        handed.choose(account: euros.id, in: snapshot)
        #expect(amounts(handed) == [nil, "10"])
        handed.choose(counterAccount: spare.id, in: snapshot)
        handed.choose(account: dollars.id, in: snapshot)
        expectRuns(handed, from: dollars, to: spare, "back between its own accounts")
        #expect(amounts(handed) == ["10", nil])
    }

    @Test func pickerChoiceKeepsTransferAccountsDistinct() throws {
        let snapshot = sample.snapshot
        // The Transactions tab starts on the starred account. Choosing it as the destination
        // moves the source to another account, as it does for a preset destination.
        var form = EntryForm(kind: .expense, snapshot: snapshot, today: sample.today)
        #expect(form.accountID == sample.envelope.id)
        form.choose(counterAccount: sample.envelope.id, in: snapshot)
        #expect(form.kind == .transfer)
        #expect(form.accountID == sample.pocket.id)
        #expect(form.counterAccountID == sample.envelope.id)
        form.choose(counterAccount: sample.envelope.id, in: snapshot)
        #expect(form.accountID == sample.pocket.id)

        form.choose(category: sample.pay)
        #expect(form.kind == .income)
        #expect(form.categoryID == sample.pay.id)
        #expect(form.counterAccountID == nil)

        #expect(EntryForm.transferDestinations(in: snapshot, from: nil).map(\.id)
            == [sample.envelope.id, sample.pocket.id])
        #expect(EntryForm.transferDestinations(in: snapshot, from: sample.envelope.id).map(\.id)
            == [sample.pocket.id])

        // One account cannot receive a transfer from itself.
        let single = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD", accounts: [sample.envelope, sample.closed])
        #expect(EntryForm.transferDestinations(in: single, from: nil).isEmpty)
        #expect(EntryForm.transferDestinations(in: single, from: sample.envelope.id).isEmpty)
        #expect(EntryForm.transferDestinations(in: single, from: sample.closed.id).map(\.id) == [sample.envelope.id])
    }

    /// With every account archived, as after an import of a file without closing balances,
    /// a category tile opened a new entry without an account and with an empty account menu.
    /// It took an amount and a note, and every Save said that the account no longer exists.
    @Test func newEntryNeedsAnActiveAccount() throws {
        let wallets = Wallets()
        let full = wallets.snapshot
        func ledger(_ accounts: [Account]) -> LedgerSnapshot {
            LedgerSnapshot(
                ledgerID: full.ledgerID, reportingCurrency: "USD", accounts: accounts, categories: full.categories,
                entries: full.entries.filter { entry in entry.postings.allSatisfy { posting in accounts.contains { $0.id == posting.accountID } } },
                rates: full.rates
            )
        }
        let archived = ledger([wallets.closed])
        let empty = ledger([])

        // What went wrong: the form has no account, and nothing on it can supply one.
        var stranded = EntryForm(kind: .expense, snapshot: archived, today: sample.today, categoryID: wallets.food.id)
        stranded.press(.digit(5), in: archived)
        #expect(stranded.accountID == nil)
        #expect(AccountChoice.active(in: archived).isEmpty)
        #expect(stranded.problem(in: archived) == "That account no longer exists.")

        // So the sheet offers no new entry there, picked or started on a form, and says why.
        #expect(EntryObstacle(newEntryIn: full) == nil)
        #expect(EntryObstacle(newEntryIn: archived) == .allArchived)
        #expect(EntryObstacle(newEntryIn: empty) == .noAccounts)
        #expect(EntryObstacle(for: nil, in: archived) == .allArchived)
        #expect(EntryObstacle(for: stranded, in: archived) == .allArchived)
        #expect(EntryObstacle(for: nil, in: empty) == .noAccounts)
        #expect(EntryObstacle(for: nil, in: full) == nil)
        #expect(EntryObstacle(for: stranded, in: full) == nil)
        #expect(EntryObstacle.allArchived.title == "Every account is archived")
        #expect(EntryObstacle.allArchived.message.contains("Restore one on the Accounts tab"))
        #expect(EntryObstacle.noAccounts.message.contains("Add one on the Accounts tab"))

        // An entry that is already on the archived account stays open, and saves.
        let stored = try #require(archived.entry(wallets.archivedExpenseID))
        var editing = EntryForm(editing: stored, in: archived)
        #expect(EntryObstacle(for: editing, in: archived) == nil)
        editing.note = "kept"
        #expect(try archived.resolve(try editing.draft(in: archived), replacing: stored).note == "kept")
    }

    @Test func archivedAccountIsNotPreselected() {
        let snapshot = sample.snapshot
        // An archived scope is for browsing. A new entry falls back to the starred account.
        #expect(snapshot.entryAccountID(in: .account(sample.closed.id)) == nil)
        #expect(snapshot.entryAccountID(in: .account(sample.pocket.id)) == sample.pocket.id)
        #expect(snapshot.entryAccountID(in: .all) == nil)
        #expect(snapshot.entryAccountID(in: .account(UUID())) == nil)

        let expense = EntryForm(
            kind: .expense, snapshot: snapshot, today: sample.today, accountID: sample.closed.id,
            categoryID: sample.books.id
        )
        #expect(expense.accountID == sample.envelope.id)
        let transfer = EntryForm(
            kind: .transfer, snapshot: snapshot, today: sample.today, accountID: sample.pocket.id,
            counterAccountID: sample.closed.id
        )
        #expect(transfer.accountID == sample.pocket.id)
        #expect(transfer.counterAccountID == nil)
    }

    @Test func editingKeepsAnUntouchedAmountExact() throws {
        let snapshot = sample.snapshot
        let expense = try #require(snapshot.entries.first { $0.kind == .expense })
        var form = EntryForm(editing: expense, in: snapshot)
        #expect(!form.isNew)
        #expect(form.amount.display == "3")
        form.note = "Hardback"
        let draft = try form.draft(in: snapshot)
        #expect(draft.amount == amount("3"))
        // The booked value survives an edit that leaves the movement alone.
        #expect(try snapshot.resolve(draft, replacing: expense).reportingAmount.text == "-4.5")

        let transfer = try #require(snapshot.entries.first { $0.kind == .transfer })
        let transferForm = EntryForm(editing: transfer, in: snapshot)
        #expect(transferForm.counterAccountID == sample.pocket.id)
        #expect(transferForm.amount.value?.text == "10")
        #expect(transferForm.counterAmount.value?.text == "8")

        let adjustment = try #require(snapshot.entries.first { $0.kind == .adjustment })
        var adjustmentForm = EntryForm(editing: adjustment, in: snapshot)
        #expect(!adjustmentForm.isAmountEditable)
        adjustmentForm.press(.digit(9), in: snapshot)
        #expect(try adjustmentForm.draft(in: snapshot).amount.text == "-0.25")
    }

    /// The form holds what the entry was when it opened. When the entry has been saved again
    /// since, a note-only edit would put the earlier amount back.
    @Test func editIsRefusedOnceTheEntryHasBeenSavedAgain() throws {
        let snapshot = sample.snapshot
        let expense = try #require(snapshot.entries.first { $0.kind == .expense })
        func ledger(_ entries: [Entry]) -> LedgerSnapshot {
            LedgerSnapshot(
                ledgerID: snapshot.ledgerID, reportingCurrency: snapshot.reportingCurrency,
                accounts: snapshot.accounts, categories: snapshot.categories, entries: entries,
                openings: snapshot.openings, reportingOpening: snapshot.reportingOpening, rates: snapshot.rates,
                changeSequence: snapshot.changeSequence + 1
            )
        }
        var form = EntryForm(editing: expense, in: snapshot)
        #expect(form.entryRevision == expense.revision)
        form.note = "Hardback"
        #expect(try form.draft(in: snapshot).amount == amount("3"))

        // Another writer made it 18 EUR. The form still holds 3.
        var raised = expense
        raised.postings = [Posting(accountID: expense.accountID, amount: amount("-18"))]
        raised.reportingAmount = amount("-22.5")
        raised.revision = expense.revision + 1
        let newer = ledger(snapshot.entries.map { $0.id == expense.id ? raised : $0 })
        #expect(throws: LedgerError.entryChanged) { try form.draft(in: newer) }
        #expect(form.problem(in: newer) == LedgerError.entryChanged.errorDescription)

        // Opened on the entry as it is now, the same note is saved beside the 18.
        var reopened = EntryForm(editing: raised, in: newer)
        #expect(reopened.entryRevision == raised.revision)
        reopened.note = "Hardback"
        #expect(try reopened.draft(in: newer).amount == amount("18"))

        // An entry that is gone is not saved as a new one.
        let without = ledger(snapshot.entries.filter { $0.id != expense.id })
        #expect(throws: LedgerError.unknownEntry) { try form.draft(in: without) }
        #expect(form.problem(in: without) == LedgerError.unknownEntry.errorDescription)

        #expect(EntryForm(kind: .expense, snapshot: snapshot, today: sample.today).entryRevision == nil)
    }

    /// While no movement is saved another writer can change the default currency. An unrelated
    /// command then refreshed the app, and a pending EUR expense typed to be valued in dollars
    /// was saved valued in yen, without the refusal a direct Save got.
    @Test func typedAmountIsNotValuedInAnotherDefaultCurrency() throws {
        let euros = Account(id: UUID(), name: "Euros", currency: "EUR", icon: "bag", color: "green", position: 0, isDefault: true)
        let dollars = Account(id: UUID(), name: "Dollars", currency: "USD", icon: "bag", color: "blue", position: 1)
        let spare = Account(id: UUID(), name: "Spare dollars", currency: "USD", icon: "bag", color: "teal", position: 2)
        let food = LedgerCore.Category(id: UUID(), kind: .expense, name: "Food", icon: "cart", color: "sky", position: 0)
        let ledgerID = UUID()
        func ledger(_ reporting: String, _ change: Int) -> LedgerSnapshot {
            // Every currency has a rate, so a missing one is not what stops a save below.
            LedgerSnapshot(
                ledgerID: ledgerID, reportingCurrency: reporting, accounts: [euros, dollars, spare], categories: [food],
                rates: ["EUR", "USD"].filter { $0 != reporting }.map {
                    Rate(currency: $0, day: day("2024-03-01"), value: amount("1.5"))
                },
                changeSequence: change
            )
        }
        let before = ledger("USD", 4)
        let after = ledger("JPY", 6)
        // `#expect` cannot call a mutating method, so the answer is taken first.
        var dropped: Bool

        var form = EntryForm(kind: .expense, snapshot: before, today: sample.today, categoryID: food.id)
        form.press(.digit(5), in: before)
        #expect(try form.draft(in: before).amount == Amount(5))
        #expect(!form.hasStaleAmounts(in: before))

        // The account still reads in euros. What changed is the currency the 5 is valued in.
        #expect(form.currency(in: after) == "EUR")
        #expect(form.hasStaleAmounts(in: after))
        #expect(throws: LedgerError.currencyChanged) { try form.draft(in: after) }
        #expect(form.problem(in: after) == LedgerError.currencyChanged.errorDescription)

        // The screen empties the amount once and says so. A new one is saved.
        var shown = form
        dropped = shown.dropStaleAmounts(in: after)
        #expect(dropped)
        #expect(shown.amount.isEmpty)
        dropped = shown.dropStaleAmounts(in: after)
        #expect(!dropped)
        shown.press(.digit(6), in: after)
        #expect(try shown.draft(in: after).amount == Amount(6))
        // A key pressed before the screen caught up starts a new amount as well.
        form.press(.digit(2), in: after)
        #expect(try form.draft(in: after).amount == Amount(2))

        // An empty form has nothing to lose and simply follows.
        var empty = EntryForm(kind: .expense, snapshot: before, today: sample.today, categoryID: food.id)
        dropped = empty.dropStaleAmounts(in: after)
        #expect(!dropped)
        empty.press(.digit(1), in: after)
        #expect(try empty.draft(in: after).amount == Amount(1))

        // Neither leg of a transfer is valued, so its amount stays through the change.
        var transfer = EntryForm(
            kind: .transfer, snapshot: before, today: sample.today, accountID: dollars.id, counterAccountID: spare.id
        )
        transfer.press(.digit(7), in: before)
        #expect(!transfer.hasStaleAmounts(in: after))
        dropped = transfer.dropStaleAmounts(in: after)
        #expect(!dropped)
        #expect(try transfer.draft(in: after).amount == Amount(7))
        // Turned into an expense, the same 7 would be valued after all, and is refused.
        transfer.choose(category: food)
        #expect(transfer.hasStaleAmounts(in: after))
        #expect(throws: LedgerError.currencyChanged) { try transfer.draft(in: after) }
        dropped = transfer.dropStaleAmounts(in: after)
        #expect(dropped)

        // A Save the ledger refused empties the form and brings it up to date.
        var refused = EntryForm(kind: .expense, snapshot: before, today: sample.today, categoryID: food.id)
        refused.press(.digit(9), in: before)
        refused.clearAmounts(in: after)
        #expect(!refused.hasStaleAmounts(in: after))
        refused.press(.digit(3), in: after)
        #expect(try refused.draft(in: after).amount == Amount(3))
    }

    /// An entry filed under a subcategory that was archived later opened showing only the
    /// parent, while Save quietly kept the hidden subcategory.
    @Test func archivedSubcategoryStaysWithTheEntryFiledUnderIt() throws {
        let tin = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "green", position: 0, isDefault: true)
        func category(_ name: String, _ position: Int, parent: UUID? = nil, archived: Bool = false) -> LedgerCore.Category {
            LedgerCore.Category(
                id: UUID(), kind: .expense, parentID: parent, name: name, icon: "book", color: "sky",
                position: position, isArchived: archived
            )
        }
        let books = category("Books", 0)
        let print = category("Print", 1, parent: books.id, archived: true)
        let pocket = category("Pocket", 2, parent: books.id)
        let audio = category("Audio", 3, parent: books.id, archived: true)
        let travel = category("Travel", 4)
        func expense(_ sequence: Int, in category: LedgerCore.Category) -> Entry {
            Entry(
                id: UUID(), day: day("2024-03-02"), sequence: sequence, kind: .expense,
                postings: [Posting(accountID: tin.id, amount: amount("-3"))], categoryID: category.id,
                reportingAmount: amount("-3")
            )
        }
        let filed = expense(1, in: print)
        let other = expense(0, in: pocket)
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [tin],
            categories: [books, print, pocket, audio, travel], entries: [filed, other]
        )

        // The entry's own archived subcategory is shown with the active ones, in their order.
        var form = EntryForm(editing: filed, in: snapshot)
        #expect(form.subcategoryChoices(in: snapshot).map(\.name) == ["Print", "Pocket"])
        #expect(try form.draft(in: snapshot).categoryID == print.id)
        // Moved to the parent or to a sibling, the entry can still be put back.
        form.categoryID = books.id
        #expect(form.subcategoryChoices(in: snapshot).map(\.name) == ["Print", "Pocket"])
        form.categoryID = pocket.id
        #expect(form.subcategoryChoices(in: snapshot).map(\.name) == ["Print", "Pocket"])
        // Under another category there is nothing of the old one to offer.
        form.choose(category: travel)
        #expect(form.subcategoryChoices(in: snapshot).isEmpty)

        // An entry filed elsewhere and a new entry are offered the active subcategories only.
        #expect(EntryForm(editing: other, in: snapshot).subcategoryChoices(in: snapshot).map(\.name) == ["Pocket"])
        let new = EntryForm(kind: .expense, snapshot: snapshot, today: sample.today, categoryID: books.id)
        #expect(new.subcategoryChoices(in: snapshot).map(\.name) == ["Pocket"])
        // A transfer has no category.
        #expect(EntryForm(kind: .transfer, snapshot: snapshot, today: sample.today).subcategoryChoices(in: snapshot).isEmpty)
    }

    /// Another writer archives the subcategory a new expense form holds. Its chip went, the
    /// form kept the ID, and Save filed the expense under the hidden subcategory.
    @Test func subcategoryArchivedUnderAnOpenFormIsShownAndRefused() throws {
        let tin = Account(id: UUID(), name: "Tin", currency: "USD", icon: "bag", color: "green", position: 0, isDefault: true)
        let booksID = UUID(), printID = UUID(), pocketID = UUID()
        func ledger(archived: Set<UUID> = [], entries: [Entry] = []) -> LedgerSnapshot {
            func category(_ id: UUID, _ name: String, _ position: Int, parent: UUID? = nil) -> LedgerCore.Category {
                LedgerCore.Category(
                    id: id, kind: .expense, parentID: parent, name: name, icon: "book", color: "sky",
                    position: position, isArchived: archived.contains(id)
                )
            }
            return LedgerSnapshot(
                ledgerID: UUID(), reportingCurrency: "USD", accounts: [tin],
                categories: [
                    category(booksID, "Books", 0), category(printID, "Print", 1, parent: booksID),
                    category(pocketID, "Pocket", 2, parent: booksID),
                ],
                entries: entries
            )
        }
        let refusal = "That category is archived. Choose another one, or restore it first."
        let before = ledger()
        var form = EntryForm(kind: .expense, snapshot: before, today: sample.today, categoryID: booksID)
        form.categoryID = pocketID
        form.press(.digit(5), in: before)
        #expect(try form.draft(in: before).categoryID == pocketID)

        // The chip stays while the form holds it, marked as archived, and Save is refused.
        let after = ledger(archived: [pocketID])
        #expect(form.subcategoryChoices(in: after).map(\.name) == ["Print", "Pocket"])
        #expect(form.subcategoryChoices(in: after).map(\.isArchived) == [false, true])
        #expect(throws: LedgerError.categoryArchived) { try form.draft(in: after) }
        #expect(form.problem(in: after) == refusal)
        // Deselected, it is no longer offered, and the expense goes to the parent.
        form.categoryID = booksID
        #expect(form.subcategoryChoices(in: after).map(\.name) == ["Print"])
        #expect(try form.draft(in: after).categoryID == booksID)

        // An archived parent closes its subcategories too. None is offered, and the parent
        // the form holds is refused.
        let closed = ledger(archived: [booksID])
        #expect(form.subcategoryChoices(in: closed).isEmpty)
        #expect(form.problem(in: closed) == refusal)
        form.categoryID = printID
        #expect(form.subcategoryChoices(in: closed).map(\.name) == ["Print"])
        #expect(form.problem(in: closed) == refusal)

        // An entry already filed under that parent keeps its place, and is offered only that.
        let filed = Entry(
            id: UUID(), day: day("2024-03-02"), sequence: 0, kind: .expense,
            postings: [Posting(accountID: tin.id, amount: amount("-3"))], categoryID: printID,
            reportingAmount: amount("-3")
        )
        let kept = ledger(archived: [booksID], entries: [filed])
        var editor = EntryForm(editing: filed, in: kept)
        #expect(editor.subcategoryChoices(in: kept).map(\.name) == ["Print"])
        editor.note = "second hand"
        #expect(try editor.draft(in: kept).categoryID == printID)
        editor.categoryID = pocketID
        #expect(editor.problem(in: kept) == refusal)
    }

    @Test func newTransferAvoidsPickingTheSameAccountTwice() {
        let form = EntryForm(
            kind: .transfer, snapshot: sample.snapshot, today: sample.today,
            counterAccountID: sample.envelope.id
        )
        #expect(form.accountID == sample.pocket.id)
        #expect(form.counterAccountID == sample.envelope.id)
    }
}

/// Three active USD accounts with two stored transfers from the first to the second: one that
/// credits what it debits, and one that debits 10 and credits 9, as an import can.
private struct Jars {
    let first = Account(id: UUID(), name: "First jar", currency: "USD", icon: "bag", color: "green", position: 0, isDefault: true)
    let second = Account(id: UUID(), name: "Second jar", currency: "USD", icon: "bag", color: "blue", position: 1)
    let third = Account(id: UUID(), name: "Third jar", currency: "USD", icon: "bag", color: "teal", position: 2)
    let evenTransferID = UUID()
    let splitTransferID = UUID()
    private let ledgerID = UUID()

    var snapshot: LedgerSnapshot {
        LedgerSnapshot(
            ledgerID: ledgerID, reportingCurrency: "USD", accounts: [first, second, third],
            entries: [
                Entry(
                    id: splitTransferID, day: day("2024-03-02"), sequence: 1, kind: .transfer,
                    postings: [Posting(accountID: first.id, amount: amount("-10")), Posting(accountID: second.id, amount: amount("9"))],
                    reportingAmount: .zero
                ),
                Entry(
                    id: evenTransferID, day: day("2024-03-02"), sequence: 0, kind: .transfer,
                    postings: [Posting(accountID: first.id, amount: amount("-10")), Posting(accountID: third.id, amount: amount("10"))],
                    reportingAmount: .zero
                ),
            ]
        )
    }
}

/// Dollar and yen accounts with entries an import can leave behind: an even dollar transfer,
/// a transfer that debits 2 and credits nothing, an expense of zero, and an expense on an
/// account that has since been archived.
private struct Wallets {
    let dollars = Account(id: UUID(), name: "Dollars", currency: "USD", icon: "bag", color: "green", position: 0, isDefault: true)
    let spareDollars = Account(id: UUID(), name: "Spare dollars", currency: "USD", icon: "bag", color: "blue", position: 1)
    let yen = Account(id: UUID(), name: "Yen", currency: "JPY", icon: "bag", color: "teal", position: 2)
    let spareYen = Account(id: UUID(), name: "Spare yen", currency: "JPY", icon: "bag", color: "red", position: 3)
    let closed = Account(id: UUID(), name: "Old tin", currency: "USD", icon: "bag", color: "gray", position: 4, isArchived: true)
    let food = LedgerCore.Category(id: UUID(), kind: .expense, name: "Food", icon: "cart", color: "sky", position: 0)
    let transferID = UUID()
    let zeroCreditID = UUID()
    let zeroExpenseID = UUID()
    let archivedExpenseID = UUID()
    private let ledgerID = UUID()

    var snapshot: LedgerSnapshot {
        LedgerSnapshot(
            ledgerID: ledgerID, reportingCurrency: "USD",
            accounts: [dollars, spareDollars, yen, spareYen, closed], categories: [food],
            entries: [
                Entry(
                    id: transferID, day: day("2024-03-02"), sequence: 3, kind: .transfer,
                    postings: [Posting(accountID: dollars.id, amount: amount("-5")), Posting(accountID: spareDollars.id, amount: amount("5"))],
                    reportingAmount: .zero
                ),
                Entry(
                    id: zeroCreditID, day: day("2024-03-02"), sequence: 2, kind: .transfer,
                    postings: [Posting(accountID: dollars.id, amount: amount("-2")), Posting(accountID: spareDollars.id, amount: .zero)],
                    reportingAmount: .zero
                ),
                Entry(
                    id: zeroExpenseID, day: day("2024-03-02"), sequence: 1, kind: .expense,
                    postings: [Posting(accountID: dollars.id, amount: .zero)], categoryID: food.id,
                    reportingAmount: .zero
                ),
                Entry(
                    id: archivedExpenseID, day: day("2024-03-02"), sequence: 0, kind: .expense,
                    postings: [Posting(accountID: closed.id, amount: amount("-3"))], categoryID: food.id,
                    reportingAmount: amount("-3")
                ),
            ],
            rates: [Rate(currency: "JPY", day: day("2024-03-01"), value: amount("0.0067"))]
        )
    }

    /// The same ledger after another writer changed one account's currency.
    func snapshot(moving accountID: UUID, to currency: String) -> LedgerSnapshot {
        let base = snapshot
        return LedgerSnapshot(
            ledgerID: base.ledgerID, reportingCurrency: base.reportingCurrency,
            accounts: base.accounts.map { account in
                var account = account
                if account.id == accountID {
                    account.currency = currency
                }
                return account
            },
            categories: base.categories, entries: base.entries, rates: base.rates,
            changeSequence: base.changeSequence + 1
        )
    }
}

@Suite struct BalanceFormTests {
    /// 100 today and an expense of 10 dated two days ahead.
    private func ledger() -> (snapshot: LedgerSnapshot, accountID: UUID) {
        let account = Account(id: UUID(), name: "Envelope", currency: "USD", icon: "banknote", color: "green", position: 0)
        let food = LedgerCore.Category(id: UUID(), kind: .expense, name: "Food", icon: "cart", color: "sky", position: 0)
        let snapshot = LedgerSnapshot(
            ledgerID: UUID(), reportingCurrency: "USD", accounts: [account], categories: [food],
            entries: [
                Entry(
                    id: UUID(), day: day("2024-03-04"), sequence: 0, kind: .expense,
                    postings: [Posting(accountID: account.id, amount: amount("-10"))], categoryID: food.id,
                    reportingAmount: amount("-10")
                ),
                Entry(
                    id: UUID(), day: day("2024-03-01"), sequence: 0, kind: .adjustment,
                    postings: [Posting(accountID: account.id, amount: amount("100.5"))],
                    reportingAmount: amount("100.5"), origin: .manual
                ),
            ]
        )
        return (snapshot, account.id)
    }

    @Test func startsAtTheBalanceThroughTheChosenDay() {
        let (snapshot, accountID) = ledger()
        var form = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        // The later expense is not part of the balance on this day, so saving the field as it
        // opens leaves nothing to adjust.
        #expect(form.text == "100,5")
        #expect(form.target == snapshot.balance(of: accountID, through: day("2024-03-02")))

        // An untouched field follows the day.
        form.setDay(day("2024-03-04"), in: snapshot)
        #expect(form.text == "90,5")
        #expect(form.day == day("2024-03-04"))
        form.setDay(day("2024-02-28"), in: snapshot)
        #expect(form.text == "0")
    }

    @Test func keepsWhatWasTypedWhenTheDayChanges() {
        let (snapshot, accountID) = ledger()
        var form = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        form.text = "120"
        form.setDay(day("2024-03-04"), in: snapshot)
        #expect(form.text == "120")
        #expect(form.target == amount("120"))
        form.text = "1\u{00A0}250,75"
        #expect(form.target == amount("1250.75"))
        form.text = "\u{2212}3,5"
        #expect(form.target == amount("-3.5"))
        form.text = "abc"
        #expect(form.target == nil)
    }

    @Test func matchingAPrefillDoesNotUndoAnExplicitEdit() {
        let (snapshot, accountID) = ledger()
        var form = BalanceForm(accountID: accountID, day: day("2024-03-04"), snapshot: snapshot)
        #expect(form.text == "90,5")
        form.text = "100,5"
        form.setDay(day("2024-03-01"), in: snapshot)
        #expect(form.target == snapshot.balance(of: accountID, through: form.day))
        form.setDay(day("2024-02-28"), in: snapshot)
        #expect(form.target == amount("100.5"))

        // Typed back to the prefill, as the field reports it: one text after another.
        var same = BalanceForm(accountID: accountID, day: day("2024-03-04"), snapshot: snapshot)
        same.text = "90,"
        same.text = "90,5"
        same.setDay(day("2024-03-01"), in: snapshot)
        #expect(same.target == amount("90.5"))
    }

    /// 500 is typed for a dollar account, and another writer makes the account yen. The store
    /// refuses the balance while it has not read that change. Once the app had read it, for
    /// a command that failed or was about something else, the 500 went out as 500 yen.
    @Test func typedBalanceDoesNotFollowItsAccountIntoAnotherCurrency() {
        let (snapshot, accountID) = ledger()
        func moved(to currency: String, _ change: Int) -> LedgerSnapshot {
            LedgerSnapshot(
                ledgerID: snapshot.ledgerID, reportingCurrency: "USD",
                accounts: snapshot.accounts.map { account in
                    var account = account
                    account.currency = currency
                    return account
                },
                categories: snapshot.categories, entries: snapshot.entries,
                changeSequence: snapshot.changeSequence + change
            )
        }
        // `#expect` cannot call a mutating method, so the answer is taken first.
        var emptied: Bool
        var form = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        form.text = "500"
        // A later state of the same account in the same currency leaves the typed balance.
        emptied = form.follow(moved(to: "USD", 1))
        #expect(!emptied)
        #expect(form.target == amount("500"))

        // In yen the 500 is no statement about the account any more.
        emptied = form.follow(moved(to: "JPY", 2))
        #expect(emptied)
        #expect(form.text == "")
        #expect(form.target == nil)
        #expect(form.isEdited, "The empty field is no balance to confirm either")
        // It is said once. A balance typed now is typed in yen and stays.
        emptied = form.follow(moved(to: "JPY", 3))
        #expect(!emptied)
        form.text = "70000"
        emptied = form.follow(moved(to: "JPY", 4))
        #expect(!emptied)
        #expect(form.target == amount("70000"))
        // A change of day reads the same ledger and takes nothing away.
        form.setDay(day("2024-03-04"), in: moved(to: "JPY", 4))
        #expect(form.target == amount("70000"))

        // A field nobody typed into follows the ledger, whatever the currency, and says nothing.
        var untouched = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        emptied = untouched.follow(moved(to: "JPY", 2))
        #expect(!emptied)
        #expect(!untouched.isEdited)
        #expect(untouched.text == "100,5")
        // A field that was emptied by hand has nothing to lose.
        var cleared = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        cleared.text = ""
        emptied = cleared.follow(moved(to: "JPY", 2))
        #expect(!emptied)
        #expect(cleared.text == "")
    }

    /// 10 is typed as the balance of a euro account while the ledger reports in dollars.
    /// Another writer makes the default currency yen. The store refuses the balance while it
    /// has not read that change, since the adjustment would be valued in yen. Once the app
    /// had read it, the 10 went out and the adjustment was booked as 1 600 JPY.
    @Test func typedBalanceIsNotValuedInAnotherDefaultCurrency() {
        let account = Account(id: UUID(), name: "Purse", currency: "EUR", icon: "banknote", color: "green", position: 0)
        let ledgerID = UUID()
        func ledger(reportingIn currency: String, _ change: Int) -> LedgerSnapshot {
            LedgerSnapshot(
                ledgerID: ledgerID, reportingCurrency: currency, accounts: [account],
                rates: [Rate(currency: "EUR", day: day("2024-03-01"), value: amount(currency == "JPY" ? "160" : "1.1"))],
                changeSequence: change
            )
        }
        var emptied: Bool
        var form = BalanceForm(accountID: account.id, day: day("2024-03-02"), snapshot: ledger(reportingIn: "USD", 0))
        form.text = "10"
        // A later state in the same default currency leaves the typed balance.
        emptied = form.follow(ledger(reportingIn: "USD", 1))
        #expect(!emptied)
        #expect(form.target == amount("10"))

        // The account still holds euros. What the 10 would be booked as has changed.
        emptied = form.follow(ledger(reportingIn: "JPY", 2))
        #expect(emptied)
        #expect(form.text == "")
        #expect(form.target == nil)
        #expect(form.isEdited, "The empty field is no balance to confirm either")
        // It is said once. A balance typed now is typed under yen and stays.
        emptied = form.follow(ledger(reportingIn: "JPY", 3))
        #expect(!emptied)
        form.text = "12"
        emptied = form.follow(ledger(reportingIn: "JPY", 4))
        #expect(!emptied)
        form.setDay(day("2024-03-04"), in: ledger(reportingIn: "JPY", 4))
        #expect(form.target == amount("12"))
        // Under yet another default currency it goes again, also when that is the account's
        // own currency and the balance needs no rate.
        emptied = form.follow(ledger(reportingIn: "EUR", 5))
        #expect(emptied)
        #expect(form.target == nil)

        // A field nobody typed into follows the ledger and says nothing.
        var untouched = BalanceForm(accountID: account.id, day: day("2024-03-02"), snapshot: ledger(reportingIn: "USD", 0))
        emptied = untouched.follow(ledger(reportingIn: "JPY", 2))
        #expect(!emptied)
        #expect(!untouched.isEdited)
        #expect(untouched.text == "0")
    }

    /// The sheet opens at 100,5. Another writer records an expense of 20, and Save is tapped
    /// with the field as it opened. The 100,5 went out as a target and came back as an
    /// adjustment of +20 that undid the expense.
    @Test func untouchedFieldIsNoTargetAndFollowsTheLedger() throws {
        let (snapshot, accountID) = ledger()
        let food = try #require(snapshot.categories.first)
        let spent = LedgerSnapshot(
            ledgerID: snapshot.ledgerID, reportingCurrency: "USD", accounts: snapshot.accounts,
            categories: snapshot.categories,
            entries: [Entry(
                id: UUID(), day: day("2024-03-02"), sequence: 0, kind: .expense,
                postings: [Posting(accountID: accountID, amount: amount("-20"))], categoryID: food.id,
                reportingAmount: amount("-20")
            )] + snapshot.entries,
            changeSequence: snapshot.changeSequence + 1
        )

        var form = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        #expect(!form.isEdited)
        #expect(form.text == "100,5")
        // Nothing was typed, so the field takes the balance the ledger holds now.
        form.follow(spent)
        #expect(!form.isEdited)
        #expect(form.text == "80,5")
        #expect(form.target == spent.balance(of: accountID, through: form.day))

        // The text field writes the text it was given back when it takes the focus. That is
        // no edit.
        var focused = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        focused.text = "100,5"
        #expect(!focused.isEdited)
        focused.follow(spent)
        #expect(focused.text == "80,5")

        // A typed balance is a statement about the real account. It stays, also when it is
        // typed back to what the field opened with.
        var typed = BalanceForm(accountID: accountID, day: day("2024-03-02"), snapshot: snapshot)
        typed.text = "100,"
        typed.text = "100,5"
        #expect(typed.isEdited)
        typed.follow(spent)
        #expect(typed.text == "100,5")
        #expect(typed.target == amount("100.5"))
        typed.setDay(day("2024-03-04"), in: spent)
        #expect(typed.text == "100,5")
    }
}
