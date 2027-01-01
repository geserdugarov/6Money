import Foundation
import LedgerCore
import LedgerPresentation
import LedgerStore
import Observation
import SwiftUI

enum AppTab: String, Hashable {
    case accounts, categories, transactions, overview
}

/// A request to open the entry sheet, from any screen.
struct EntryRequest: Identifiable {
    enum Start {
        /// Choose a category or account first, starting on the given type.
        case pick(EntryKind, accountID: UUID?)
        /// Go straight to the form.
        case form(EntryForm)
    }

    let id = UUID()
    var start: Start
}

struct LaunchFailure: Error {
    var message: String
}

struct LaunchImport: Identifiable {
    let id = UUID()
    var url: URL
}

/// The app's single source of state: the committed ledger and what the screens are looking at.
///
/// The store itself is in `LedgerFile`, off the main actor. Whatever reads or writes the
/// file is therefore asynchronous here, and ends by publishing the snapshot it came back
/// with. A screen starts such work from a tap through `start`, which takes one piece of
/// work at a time.
@MainActor
@Observable
final class AppModel {
    @ObservationIgnored private let file: LedgerFile
    /// The order of the state on screen. A later one replaces it, an earlier one is dropped.
    @ObservationIgnored private var shownOrder: Int
    private(set) var snapshot: LedgerSnapshot
    /// True while work that a tap started on the ledger file is under way. The screens take
    /// no second command then and leave a form that is being saved as it is.
    private(set) var isWorking = false
    /// True once that work has gone on for long enough to say so on screen, as it does while
    /// another connection holds the file.
    private(set) var isWaiting = false

    var tab: AppTab
    var period: Period
    var scope: ReportScope = .all
    var today: LedgerDay
    var errorMessage: String?
    var entryRequest: EntryRequest?
    var showsSettings = false
    var showsPeriodSheet = false
    /// A CSV named on the command line, opened in the import screen at launch.
    var launchImport: LaunchImport?
    /// Light or dark when `-appearance` asks for one. Nil follows the system.
    var forcedColorScheme: ColorScheme?
    /// Seconds an import spends preparing when `-importDelay` asks for it, as a large file
    /// would, so a check can cancel it there.
    private(set) var importDelay: TimeInterval = 0

    let settings = PeriodSettings()
    /// True for the throwaway ledgers the launch arguments select.
    let isDemo: Bool

    init(file: LedgerFile, state: LedgerState, isDemo: Bool) {
        self.file = file
        self.isDemo = isDemo
        snapshot = state.snapshot
        shownOrder = state.order
        today = LedgerDay.today()
        period = .month(containing: LedgerDay.today(), settings: PeriodSettings())
        tab = state.snapshot.accounts.isEmpty ? .accounts : .transactions
        // A copy left behind when the app closed with the share sheet open.
        removeStagedExports()
    }

    /// Opens the ledger file. `-demo` uses a fictional in-memory ledger, `-ephemeral` an empty
    /// one, and `-scratch <name>` a file in the temporary folder that outlives a relaunch, so
    /// checks and screenshots never touch the real file.
    ///
    /// Opening reads the whole ledger and can wait for the file like any other call, so it
    /// happens off the main actor as well.
    static func launch() async -> Result<AppModel, LaunchFailure> {
        let arguments = ProcessInfo.processInfo.arguments
        let file = LedgerFile()
        do {
            if arguments.contains("-demo") || arguments.contains("-ephemeral") {
                let state = try await file.open(
                    path: ":memory:", defaultCurrency: "USD",
                    demoDay: arguments.contains("-demo") ? LedgerDay.today() : nil
                )
                let model = AppModel(file: file, state: state, isDemo: true)
                model.applyLaunchArguments(arguments)
                return .success(model)
            }
            if let index = arguments.firstIndex(of: "-scratch"), index + 1 < arguments.count {
                let name = arguments[index + 1].filter { $0.isLetter || $0.isNumber || $0 == "-" }
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-\(name).sqlite")
                let state = try await file.open(path: scratch.path, defaultCurrency: "USD")
                let model = AppModel(file: file, state: state, isDemo: true)
                model.applyLaunchArguments(arguments)
                return .success(model)
            }
            let folder = try FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("Ledger", isDirectory: true)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            let currency = Locale.current.currency?.identifier ?? "USD"
            let state = try await file.open(
                path: folder.appendingPathComponent("ledger.sqlite").path,
                defaultCurrency: CurrencyCode.isValid(currency) ? currency : "USD"
            )
            return .success(AppModel(file: file, state: state, isDemo: false))
        } catch {
            return .failure(LaunchFailure(message: AppModel.describe(error)))
        }
    }

    /// How long work on the file goes on before the screens say that they are waiting. A
    /// save takes a fraction of this, and a notice for that long would only flicker.
    private static let waitNotice = Duration.milliseconds(400)

    /// Starts work on the ledger file from a tap, unless such work is already under way.
    ///
    /// The file is read and written off the main actor, so a tap returns before its command
    /// does. A second tap on Save in that time would send the command twice, and a key typed
    /// into the form would change what the screen shows for a command already sent. The
    /// flag is set here, before the tap returns, and the screens hold their input by it.
    /// Returns false when the tap was dropped.
    @discardableResult
    func start(_ work: @escaping @MainActor () async -> Void) -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        Task {
            let notice = Task {
                try? await Task.sleep(for: AppModel.waitNotice)
                if !Task.isCancelled {
                    isWaiting = true
                }
            }
            await work()
            notice.cancel()
            isWaiting = false
            isWorking = false
        }
        return true
    }

    /// Commits a command and reports a failure through the shared alert.
    @discardableResult
    func perform(_ command: LedgerCommand) async -> Bool {
        do {
            try await run(command)
            return true
        } catch {
            errorMessage = AppModel.describe(error)
            return false
        }
    }

    /// Commits a command, leaving the caller to show a failure.
    @discardableResult
    func run(_ command: LedgerCommand) async throws -> UUID? {
        // After a refusal the state is what the file holds now. A refusal can be the first
        // sign that another writer changed it: the entry is gone or was saved again, an
        // account is archived now, a currency changed, or the ledger was reset. The screens
        // show that before the user tries again.
        let answer = await file.apply(command)
        adopt(answer.state)
        switch answer.result {
        case .success(let created):
            if case .deleteAllData = command {
                removeStagedExports()
            }
            return created
        case .failure(let error):
            if case LedgerError.ledgerReplaced = error {
                // The editor that sent the command closed with its ledger, so the reason is
                // shown here, over the new one.
                errorMessage = AppModel.describe(error)
            }
            throw error
        }
    }

    /// Reads the file again when another writer has changed it since the snapshot on screen.
    ///
    /// Throws when the file cannot be read, as while another connection holds it locked. The
    /// screens then still show the earlier state, and a caller that is about to vouch for
    /// what they show has nothing to go on.
    func readFile() async throws {
        adopt(try await file.read())
    }

    /// Reads the file again where a failed read changes nothing for the caller: it has a
    /// failure of its own to report, or what it did is already done.
    func catchUpWithFile() async {
        try? await readFile()
    }

    /// Reads the file again for a form whose draft the snapshot on screen refused.
    ///
    /// A form checks its draft against that snapshot before it sends a command. A refusal
    /// there never reaches the store, so nothing reads the file, and a rate or a category
    /// that another writer has supplied since would stay unseen however often Save is
    /// tapped. Returns true when the screens took in a later state of the same ledger, and
    /// the draft is worth checking again.
    ///
    /// A ledger that another writer reset is no later state of the one the draft was made
    /// for. The refresh closes what was open on it, and this reports the reset and throws
    /// `ledgerReplaced` as a refused command does, so the draft is not sent into the new one.
    func takeInLaterState() async throws -> Bool {
        let shown = snapshot
        await catchUpWithFile()
        guard snapshot.ledgerID == shown.ledgerID else {
            errorMessage = AppModel.describe(LedgerError.ledgerReplaced)
            throw LedgerError.ledgerReplaced
        }
        return snapshot.changeSequence != shown.changeSequence
    }

    /// Publishes a state the file came back with. Nil is a call that read nothing new.
    private func adopt(_ state: LedgerState?) {
        guard let state, state.order > shownOrder else { return }
        shownOrder = state.order
        let previousLedger = snapshot.ledgerID
        snapshot = state.snapshot
        if snapshot.ledgerID != previousLedger {
            leaveReplacedLedger()
        }
        // An archived account keeps its scope, for browsing its history. Only a deleted one
        // has nothing left to show.
        if case .account(let id) = scope, snapshot.account(id) == nil {
            scope = .all
        }
    }

    /// Closes everything that was opened on a ledger that is gone: after Delete all data
    /// here, or when a refresh finds that another writer reset the file.
    ///
    /// Refreshing makes the store take commands again. An editor left open would still hold
    /// the old ledger's draft and IDs, and importing the same file gives the new records
    /// those IDs, so a second tap on Save would write the old draft into the new ledger.
    /// The sheets this model presents close here. Every view's own state and the sheets it
    /// presents go with the tab view, which `RootView` rebuilds for each ledger.
    private func leaveReplacedLedger() {
        entryRequest = nil
        showsSettings = false
        showsPeriodSheet = false
        launchImport = nil
        scope = .all
    }

    /// The account a new entry starts on: the one in scope, unless it is archived. Nil leaves
    /// the choice to the starred account.
    var newEntryAccountID: UUID? {
        snapshot.entryAccountID(in: scope)
    }

    func refreshToday() {
        let now = LedgerDay.today()
        if now != today {
            today = now
        }
    }

    /// Where a copy of the ledger waits while the share sheet is open.
    private static var exportFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
    }

    /// Writes a copy of the ledger file to a temporary folder for sharing. The copy is the
    /// whole ledger, so call `removeStagedExports()` when the share sheet is done with it.
    func exportCopy() async throws -> URL {
        let folder = AppModel.exportFolder
        removeStagedExports()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("6Money-\(today.iso).sqlite")
        // The copy is of the file. If another writer added to the ledger since the screens
        // were drawn, they now show what was exported.
        let answer = await file.exportCopy(to: url.path)
        adopt(answer.state)
        if case .failure(let error) = answer.result {
            // The store hands over no copy of a ledger that replaced the one on screen.
            removeStagedExports()
            throw error
        }
        return url
    }

    /// Removes the copy staged for sharing: when sharing finishes or is canceled, when the
    /// data is deleted, and at launch. A copy the share sheet saved somewhere else is another
    /// file and stays where the user put it.
    func removeStagedExports() {
        try? FileManager.default.removeItem(at: AppModel.exportFolder)
    }

    func showTransactions(of accountID: UUID) {
        scope = .account(accountID)
        period = .allTime
        tab = .transactions
    }

    func stepPeriod(_ direction: Int) {
        period = direction > 0 ? period.next(settings) : period.previous(settings)
    }

    nonisolated static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// `-tab <name>`, `-show <sheet>`, `-period year`, `-importFile <path>`,
    /// `-importDelay <seconds>`, and `-appearance light|dark` set up a screen directly, for
    /// screenshots and checks. They apply only to the throwaway ledgers.
    private func applyLaunchArguments(_ arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        if let name = value(after: "-tab"), let tab = AppTab(rawValue: name) {
            self.tab = tab
        }
        if value(after: "-period") == "year" {
            period = .year(containing: today, settings: settings)
        }
        if let path = value(after: "-importFile") {
            launchImport = LaunchImport(url: URL(fileURLWithPath: path))
        }
        if let seconds = value(after: "-importDelay").flatMap(TimeInterval.init), seconds > 0 {
            importDelay = seconds
        }
        switch value(after: "-appearance") {
        case "dark": forcedColorScheme = .dark
        case "light": forcedColorScheme = .light
        default: break
        }
        switch value(after: "-show") {
        case "entry": entryRequest = EntryRequest(start: .pick(.expense, accountID: nil))
        case "form":
            var form = EntryForm(
                kind: .expense, snapshot: snapshot, today: today,
                categoryID: snapshot.topLevelCategories(.expense).first?.id
            )
            for key in [Keypad.Key.digit(1), .digit(2), .digit(5), .decimal, .digit(5)] {
                form.press(key, in: snapshot)
            }
            entryRequest = EntryRequest(start: .form(form))
        case "transfer":
            entryRequest = EntryRequest(start: .form(EntryForm(
                kind: .transfer, snapshot: snapshot, today: today,
                counterAccountID: snapshot.activeAccounts.first { $0.currency != snapshot.reportingCurrency }?.id
            )))
        case "period": showsPeriodSheet = true
        case "settings": showsSettings = true
        default: break
        }
    }
}
