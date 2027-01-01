import Foundation
import LedgerCore

/// What the import screen says, and names from then on, after the ledger refused an import
/// whose rates would take over from a quote the screen had not shown.
///
/// The import screen asks for its rates and shows none that the ledger holds. A ledger
/// without accounts can still hold one, saved somewhere else, and the import's rate for a
/// currency is saved over the quote in effect on the balance day. The ledger refuses that
/// for a quote the import does not name. The screen then shows the quote, here, and the
/// next import names it: the rate entered on the screen replaces one that has been seen.
public struct ImportRateNotice: Sendable, Equatable {
    /// The quotes the ledger holds, in effect on the batch's balance day for a currency the
    /// batch brings a rate for, that differ from the ones the import named.
    public let unseen: [Rate]
    /// What the next import names: the quotes in effect now for the batch's currencies, in
    /// the default currency the import was prepared under.
    public let shown: ReplacedValuation
    /// Names each unseen quote and what importing does to it. Nil when there is none to
    /// name: the ledger on screen holds what the import named, as it does when the file
    /// could not be read after the refusal.
    public let message: String?

    /// `snapshot` is the ledger as the screen shows it after the refusal.
    public init(batch: ImportBatch, named: ReplacedValuation, snapshot: LedgerSnapshot) {
        // Quotes are read in the default currency. Under another one than the batch's, or
        // than the one the import was prepared under, the ledger shows none to compare.
        guard snapshot.reportingCurrency == named.reportingCurrency,
              snapshot.reportingCurrency == batch.reportingCurrency else {
            unseen = []
            shown = named
            message = nil
            return
        }
        var held: [Rate] = []
        var unseen: [Rate] = []
        for rate in batch.rates {
            let quote = snapshot.quote(for: rate.currency, on: batch.cutoffDay)
            if let quote {
                held.append(quote)
            }
            if let quote, quote != named.quote(for: rate.currency, on: batch.cutoffDay) {
                unseen.append(quote)
            }
        }
        self.unseen = unseen
        shown = ReplacedValuation(reportingCurrency: named.reportingCurrency, rates: held)
        guard !unseen.isEmpty else {
            message = nil
            return
        }
        let quotes = unseen.map { quote in
            let value = AmountFormat.string(quote.value, currency: snapshot.reportingCurrency, fraction: .exact)
            return "1 \(quote.currency) = \(value) from \(PeriodText.longDay(quote.day)) \(quote.day.year)"
        }
        let one = unseen.count == 1
        message = "The ledger already holds \(one ? "a rate" : "rates") saved somewhere else: "
            + quotes.joined(separator: ", ") + ". Importing puts the \(one ? "rate" : "rates") entered above in "
            + "\(one ? "its" : "their") place from the balance day on, so nothing was imported yet. "
            + "Check the rates, then import again."
    }
}
