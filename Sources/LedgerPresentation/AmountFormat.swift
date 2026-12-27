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
    /// Reads what a person types into a number field: digits with a comma or a point,
    /// either minus sign, and any spaces between digit groups.
    public init?(typed text: String) {
        let cleaned = text
            .replacingOccurrences(of: ",", with: ".")
            .filter { !$0.isWhitespace && $0 != "\u{202F}" && $0 != "\u{00A0}" }
            .replacingOccurrences(of: "\u{2212}", with: "-")
        self.init(text: cleaned)
    }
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
