import Foundation
import LedgerCore

/// The rate editor in Settings between opening it and Save.
///
/// The field starts at the quote in effect on the form's day, and Save writes one for that
/// day. The form keeps the quote it started from and Save names it, so the ledger can refuse
/// a rate entered over a quote that another writer has replaced since: the field may still
/// hold the earlier rate, and saving it would put that rate back.
public struct RateForm: Sendable, Equatable {
    public let currency: String
    /// The day the form was opened on. It reads and saves the quote for that day, also when
    /// midnight passes while it is open.
    public let day: LedgerDay
    public var text: String
    /// The quote the field was last filled in from, or nil when none was in effect.
    public private(set) var seen: Rate?

    public init(currency: String, day: LedgerDay, snapshot: LedgerSnapshot) {
        self.currency = currency
        self.day = day
        seen = snapshot.quote(for: currency, on: day)
        text = seen.map { RatesScreen.fieldText($0.value) } ?? ""
    }

    /// Fills the field again from the ledger as it is now, after it refused a save. The next
    /// save then starts from the quote that is shown.
    public mutating func reload(from snapshot: LedgerSnapshot) {
        self = RateForm(currency: currency, day: day, snapshot: snapshot)
    }

    /// The command for Save, or nil while the field holds no number.
    public var command: LedgerCommand? {
        Amount(typed: text).map {
            .setRate(currency: currency, day: day, value: $0, replacing: .quote(seen))
        }
    }
}
