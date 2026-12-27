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
}
