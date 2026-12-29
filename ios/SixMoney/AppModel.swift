import Foundation
import LedgerCore
import LedgerPresentation
import LedgerStore
import Observation
import SwiftUI

enum AppTab: String, Hashable {
    case overview
}

struct LaunchFailure: Error {
    var message: String
}

/// The app's single source of state: the committed ledger and what the screens are looking at.
@MainActor
@Observable
final class AppModel {
    @ObservationIgnored private let store: LedgerStore
    private(set) var snapshot: LedgerSnapshot

    var tab: AppTab
    var period: Period
    var scope: ReportScope = .all
    var today: LedgerDay
    var errorMessage: String?
    var showsPeriodSheet = false
    /// Light or dark when `-appearance` asks for one. Nil follows the system.
    var forcedColorScheme: ColorScheme?

    let settings = PeriodSettings()
    /// True for the throwaway ledgers the launch arguments select.
    let isDemo: Bool

    init(store: LedgerStore, isDemo: Bool) {
        self.store = store
        self.isDemo = isDemo
        snapshot = store.snapshot
        today = LedgerDay.today()
        period = .month(containing: LedgerDay.today(), settings: PeriodSettings())
        tab = .overview
    }

    /// Opens the ledger file. `-demo` uses a fictional in-memory ledger, `-ephemeral` an empty
    /// one, and `-scratch <name>` a file in the temporary folder that outlives a relaunch, so
    /// checks and screenshots never touch the real file.
    static func launch() -> Result<AppModel, LaunchFailure> {
        let arguments = ProcessInfo.processInfo.arguments
        do {
            if arguments.contains("-demo") || arguments.contains("-ephemeral") {
                let store = try LedgerStore(path: ":memory:", defaultCurrency: "USD")
                if arguments.contains("-demo") {
                    try DemoLedger.fill(store, today: LedgerDay.today())
                }
                let model = AppModel(store: store, isDemo: true)
                model.applyLaunchArguments(arguments)
                return .success(model)
            }
            if let index = arguments.firstIndex(of: "-scratch"), index + 1 < arguments.count {
                let name = arguments[index + 1].filter { $0.isLetter || $0.isNumber || $0 == "-" }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("scratch-\(name).sqlite")
                let model = AppModel(store: try LedgerStore(path: file.path, defaultCurrency: "USD"), isDemo: true)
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
            let store = try LedgerStore(
                path: folder.appendingPathComponent("ledger.sqlite").path,
                defaultCurrency: CurrencyCode.isValid(currency) ? currency : "USD"
            )
            return .success(AppModel(store: store, isDemo: false))
        } catch {
            return .failure(LaunchFailure(message: AppModel.describe(error)))
        }
    }

    func refreshToday() {
        let now = LedgerDay.today()
        if now != today {
            today = now
        }
    }

    func stepPeriod(_ direction: Int) {
        period = direction > 0 ? period.next(settings) : period.previous(settings)
    }

    nonisolated static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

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
        switch value(after: "-appearance") {
        case "dark": forcedColorScheme = .dark
        case "light": forcedColorScheme = .light
        default: break
        }
        switch value(after: "-show") {
        case "period": showsPeriodSheet = true
        default: break
        }
    }
}
