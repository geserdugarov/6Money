import Foundation

public struct AccountDraft: Sendable, Equatable {
    public var name: String
    public var currency: String
    public var icon: String
    public var color: String

    public init(name: String, currency: String, icon: String, color: String) {
        self.name = name
        self.currency = currency
        self.icon = icon
        self.color = color
    }
}

public struct CategoryDraft: Sendable, Equatable {
    public var kind: CategoryKind
    public var parentID: UUID?
    public var name: String
    public var icon: String
    public var color: String

    public init(kind: CategoryKind, parentID: UUID? = nil, name: String, icon: String, color: String) {
        self.kind = kind
        self.parentID = parentID
        self.name = name
        self.icon = icon
        self.color = color
    }
}

/// What the entry form submits. The ledger turns it into signed postings.
public struct EntryDraft: Sendable, Equatable {
    public var kind: EntryKind
    public var day: LedgerDay
    /// The account for income, expense, and adjustment, or a transfer's source.
    public var accountID: UUID
    /// A positive magnitude in the account's currency. For an adjustment, the signed change.
    /// An edit that leaves the postings alone may repeat a zero the entry was imported with.
    public var amount: Amount
    public var categoryID: UUID?
    public var counterAccountID: UUID?
    /// What the destination receives. Required when the two accounts differ in currency.
    /// Within one currency it defaults to `amount`, or to what an unchanged transfer already
    /// credits.
    public var counterAmount: Amount?
    public var note: String
    public var origin: AdjustmentOrigin?

    public init(
        kind: EntryKind, day: LedgerDay, accountID: UUID, amount: Amount, categoryID: UUID? = nil,
        counterAccountID: UUID? = nil, counterAmount: Amount? = nil, note: String = "",
        origin: AdjustmentOrigin? = nil
    ) {
        self.kind = kind
        self.day = day
        self.accountID = accountID
        self.amount = amount
        self.categoryID = categoryID
        self.counterAccountID = counterAccountID
        self.counterAmount = counterAmount
        self.note = note
        self.origin = origin
    }
}

/// A draft after validation, ready to store.
public struct ResolvedEntry: Sendable, Equatable {
    public var kind: EntryKind
    public var day: LedgerDay
    public var postings: [Posting]
    public var categoryID: UUID?
    public var categoryAmount: Money?
    public var reportingAmount: Amount
    public var note: String
    public var origin: AdjustmentOrigin?
}

/// The quote a new rate takes over from: the one in effect for its currency on its day when
/// the rate was entered.
public enum ReplacedQuote: Sendable, Equatable {
    /// The quote in the store's published snapshot, which is what the caller last saw.
    case published
    /// The quote the rate's editor was filled in from, or nil when none was in effect, and
    /// the default currency that editor read it in. The rate it sends is a number of units
    /// of that currency. Under another default currency the same number is another rate, so
    /// the command is refused with `currencyChanged`, also when neither currency has a quote
    /// to tell the two apart by.
    case quote(Rate?, in: String)
}

/// Every change to a ledger. The store commits each one in a single transaction.
///
/// A command that replaces or removes a record takes a `revision`: the revision the record had
/// when its editor, or the row the command was sent from, was filled in from it. Left out, it
/// is the revision in the store's published snapshot, which is what the caller last saw. A
/// record saved again since then is left as it is and the command fails, with
/// `accountChanged`, `categoryChanged` or `entryChanged`. A rate names the quote it takes
/// over from in the same way, and fails with `rateChanged`. The default currency names the
/// one it replaces, and fails with `reportingCurrencyChanged`. So does an import, which sets
/// the default currency too.
public enum LedgerCommand: Sendable {
    case createAccount(AccountDraft)
    /// Replaces an account's name, currency, icon and color with a draft. A draft that changes
    /// only the icon repeats the name and currency its editor loaded, and would otherwise put
    /// those back over a newer rename or change of currency.
    case updateAccount(UUID, AccountDraft, revision: Int? = nil)
    case setDefaultAccount(UUID)
    case setAccountArchived(UUID, Bool)
    case createCategory(CategoryDraft)
    /// Replaces a category's name, icon and color with a draft, like `updateAccount`.
    case updateCategory(UUID, CategoryDraft, revision: Int? = nil)
    case setCategoryArchived(UUID, Bool)
    case recordEntry(EntryDraft)
    /// Replaces an entry with a draft. A draft that changes only the note repeats the amount
    /// its editor loaded, and would otherwise put that back with it.
    case updateEntry(UUID, EntryDraft, revision: Int? = nil)
    /// Removes an entry and its postings. The deletion is of the entry as it was shown: one
    /// that was 5 USD on screen and has since become 750 USD is not removed unseen.
    case deleteEntry(UUID, revision: Int? = nil)
    /// Posts the difference between `target` and the account's balance on `day`.
    case setBalance(accountID: UUID, target: Amount, day: LedgerDay, note: String)
    /// Saves the quote for a currency that takes effect on `day`. Its editor started from
    /// the quote in effect that day, and a field saved as it opened repeats that quote. When
    /// another writer has saved a different one since, the command is refused: it would put
    /// the earlier rate back over the newer one.
    case setRate(currency: String, day: LedgerDay, value: Amount, replacing: ReplacedQuote = .published)
    /// Changes the default currency, which a ledger allows while it has no movements.
    /// `replacing` is the currency its editor opened on. Left out, it is the one in the
    /// store's published snapshot. When another writer has changed the currency since, the
    /// command is refused: a field saved as it opened would put the earlier currency back,
    /// and the quotes entered in it with it.
    case setReportingCurrency(String, replacing: String? = nil)
    /// Fills an empty ledger from a file and makes the batch's currency the default one.
    /// `replacing` is the default currency the import was prepared under: the one its screen
    /// started from and showed beside its own. Left out, it is the one in the store's
    /// published snapshot. When another writer has changed the currency since, the command
    /// is refused like a change of the default currency: a screen that took its currency
    /// from the ledger would put the earlier one back, and the imported entries would then
    /// keep it from being corrected.
    case importBatch(ImportBatch, replacing: String? = nil)
    case deleteAllData
}

public enum LedgerError: Error, Equatable, Sendable {
    case emptyName
    case invalidCurrency(String)
    case unknownAccount
    case unknownCategory
    case unknownEntry
    case amountNotPositive
    case amountOutOfBounds
    case categoryRequired
    case categoryKindMismatch
    /// An archived category, or one under an archived parent, takes no new entries. An entry
    /// already filed under it stays there.
    case categoryArchived
    case subcategoryNeedsTopLevelParent
    case sameAccountTransfer
    case counterAmountRequired
    /// A new or changed transfer between two accounts in one currency names two amounts.
    /// Only a transfer that an import left with two keeps them.
    case transferAmountsDiffer
    case missingRate(String)
    case rateNotPositive
    case currencyLocked
    /// Another writer changed the unit of a pending amount or quote.
    case currencyChanged
    /// The entry was saved again after the draft that would replace it was started, or after
    /// it was shown where the delete was sent from.
    case entryChanged
    /// The account was saved again after the draft that would replace it was started.
    case accountChanged
    /// The category was saved again after the draft that would replace it was started.
    case categoryChanged
    /// The quote in effect was saved again after the rate that would take over from it was
    /// started.
    case rateChanged
    /// The default currency was changed after the editor or the import that would replace
    /// it was opened.
    case reportingCurrencyChanged
    /// The ledger holds an account, category or entry in the last place an order has, so
    /// a new one cannot be put after it. No ledger made by the app or an import gets there.
    case orderExhausted
    /// An archived account cannot be starred or take new postings. Its entries stay editable.
    case accountArchived
    case ledgerNotEmpty
    case nothingToAdjust
    /// A balance adjustment keeps its account and amount. Only its day and note can change,
    /// and only the balance action records one.
    case adjustmentIsFixed
    /// An import batch that holds nothing, or that would leave the ledger unreadable.
    case invalidImport(String)
    /// Another writer deleted all data since this store last read the file, so the IDs its
    /// caller holds belong to a ledger that is gone. The store takes no command until the
    /// caller refreshes it.
    case ledgerReplaced
}

extension LedgerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Enter a name."
        case .invalidCurrency(let code): return "\(code) is not a currency code. Use three to six capital letters."
        case .unknownAccount: return "That account no longer exists."
        case .unknownCategory: return "That category no longer exists."
        case .unknownEntry: return "That entry no longer exists."
        case .amountNotPositive: return "Enter an amount greater than zero."
        case .amountOutOfBounds: return "That amount has too many digits."
        case .categoryRequired: return "Choose a category."
        case .categoryKindMismatch: return "That category does not match the entry type."
        case .categoryArchived: return "That category is archived. Choose another one, or restore it first."
        case .subcategoryNeedsTopLevelParent: return "A subcategory can only sit under a top-level category."
        case .sameAccountTransfer: return "Choose two different accounts."
        case .counterAmountRequired: return "Enter the amount the other account receives."
        case .transferAmountsDiffer: return "A transfer between two accounts in one currency moves one amount. Enter the same amount for both."
        case .missingRate(let code): return "Set an exchange rate for \(code) in Settings first."
        case .rateNotPositive: return "Enter a rate greater than zero."
        case .currencyLocked: return "An account that has held entries keeps its currency."
        case .currencyChanged: return "A currency changed while you were editing. Check the currencies and enter the amount again."
        case .entryChanged: return "This entry was changed somewhere else while it was open here, so nothing was saved or deleted. Check it as it is now and make your change again."
        case .accountChanged: return "This account was changed somewhere else while it was open here, so nothing was saved. Check it as it is now and make your change again."
        case .categoryChanged: return "This category was changed somewhere else while it was open here, so nothing was saved. Check it as it is now and make your change again."
        case .rateChanged: return "This rate was changed somewhere else while it was open here, so nothing was saved. Check it as it is now and make your change again."
        case .orderExhausted: return "The ledger file has a record in the last place its order can hold, so nothing can be added after it."
        case .reportingCurrencyChanged: return "The default currency was changed somewhere else while it was open here, so nothing was saved. Check it as it is now and make your change again."
        case .accountArchived: return "Restore the archived account first."
        case .ledgerNotEmpty: return "This needs an empty ledger. Delete the data first."
        case .nothingToAdjust: return "The balance already matches."
        case .adjustmentIsFixed: return "A balance adjustment keeps its account and amount. Change its day or note, or correct the balance again."
        case .invalidImport(let reason): return "This import cannot be saved. \(reason)"
        case .ledgerReplaced: return "The ledger was reset from somewhere else, so nothing was saved. Check what is on screen now and try again."
        }
    }
}
