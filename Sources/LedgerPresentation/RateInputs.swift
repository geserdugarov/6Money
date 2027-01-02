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

    /// A paste that one of the fields refused.
    public struct Refusal: Sendable, Equatable {
        /// What the screen says under the field.
        public let message: String
        /// Counts the refusals on this screen. The same text refused a second time is a new
        /// refusal, and the screen brings its line into view again.
        public let number: Int
    }

    private struct Refused: Sendable, Equatable {
        var pair: Pair
        var refusal: Refusal
    }

    private var texts: [Pair: String] = [:]
    private var refused: Refused?
    private var refusals = 0

    public init() {}

    /// What the field for one foreign currency holds while `target` is the default currency.
    public func text(for currency: String, in target: String) -> String {
        texts[Pair(currency: currency, target: target)] ?? ""
    }

    /// Takes what the field for one foreign currency holds now. A change of its text ends
    /// what was said about a paste it refused. A change of another field does not.
    public mutating func setText(_ text: String, for currency: String, in target: String) {
        let pair = Pair(currency: currency, target: target)
        if refused?.pair == pair, text != self.text(for: currency, in: target) {
            refused = nil
        }
        texts[pair] = text
    }

    /// Records that the field for one foreign currency refused a paste, with what to say.
    ///
    /// The refusal belongs to that field. It is shown with it and stays until that field
    /// changes: the field still holds what it held before the paste, and kept under one
    /// message for all the fields, the line went away when another rate was typed.
    public mutating func refuse(_ message: String, for currency: String, in target: String) {
        refusals += 1
        refused = Refused(
            pair: Pair(currency: currency, target: target), refusal: Refusal(message: message, number: refusals)
        )
    }

    /// The paste that the field for one foreign currency last refused, while its text is
    /// still what it was then. Nil for every other field.
    public func refusal(for currency: String, in target: String) -> Refusal? {
        refused?.pair == Pair(currency: currency, target: target) ? refused?.refusal : nil
    }

    /// The latest refusal, whichever field it is of.
    public var latestRefusal: Refusal? { refused?.refusal }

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
