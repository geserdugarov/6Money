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

/// Every change to a ledger. The store commits each one in a single transaction.
public enum LedgerCommand: Sendable {
    case createAccount(AccountDraft)
    case updateAccount(UUID, AccountDraft)
    case setDefaultAccount(UUID)
    case setAccountArchived(UUID, Bool)
    case createCategory(CategoryDraft)
    case updateCategory(UUID, CategoryDraft)
    case setCategoryArchived(UUID, Bool)
    case recordEntry(EntryDraft)
    /// Replaces an entry with a draft. `revision` is the revision the entry had when the draft
    /// was started from it, as an editor holds it. Left out, it is the revision in the store's
    /// published snapshot, which is what the caller last saw. An entry saved since then is
    /// left as it is and the command fails with `entryChanged`: a draft that changes only
    /// the note would otherwise put the earlier amount back with it.
    case updateEntry(UUID, EntryDraft, revision: Int? = nil)
    case deleteEntry(UUID)
    /// Posts the difference between `target` and the account's balance on `day`.
    case setBalance(accountID: UUID, target: Amount, day: LedgerDay, note: String)
    case setRate(currency: String, day: LedgerDay, value: Amount)
    case setReportingCurrency(String)
    case importBatch(ImportBatch)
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
    case subcategoryNeedsTopLevelParent
    case sameAccountTransfer
    case counterAmountRequired
    case missingRate(String)
    case rateNotPositive
    case currencyLocked
    /// Another writer changed the unit of a pending amount or quote.
    case currencyChanged
    /// The entry was saved again after the draft that would replace it was started.
    case entryChanged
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
        case .subcategoryNeedsTopLevelParent: return "A subcategory can only sit under a top-level category."
        case .sameAccountTransfer: return "Choose two different accounts."
        case .counterAmountRequired: return "Enter the amount the other account receives."
        case .missingRate(let code): return "Set an exchange rate for \(code) in Settings first."
        case .rateNotPositive: return "Enter a rate greater than zero."
        case .currencyLocked: return "An account that has held entries keeps its currency."
        case .currencyChanged: return "A currency changed while you were editing. Check the currencies and enter the amount again."
        case .entryChanged: return "This entry was changed somewhere else while it was open here, so nothing was saved. Check it as it is now and make your change again."
        case .accountArchived: return "Restore the archived account first."
        case .ledgerNotEmpty: return "This needs an empty ledger. Delete the data first."
        case .nothingToAdjust: return "The balance already matches."
        case .adjustmentIsFixed: return "A balance adjustment keeps its account and amount. Change its day or note, or correct the balance again."
        case .invalidImport(let reason): return "This import cannot be saved. \(reason)"
        case .ledgerReplaced: return "The ledger was reset from somewhere else, so nothing was saved. Check what is on screen now and try again."
        }
    }
}
