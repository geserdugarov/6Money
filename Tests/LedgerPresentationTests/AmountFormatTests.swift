import Foundation
import LedgerCore
import Testing
@testable import LedgerPresentation

func amount(_ text: String) -> Amount {
    Amount(text: text)!
}

func day(_ iso: String) -> LedgerDay {
    LedgerDay(iso: iso)!
}

@Suite struct AmountFormatTests {
    private let thin = AmountFormat.groupSeparator
    private let gap = "\u{00A0}"

    @Test func groupsAndHidesAZeroFraction() {
        #expect(AmountFormat.string(amount("58304"), currency: "RUB") == "58\(thin)304\(gap)₽")
        #expect(AmountFormat.string(amount("2507318.60"), currency: "RUB") == "2\(thin)507\(thin)318,60\(gap)₽")
        #expect(AmountFormat.string(amount("26815.39")) == "26\(thin)815,39")
        #expect(AmountFormat.string(amount("0.5")) == "0,50")
        #expect(AmountFormat.string(amount("999")) == "999")
        #expect(AmountFormat.string(amount("1000")) == "1\(thin)000")
        #expect(AmountFormat.string(.zero, currency: "USD") == "0\(gap)$")
    }

    @Test func roundsForDisplayOnly() {
        #expect(AmountFormat.string(amount("2507318.60"), currency: "RUB", fraction: .whole)
            == "2\(thin)507\(thin)319\(gap)₽")
        #expect(AmountFormat.string(amount("4.4999999999999999999")) == "4,50")
        #expect(AmountFormat.string(amount("12.3456789012345678901"), fraction: .exact)
            == "12,3456789012345678901")
    }

    @Test func marksSignsAndUnknownCurrencies() {
        #expect(AmountFormat.string(amount("-1234567.65"), currency: "RUB")
            == "\(AmountFormat.minus)1\(thin)234\(thin)567,65\(gap)₽")
        #expect(AmountFormat.string(amount("-0.001")) == "0")
        #expect(AmountFormat.string(amount("5"), showPlus: true) == "+5")
        #expect(AmountFormat.string(amount("7"), currency: "XTS") == "7\(gap)XTS")
        #expect(AmountFormat.string(amount("3082006"), currency: "KZT") == "3\(thin)082\(thin)006\(gap)₸")
    }

    /// A movement below a cent used to round to a bare 0, the same for money in and money out.
    @Test func smallMovementKeepsItsSignAndDigits() {
        func movement(_ text: String, currency: String? = nil) -> String {
            AmountFormat.string(amount(text), currency: currency, fraction: .upToTwoKeepingSmall, showPlus: true)
        }
        #expect(movement("-0.0005", currency: "BTC") == "\(AmountFormat.minus)0,0005\(gap)₿")
        #expect(movement("0.0005", currency: "BTC") == "+0,0005\(gap)₿")
        #expect(movement("-0.0001234567890123456") == "\(AmountFormat.minus)0,00012")
        #expect(movement("0.00499") == "+0,005")
        #expect(movement("-0.0000000000000000001") == "\(AmountFormat.minus)0,0000000000000000001")
        // From half a cent up, and for whole amounts, it reads like any other amount.
        #expect(movement("0.005") == "+0,01")
        #expect(movement("-12.5") == "\(AmountFormat.minus)12,50")
        #expect(movement("-3") == "\(AmountFormat.minus)3")
        #expect(movement("0") == "0")
        // Totals keep rounding to cents.
        #expect(AmountFormat.string(amount("-0.0005"), currency: "BTC") == "0\(gap)₿")
    }

    /// Every space was taken out of a typed number before it was read. `1,25` and `9` pasted
    /// on two lines into the rate field read `1,25 9` and were saved as 1,259.
    @Test func typedNumberTakesSpacesOnlyBetweenDigitGroups() {
        func typed(_ text: String) -> String? {
            Amount(typed: text)?.text
        }
        #expect(typed("1250,5") == "1250.5")
        #expect(typed("1250.5") == "1250.5")
        #expect(typed("\(AmountFormat.minus)0,5") == "-0.5")
        #expect(typed("-12") == "-12")
        // A grouped number, with any of the spaces one is written with. What the app shows
        // can be pasted back.
        #expect(typed("2 507 318,60") == "2507318.6")
        #expect(typed("1\u{00A0}250") == "1250")
        #expect(typed("12\u{202F}345\u{2009}678,9") == "12345678.9")
        #expect(typed(AmountFormat.string(amount("-1234567.65"))) == "-1234567.65")
        // Space around the number is not part of it.
        #expect(typed(" 1,25\n") == "1.25")
        #expect(typed("  1 250  ") == "1250")

        // Two numbers side by side are not one.
        for text in ["1,25\n9", "1,25 9", "1.25\u{00A0}9", "0,5 000", "1\n250", "1\t250", "3\r\n000"] {
            #expect(typed(text) == nil, "\(text.debugDescription)")
        }
        // Neither are groups that no grouped number has.
        for text in ["1 25", "12 34", "1250 000", "1 0000", "1  000", "1 000 00", " 1 2 3 ", "- 5", "1 ,5", "1, 5"] {
            #expect(typed(text) == nil, "\(text.debugDescription)")
        }
        // As before: one separator, digits on both sides of it, and nothing else.
        for text in ["", " ", ",5", "5,", "1,2,3", "1,234.56", "abc", "5 $", "+5"] {
            #expect(typed(text) == nil, "\(text.debugDescription)")
        }

        // The three fields that read a typed number share the rule.
        var inputs = RateInputs()
        inputs.setText("1,25\n9", for: "EUR", in: "USD")
        inputs.setText("1 250", for: "JPY", in: "USD")
        #expect(inputs.rates(for: ["EUR", "JPY"], in: "USD") == ["JPY": amount("1250")])
        let snapshot = LedgerSnapshot(ledgerID: UUID(), reportingCurrency: "USD")
        var rate = RateForm(currency: "EUR", day: day("2024-03-02"), snapshot: snapshot)
        rate.text = "1,25 9"
        #expect(rate.command == nil)
        rate.text = "1,259"
        #expect(rate.command != nil)
        var balance = BalanceForm(accountID: UUID(), day: day("2024-03-02"), snapshot: snapshot)
        balance.text = "1 000,5\n2"
        #expect(balance.target == nil)
        balance.text = "1 000,5"
        #expect(balance.target == amount("1000.5"))
    }

    @Test func typedRatesBelongToTheirCurrencyPair() {
        var inputs = RateInputs()
        inputs.setText("1,25", for: "EUR", in: "USD")
        inputs.setText("abc", for: "GBP", in: "USD")
        #expect(inputs.text(for: "EUR", in: "USD") == "1,25")
        #expect(inputs.rates(for: ["EUR", "GBP", "CHF"], in: "USD") == ["EUR": amount("1.25")])

        // 1.25 was USD per EUR. Under JPY the field is empty and no rate is offered.
        #expect(inputs.text(for: "EUR", in: "JPY") == "")
        #expect(inputs.rates(for: ["EUR"], in: "JPY").isEmpty)
        inputs.setText("160", for: "EUR", in: "JPY")
        #expect(inputs.rates(for: ["EUR"], in: "JPY") == ["EUR": amount("160")])
        // Back under USD the first quote is still there.
        #expect(inputs.rates(for: ["EUR"], in: "USD") == ["EUR": amount("1.25")])
    }

    /// The import screen kept one message for all its rate fields and took it away when any
    /// of them changed. A paste refused over a euro rate stopped being mentioned once a
    /// pound rate was typed, with the euro field still holding what it held before. The
    /// same paste refused again left the message as it was, so nothing brought it back
    /// into view.
    @Test func refusedPasteBelongsToItsRateField() {
        var inputs = RateInputs()
        inputs.setText("1,25", for: "EUR", in: "USD")
        #expect(inputs.latestRefusal == nil)
        #expect(inputs.refusal(for: "EUR", in: "USD") == nil)

        inputs.refuse("Nothing was pasted.", for: "EUR", in: "USD")
        let first = inputs.refusal(for: "EUR", in: "USD")
        #expect(first?.message == "Nothing was pasted.")
        #expect(inputs.latestRefusal == first)
        #expect(inputs.refusal(for: "GBP", in: "USD") == nil)
        #expect(inputs.refusal(for: "EUR", in: "JPY") == nil)
        #expect(inputs.text(for: "EUR", in: "USD") == "1,25")

        // Another field changes, under this default currency and under another one.
        inputs.setText("1,4", for: "GBP", in: "USD")
        inputs.setText("160", for: "EUR", in: "JPY")
        #expect(inputs.refusal(for: "EUR", in: "USD") == first)
        // The field is given the text it holds, as a field is when it takes the keyboard.
        inputs.setText("1,25", for: "EUR", in: "USD")
        #expect(inputs.refusal(for: "EUR", in: "USD") == first)

        // The same paste again is another refusal, for the screen to show again.
        inputs.refuse("Nothing was pasted.", for: "EUR", in: "USD")
        let second = inputs.refusal(for: "EUR", in: "USD")
        #expect(second?.message == first?.message)
        #expect(second != first)
        #expect((second?.number ?? 0) > (first?.number ?? 0))

        // A refusal in another field takes its place: the screen says it under that one.
        inputs.refuse("Nothing was pasted.", for: "GBP", in: "USD")
        #expect(inputs.refusal(for: "EUR", in: "USD") == nil)
        #expect(inputs.refusal(for: "GBP", in: "USD") == inputs.latestRefusal)
        #expect((inputs.latestRefusal?.number ?? 0) > (second?.number ?? 0))

        // It ends when its own field changes.
        inputs.setText("1,2", for: "EUR", in: "USD")
        #expect(inputs.latestRefusal != nil)
        inputs.setText("1,45", for: "GBP", in: "USD")
        #expect(inputs.latestRefusal == nil)
        #expect(inputs.refusal(for: "GBP", in: "USD") == nil)
        #expect(inputs.rates(for: ["EUR", "GBP"], in: "USD") == ["EUR": amount("1.2"), "GBP": amount("1.45")])
    }
}
