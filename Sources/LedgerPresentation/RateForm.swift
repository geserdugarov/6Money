import Foundation
import LedgerCore

/// The rate editor in Settings between opening it and Save.
///
/// The field starts at the quote in effect on the form's day, and Save writes one for that
/// day. The form keeps the quote it started from and Save names it, so the ledger can refuse
/// a rate entered over a quote that another writer has replaced since: the field may still
/// hold the earlier rate, and saving it would put that rate back.
///
/// The number in the field is an amount of the default currency the form opened under. Save
/// names that currency too. With no quote on either side there is nothing to compare, and
/// 1,10 typed as dollars per euro was saved as 1,10 yen per euro once the default currency
/// had changed elsewhere.
public struct RateForm: Sendable, Equatable {
    public let currency: String
    /// The default currency the field is in: its number is units of this per unit of
    /// `currency`.
    public let reportingCurrency: String
    /// The day the form was opened on. It reads and saves the quote for that day, also when
    /// midnight passes while it is open.
    public let day: LedgerDay
    public var text: String
    /// The quote the field was last filled in from, or nil when none was in effect.
    public private(set) var seen: Rate?

    public init(currency: String, day: LedgerDay, snapshot: LedgerSnapshot) {
        self.currency = currency
        self.day = day
        reportingCurrency = snapshot.reportingCurrency
        seen = snapshot.quote(for: currency, on: day)
        text = seen.map { RatesScreen.fieldText($0.value) } ?? ""
    }

    /// Fills the field again from the ledger as it is now, after it refused a save. The next
    /// save then starts from the quote that is shown, in the default currency of that ledger.
    public mutating func reload(from snapshot: LedgerSnapshot) {
        self = RateForm(currency: currency, day: day, snapshot: snapshot)
    }

    /// Fills the field again after the ledger refused a rate because its default currency
    /// is another one by now, and returns what the form then says.
    ///
    /// The number that was typed is an amount of the earlier currency and goes. The field
    /// takes the quote the ledger holds in the currency it has now, which is the quote the
    /// next Save names, and stays empty where it holds none. The field was once emptied in
    /// both cases while the form kept that quote as seen. With USD changed to JPY and a
    /// euro rate of 150 saved somewhere else, the empty field took 120 and replaced the
    /// 150 without a second refusal, and nobody here had been shown it.
    public mutating func reloadAfterCurrencyChange(from snapshot: LedgerSnapshot) -> String {
        let earlier = reportingCurrency
        reload(from: snapshot)
        guard reportingCurrency != earlier else {
            // The file could not be read after the refusal, so the currency is not known.
            return LedgerError.currencyChanged.errorDescription ?? ""
        }
        let changed = "The default currency was changed to \(reportingCurrency) somewhere else while this rate was open, so nothing was saved."
        return seen == nil
            ? "\(changed) Enter the rate in \(reportingCurrency)."
            : "\(changed) The field now shows the rate the ledger holds in \(reportingCurrency). Check it before you change it."
    }

    /// False once the currency this form quotes is the ledger's default one.
    ///
    /// The list of rates offers foreign currencies only. While the ledger has no movements
    /// another writer can make this form's currency the default one, and it is then worth
    /// one of itself: it has no quote, and the ledger takes none for it. Filled in again
    /// from such a ledger, the form asked for euros per euro, and every Save was refused
    /// with a message that EUR is not a currency code. The screen shows `noQuoteText` in
    /// place of the field instead, and has nothing left to save.
    public func takesQuote(in snapshot: LedgerSnapshot) -> Bool {
        currency != snapshot.reportingCurrency
    }

    /// What the form says once its currency takes no quote.
    public var noQuoteText: String {
        "\(currency) is now the default currency, which needs no rate. Nothing was saved."
    }

    /// The command for Save, or nil while the field holds no number.
    public var command: LedgerCommand? {
        Amount(typed: text).map {
            .setRate(currency: currency, day: day, value: $0, replacing: .quote(seen, in: reportingCurrency))
        }
    }

    /// The day the saved rate takes effect, as the form says it under the field.
    ///
    /// That is the day the form opened on. Once midnight has passed it is no longer today,
    /// and a rate saved for it can already be followed by another that takes effect today.
    public func effectText(today: LedgerDay) -> String {
        day == today
            ? "Applies from today."
            : "Applies from \(PeriodText.longDay(day, currentYear: today.year)), the day this form was opened."
    }
}
