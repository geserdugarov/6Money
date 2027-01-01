import Foundation
import LedgerCore

/// Turns exact amounts into the text a screen shows: `2 507 318,60 ₽`.
public enum AmountFormat {
    public enum Fraction: Sendable {
        /// Rounded to whole units.
        case whole
        /// Two fraction digits, hidden when both are zero.
        case upToTwo
        /// Like `upToTwo`, for a single movement. An amount too small to show in two digits
        /// keeps its sign and shows its first two significant digits, `−0,0005`, where
        /// rounding would leave a bare 0 that says nothing of which way the money went.
        case upToTwoKeepingSmall
        /// Every stored digit.
        case exact
    }

    /// A no-break space. The narrow one nearly vanishes beside a 1 at list sizes.
    public static let groupSeparator = "\u{00A0}"
    public static let decimalSeparator = ","
    public static let minus = "\u{2212}"

    public static func string(
        _ amount: Amount, currency: String? = nil, fraction: Fraction = .upToTwo, showPlus: Bool = false
    ) -> String {
        let rounded: Amount
        switch fraction {
        case .whole: rounded = amount.rounded(toScale: 0)
        case .upToTwo: rounded = amount.rounded(toScale: 2)
        case .upToTwoKeepingSmall:
            let cents = amount.rounded(toScale: 2)
            if cents.isZero, !amount.isZero {
                // Below half a cent the text reads `0.000…`. Keep two digits past the zeros.
                let zeros = amount.magnitude.text.dropFirst(2).prefix { $0 == "0" }.count
                rounded = amount.rounded(toScale: zeros + 2)
            } else {
                rounded = cents
            }
        case .exact: rounded = amount
        }

        let parts = rounded.magnitude.text.split(separator: ".", omittingEmptySubsequences: false)
        var text = grouped(String(parts[0]))
        if parts.count > 1 {
            var digits = String(parts[1])
            if fraction == .upToTwo || fraction == .upToTwoKeepingSmall, digits.count == 1 {
                digits += "0"
            }
            text += decimalSeparator + digits
        }
        if rounded.isNegative {
            text = minus + text
        } else if showPlus, rounded.isPositive {
            text = "+" + text
        }
        if let currency {
            text += "\u{00A0}" + CurrencySymbol.symbol(for: currency)
        }
        return text
    }

    private static func grouped(_ digits: String) -> String {
        var result = ""
        for (offset, character) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % 3 == 0 {
                result += groupSeparator
            }
            result.append(character)
        }
        return result
    }
}

extension Amount {
    /// Reads what a person types or pastes into a number field: digits with a comma or a
    /// point, either minus sign, and a space between digit groups.
    ///
    /// A space is taken only where a grouped number has one: before each full group of
    /// three digits in the whole part, as in `2 507 318,60`. Anywhere else it sets two
    /// numbers apart, and taking it out would join them into an amount nobody entered:
    /// `1,25` and `9` pasted on two lines were saved as a rate of 1,259. A line break or a
    /// tab is never a group separator. Space around the number is not part of it.
    public init?(typed text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2212}", with: "-")
        let negative = trimmed.hasPrefix("-")
        let parts = trimmed.dropFirst(negative ? 1 : 0)
            .split(omittingEmptySubsequences: false) { $0 == "," || $0 == "." }
        // The whole part in its groups. Ungrouped, it is one group of any length.
        let groups = parts[0].split(omittingEmptySubsequences: false, whereSeparator: Amount.groupSeparators.contains)
        if groups.count > 1 {
            guard (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                return nil
            }
        }
        // What is left goes through the one grammar every amount is read by. It refuses a
        // space that is still there, as in the fraction, and a second separator.
        let fraction = parts.dropFirst().map { "." + $0 }.joined()
        self.init(text: (negative ? "-" : "") + groups.joined() + fraction)
    }

    /// The spaces a grouped number is written with: the plain one, the no-break space this
    /// app shows, and the narrow ones other apps use.
    private static let groupSeparators: Set<Character> = [" ", "\u{00A0}", "\u{202F}", "\u{2009}"]
}

public enum CurrencySymbol {
    private static let symbols: [String: String] = [
        "RUB": "₽", "USD": "$", "EUR": "€", "KZT": "₸", "GBP": "£", "JPY": "¥", "CNY": "¥",
        "UAH": "₴", "BYN": "Br", "TRY": "₺", "INR": "₹", "KRW": "₩", "GEL": "₾", "AMD": "֏",
        "ILS": "₪", "THB": "฿", "VND": "₫", "PLN": "zł", "BTC": "₿", "KGS": "с", "UZS": "soʻm",
    ]

    /// The currency's sign, or its code when no sign is known.
    public static func symbol(for code: String) -> String {
        symbols[code] ?? code
    }
}
