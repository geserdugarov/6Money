import Foundation
import Testing
@testable import LedgerCore

@Suite struct AmountTests {
    @Test func parsesTheGrammarAndNothingElse() {
        #expect(Amount(text: "0")?.text == "0")
        #expect(Amount(text: "3.50")?.text == "3.5")
        #expect(Amount(text: "-120.50")?.text == "-120.5")
        #expect(Amount(text: "007")?.text == "7")
        #expect(Amount(text: "-0.00")?.text == "0")
        #expect(Amount(text: "0.050")?.text == "0.05")
        #expect(Amount(text: "100")?.text == "100")
        for invalid in ["", "-", "+1", "1,5", "1e3", " 1", "1 ", "1.", ".5", "1.2.3", "--1", "१"] {
            #expect(Amount(text: invalid) == nil, "\(invalid) should be rejected")
        }
    }

    @Test func keepsNineteenFractionDigits() throws {
        let text = "12.3456789012345678901"
        let amount = try #require(Amount(text: text))
        #expect(amount.text == text)
        #expect(amount.digitCounts.integer == 2)
        #expect(amount.digitCounts.fraction == 19)
        #expect((amount + amount).text == "24.6913578024691357802")
        #expect(Amount(text: "0.05")?.digitCounts.integer == 1)
        #expect(Amount(text: "0")?.digitCounts.fraction == 0)
    }

    @Test func holdsValuesOfAnyLengthExactly() throws {
        for text in [
            "12345678901234567890123456789012345678",
            "1234567890123456789012345678901234567.891",
            "0.1234567890123456789012345678901234567891",
            "-99999999999999999999999999999999999999999999.00000000000000000000000000000000000001",
        ] {
            #expect(Amount(text: text)?.text == text)
        }
        #expect(Amount(text: "999999999999999.9999999999999999999")?.isWithinInputBounds == true)
        #expect(Amount(text: "1000000000000000")?.isWithinInputBounds == false)
        #expect(Amount(text: "0.00000000000000000001")?.isWithinInputBounds == false)
    }

    @Test func addsAndSubtractsExactly() throws {
        let a = try #require(Amount(text: "0.1"))
        let b = try #require(Amount(text: "0.2"))
        #expect((a + b).text == "0.3")
        #expect((a - b).text == "-0.1")
        #expect((a - a).isZero)
        #expect((a - a).isNegative == false)
        #expect((Amount.zero + a) == a)
        #expect(Amount(text: "999.5")! + Amount(text: "0.5")! == Amount(1000))
        #expect(Amount(text: "1000")! - Amount(text: "0.001")! == Amount(text: "999.999"))
        #expect(Amount(text: "-5")! + Amount(text: "7.25")! == Amount(text: "2.25"))
        #expect(Amount(text: "5")! - Amount(text: "7.25")! == Amount(text: "-2.25"))
        var total = Amount.zero
        for _ in 0..<1_000 {
            total += a
        }
        #expect(total.text == "100")
    }

    /// A valuation that needs more than 38 digits used to stop the app when it was summed.
    @Test func sumsValuationsThatNeedMoreThanThirtyEightDigits() throws {
        let balance = try #require(Amount(text: "1.0000000000000000001"))
        let value = balance.multiplied(by: balance)
        #expect(value.text == "1.00000000000000000020000000000000000001")
        #expect((value + Amount(10)).text == "11.00000000000000000020000000000000000001")

        // The largest accepted amount at the largest accepted rate, summed a million times over.
        let largest = try #require(Amount(text: "999999999999999.9999999999999999999"))
        let product = largest.multiplied(by: largest)
        #expect(product.text == "999999999999999999999999999999.99980000000000000000000000000000000001")
        #expect(product.multiplied(by: Amount(1_000_000)).text
            == "999999999999999999999999999999999800.00000000000000000000000000000001")
        #expect((product - product).isZero)
    }

    @Test func multipliesDividesAndRounds() throws {
        let six = try #require(Amount(text: "6"))
        let rate = try #require(Amount(text: "1.25"))
        let four = try #require(Amount(text: "4"))
        #expect(six.multiplied(by: rate).text == "7.5")
        #expect(six.negated.multiplied(by: rate).text == "-7.5")
        #expect(six.multiplied(by: .zero).isZero)
        #expect(six.divided(by: .zero, scale: 2) == nil)
        #expect(six.divided(by: four, scale: 2)?.text == "1.5")
        #expect(Amount(10).divided(by: Amount(3), scale: 2)?.text == "3.33")
        #expect(Amount(20).divided(by: Amount(3), scale: 2)?.text == "6.67")
        #expect(Amount(-20).divided(by: Amount(3), scale: 2)?.text == "-6.67")
        #expect(Amount(1).divided(by: Amount(8), scale: 2)?.text == "0.13")
        #expect(Amount(1).divided(by: Amount(3), scale: 0)?.text == "0")
        #expect(Amount(text: "0.5")?.divided(by: Amount(text: "0.004")!, scale: 2)?.text == "125")
        #expect(Amount(text: "0.004")?.divided(by: Amount(text: "0.5")!, scale: 4)?.text == "0.008")
        #expect(Amount(text: "2507318.60")?.rounded(toScale: 0).text == "2507319")
        #expect(Amount(text: "2.345")?.rounded(toScale: 2).text == "2.35")
        #expect(Amount(text: "-2.345")?.rounded(toScale: 2).text == "-2.35")
        #expect(Amount(text: "-0.004")?.rounded(toScale: 2).text == "0")
        #expect(Amount(text: "0.5")?.rounded(toScale: 0).text == "1")
        #expect(Amount(text: "0.004")?.rounded(toScale: 0).text == "0")
        #expect(Amount(text: "9.995")?.rounded(toScale: 2).text == "10")
        #expect(Amount(text: "2.5")?.rounded(toScale: 4).text == "2.5")
    }

    @Test func comparesByValue() throws {
        let a = try #require(Amount(text: "3.50"))
        let b = try #require(Amount(text: "3.5"))
        let minusOne = try #require(Amount(text: "-1"))
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(minusOne < .zero)
        #expect(Amount(5) > Amount(4))
        #expect(Amount(text: "0.05")! < Amount(text: "0.5")!)
        #expect(Amount(text: "-0.5")! < Amount(text: "-0.05")!)
        #expect(Amount(text: "100")! < Amount(text: "100.5")!)
        #expect(Amount(Int.min).text == "\(Int.min)")
        #expect(Amount(text: "12.5")?.approximateValue == 12.5)
    }

    /// Checks the digit arithmetic against Foundation's decimal type on values both can hold.
    @Test func agreesWithFoundationDecimalOnRandomValues() throws {
        var state: UInt64 = 0x6D6F_6E65_7936
        func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        func randomText() -> String {
            let integer = next() % 1_000_000_000
            let fractionDigits = Int(next() % 10)
            var text = next() % 3 == 0 ? "-\(integer)" : "\(integer)"
            if fractionDigits > 0 {
                let fraction = String(next() % 1_000_000_000)
                text += "." + String(repeating: "0", count: 9 - fraction.count).appending(fraction).prefix(fractionDigits)
            }
            return text
        }
        let posix = Locale(identifier: "en_US_POSIX")
        func reference(_ text: String) throws -> Decimal {
            try #require(Decimal(string: text, locale: posix))
        }
        func canonical(_ value: Decimal) throws -> String {
            var copy = value
            return try #require(Amount(text: NSDecimalString(&copy, posix))).text
        }

        for _ in 0..<2_000 {
            let left = randomText(), right = randomText()
            let a = try #require(Amount(text: left)), b = try #require(Amount(text: right))
            let x = try reference(left), y = try reference(right)
            #expect((a + b).text == (try canonical(x + y)), "\(left) + \(right)")
            #expect((a - b).text == (try canonical(x - y)), "\(left) - \(right)")
            #expect(a.multiplied(by: b).text == (try canonical(x * y)), "\(left) × \(right)")
            #expect((a < b) == (x < y), "\(left) < \(right)")
            #expect((a == b) == (x == y), "\(left) == \(right)")

            var source = x.magnitude, rounded = Decimal()
            NSDecimalRound(&rounded, &source, 2, .plain)
            #expect(a.rounded(toScale: 2).magnitude.text == (try canonical(rounded)), "round \(left)")

            // A quotient at scale 2 times the divisor lands within half a cent's worth of it.
            if let quotient = a.divided(by: b, scale: 2) {
                let error = (quotient.multiplied(by: b) - a).magnitude
                let bound = b.magnitude.multiplied(by: try #require(Amount(text: "0.005")))
                #expect(error <= bound, "\(left) ÷ \(right)")
            } else {
                #expect(b.isZero)
            }
        }
    }
}
