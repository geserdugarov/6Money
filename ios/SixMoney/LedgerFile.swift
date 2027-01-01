import Foundation
import LedgerCore
import LedgerStore

/// What the ledger file held when the store last read it, and how many states came before.
///
/// `order` grows with every state the file hands out, so the model can tell a state that
/// arrives late from the one it already shows.
struct LedgerState: Sendable {
    var snapshot: LedgerSnapshot
    var order: Int
}

/// The ledger's store, kept off the main actor.
///
/// Every call into the store can wait for the file: SQLite retries for some seconds while
/// another connection holds it locked, and a refused command is followed by a read that can
/// wait as long again. On the main actor that wait stopped the whole app. The store lives
/// here instead, on a queue of its own, and its calls run there one after another. Each
/// answer carries the snapshot the store ended on, for the model to publish on the main
/// actor.
///
/// The store is opened here too and never leaves: it is not made to be shared between
/// threads, and one queue is the only place that touches it.
actor LedgerFile {
    private nonisolated let queue = DispatchSerialQueue(label: "ledger-file", qos: .userInitiated)
    private var store: LedgerStore?
    private var order = 0

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    /// Opens the ledger at `path`, creating it with `defaultCurrency` when it is new. With
    /// `demoDay` a new ledger is filled with the fictional one as of that day.
    func open(path: String, defaultCurrency: String, demoDay: LedgerDay? = nil) throws -> LedgerState {
        let store = try LedgerStore(path: path, defaultCurrency: defaultCurrency)
        if let demoDay {
            try DemoLedger.fill(store, today: demoDay)
        }
        self.store = store
        return state(of: store)
    }

    /// Sends a command to the store. After a refusal the file is read again, and the state
    /// that comes back shows what another writer changed. It is nil when nothing did.
    func apply(_ command: LedgerCommand) -> (result: Result<UUID?, any Error>, state: LedgerState?) {
        guard let store else { return (.failure(CocoaError(.fileNoSuchFile)), nil) }
        let result = Result { try store.apply(command) }
        if case .failure = result {
            let changed = (try? catchUp(store)) ?? false
            return (result, changed ? state(of: store) : nil)
        }
        return (result, state(of: store))
    }

    /// Reads the file again when another writer has changed it since the last state. Nil
    /// when the store was up to date. Throws when the file cannot be read.
    func read() throws -> LedgerState? {
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        return try catchUp(store) ? state(of: store) : nil
    }

    /// Writes a copy of the ledger to `path`, and reads the file again either way: the copy
    /// is of the file, which can hold more than the last state did.
    func exportCopy(to path: String) -> (result: Result<Void, any Error>, state: LedgerState?) {
        guard let store else { return (.failure(CocoaError(.fileNoSuchFile)), nil) }
        let result = Result { try store.exportCopy(to: path) }
        let changed = (try? catchUp(store)) ?? false
        return (result, changed ? state(of: store) : nil)
    }

    /// True when the store read a later state of the file.
    @discardableResult
    private func catchUp(_ store: LedgerStore) throws -> Bool {
        guard try !store.isCurrent() else { return false }
        try store.refresh()
        return true
    }

    private func state(of store: LedgerStore) -> LedgerState {
        order += 1
        return LedgerState(snapshot: store.snapshot, order: order)
    }
}
