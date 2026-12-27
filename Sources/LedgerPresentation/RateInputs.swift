import Foundation
import LedgerCore

/// Exchange rates as they are typed before the ledger holds them, as on the import screen.
///
/// Each text belongs to the pair it was typed for: units of a target currency per unit of a
/// foreign one. A quote typed as USD per EUR is not read as JPY per EUR when the target
/// changes. It waits under USD and comes back with it, the way stored rates do.
public struct RateInputs: Sendable, Equatable {
    private struct Pair: Hashable, Sendable {
        var currency: String
        var target: String
    }

    private var texts: [Pair: String] = [:]

    public init() {}

    /// What the field for one foreign currency holds while `target` is the default currency.
    public func text(for currency: String, in target: String) -> String {
        texts[Pair(currency: currency, target: target)] ?? ""
    }

    public mutating func setText(_ text: String, for currency: String, in target: String) {
        texts[Pair(currency: currency, target: target)] = text
    }

    /// The quotes typed in `target` for these currencies. A field that is empty or holds no
    /// number is left out, and the import then asks for that rate.
    public func rates(for currencies: [String], in target: String) -> [String: Amount] {
        var rates: [String: Amount] = [:]
        for currency in currencies {
            if let value = Amount(typed: text(for: currency, in: target)) {
                rates[currency] = value
            }
        }
        return rates
    }
}
