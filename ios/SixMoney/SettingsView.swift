import LedgerCore
import LedgerPresentation
import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var showsImport = false
    @State private var confirmsDelete = false
    @State private var shared: SharedFile?

    var body: some View {
        let snapshot = model.snapshot
        NavigationStack {
            Form {
                Section("Ledger") {
                    NavigationLink {
                        CurrencySettingView()
                    } label: {
                        LabeledContent("Default currency", value: snapshot.reportingCurrency)
                    }
                    NavigationLink {
                        RatesView()
                    } label: {
                        LabeledContent("Exchange rates", value: "\(snapshot.rateCurrencies.count)")
                    }
                    NavigationLink("Categories") {
                        CategoryListView()
                    }
                }

                Section {
                    Button("Import from a 1Money CSV") {
                        showsImport = true
                    }
                    Button("Export a copy of the ledger") {
                        model.start {
                            do {
                                shared = SharedFile(url: try await model.exportCopy())
                            } catch {
                                model.errorMessage = AppModel.describe(error)
                            }
                        }
                    }
                    Button("Delete all data", role: .destructive) {
                        confirmsDelete = true
                    }
                } header: {
                    Text("Data")
                } footer: {
                    Text("The export is the complete ledger file. Keep a copy somewhere safe: 6Money has no cloud backup yet.")
                }

                Section("About") {
                    LabeledContent("Version", value: version)
                    LabeledContent("Entries", value: "\(snapshot.entries.count)")
                    LabeledContent("Accounts", value: "\(snapshot.accounts.count)")
                    if model.isDemo {
                        Text("This is a throwaway ledger for checks. Your real ledger is untouched.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text("6Money keeps your ledger on this iPhone and sends nothing anywhere.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showsImport) {
                ImportView()
            }
            // The staged copy goes when the share sheet reports that it finished or was
            // canceled, and again when the sheet closes, whichever the system does first.
            .sheet(item: $shared, onDismiss: model.removeStagedExports) { file in
                ActivityView(items: [file.url], finished: model.removeStagedExports)
            }
            .confirmationDialog(
                "Delete every account, category, and entry?", isPresented: $confirmsDelete,
                titleVisibility: .visible
            ) {
                Button("Delete everything", role: .destructive) {
                    model.start {
                        await model.perform(.deleteAllData)
                    }
                }
            } message: {
                Text("This cannot be undone. Export a copy first if you might want it back.")
            }
        }
        .waitsForLedger()
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }
}

struct SharedFile: Identifiable {
    let id = UUID()
    var url: URL
}

/// The system share sheet.
struct ActivityView: UIViewControllerRepresentable {
    var items: [Any]
    /// Called on the main thread once an activity completes or the sheet is canceled.
    var finished: @MainActor () -> Void = {}

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        let finished = finished
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in finished() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct CurrencySettingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    /// The default currency the field was filled in from. Save names it, so the ledger can
    /// refuse a field that would put it back over a change made somewhere else.
    @State private var opened: String?
    @State private var problem: String?

    var body: some View {
        let locked = !model.snapshot.hasNoMovements
        Form {
            Section {
                TextField("USD", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .disabled(locked)
                    .foregroundStyle(locked ? .secondary : .primary)
            } footer: {
                if let problem {
                    Text(problem).foregroundStyle(Theme.expense)
                } else if locked {
                    Text("Totals and reports are kept in this currency. It can change only while the ledger has no entries.")
                } else {
                    Text("Totals and reports are shown in this currency. Use a three-letter code such as USD or EUR. Exchange rates are kept for the currency they were entered in, so a new one starts without rates.")
                }
            }
        }
        .navigationTitle("Default currency")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let entered = code.trimmingCharacters(in: .whitespaces).uppercased()
                    let replaced = opened
                    model.start {
                        await save(entered, replacing: replaced)
                    }
                }
                .disabled(locked)
            }
        }
        .onAppear {
            show(model.snapshot.reportingCurrency)
        }
    }

    private func show(_ currency: String) {
        code = currency
        opened = currency
    }

    private func save(_ entered: String, replacing replaced: String?) async {
        do {
            try await model.run(.setReportingCurrency(entered, replacing: replaced))
            dismiss()
        } catch LedgerError.reportingCurrencyChanged {
            // Another writer changed the currency while this field was open. The model shows
            // the ledger as it is by now: the field takes its currency, and the next Save
            // starts from it.
            show(model.snapshot.reportingCurrency)
            problem = LedgerError.reportingCurrencyChanged.errorDescription
        } catch {
            // The ledger refuses a new currency once it has a movement, and another writer
            // can record the first one while this field is open. The model shows the ledger
            // as it is by now, and the field is turned off by it. Left as typed, it showed
            // the refused EUR as the default currency of a ledger that keeps its USD.
            if !model.snapshot.hasNoMovements {
                show(model.snapshot.reportingCurrency)
            }
            problem = AppModel.describe(error)
        }
    }
}

struct RatesView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: RateEditor?

    var body: some View {
        // The list shows the quote in effect today, which is the day Save writes one for.
        let screen = RatesScreen(snapshot: model.snapshot, day: model.today)
        Form {
            Section {
                if screen.rows.isEmpty {
                    Text("Every account uses \(screen.reportingCurrency), so no rates are needed.")
                        .foregroundStyle(.secondary)
                }
                ForEach(screen.rows) { row in
                    Button {
                        editing = RateEditor(currency: row.currency, day: screen.day)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("1 \(row.currency)").foregroundStyle(Color.primary)
                                Spacer()
                                if let rate = row.rate {
                                    Text(rate).foregroundStyle(.secondary)
                                } else {
                                    Text("Set a rate").foregroundStyle(Theme.expense)
                                }
                            }
                            if let upcoming = row.upcoming {
                                Text(upcoming)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !row.hasAccount {
                                // A rate an import saved for amounts in a currency that no
                                // account holds.
                                Text("No account uses \(row.currency).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } footer: {
                Text("A rate values balances and new entries in \(screen.reportingCurrency) from its day on. Entries already saved keep the value they were booked with.")
            }
        }
        .navigationTitle("Exchange rates")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { editor in
            RateEditView(editor: editor)
                .presentationDetents([.medium])
        }
    }
}

struct RateEditor: Identifiable {
    var currency: String
    /// The day the form was opened on. It shows the quote in effect that day and saves one
    /// for that day, also when midnight passes while it is open.
    var day: LedgerDay
    var id: String { currency }
}

struct RateEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var editor: RateEditor

    /// Holds the field together with the quote it was filled in from, which Save names.
    @State private var form: RateForm?
    @State private var problem: String?
    /// True while the field has the keyboard.
    @State private var focused = false

    var body: some View {
        // The number is an amount of the currency the form was filled in under, which Save
        // names. The ledger's own can have changed since, and the field is not in that one.
        let reporting = form?.reportingCurrency ?? model.snapshot.reportingCurrency
        // The form keeps the day it opened on. After midnight that is no longer today.
        let effect = form?.effectText(today: model.today) ?? ""
        // The form's currency can become the default one while it is open. There is then
        // no rate to enter, and the form says so in place of its field and of Save.
        let settled = form.map { !$0.takesQuote(in: model.snapshot) } ?? false
        NavigationStack {
            Form {
                if let form, settled {
                    Section {
                        Text(form.noQuoteText)
                    }
                } else {
                    Section {
                        HStack {
                            Text("1 \(editor.currency) =")
                            NumberField(
                                placeholder: "0",
                                text: Binding(get: { form?.text ?? "" }, set: { edited($0) }),
                                label: "\(editor.currency) rate", alignsTrailing: true, focus: $focused
                            ) { problem = $0 }
                            Text(reporting).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(problem ?? effect)
                            .foregroundStyle(problem == nil ? Color.secondary : Theme.expense)
                    }
                }
            }
            .navigationTitle("\(editor.currency) rate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(settled ? "Close" : "Cancel") { dismiss() }
                }
                if !settled {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            // The command is the field as it is at the tap.
                            guard let command = form?.command else {
                                problem = "Enter a number, such as 1,25."
                                return
                            }
                            model.start {
                                // The keyboard is away until the ledger has answered, and
                                // comes back if the form stays open on its field.
                                if await !save(command) {
                                    focused = true
                                }
                            }
                        }
                    }
                }
            }
            .onAppear {
                // The quote this form takes over from: the one in effect on its day. A later
                // one stays as it is and is not offered here.
                if form == nil {
                    form = RateForm(currency: editor.currency, day: editor.day, snapshot: model.snapshot)
                }
                focused = true
            }
        }
        .waitsForLedger()
    }

    /// Takes what the field now holds. A message that nothing was pasted is over once the
    /// field changes, as it does when one line is pasted after that.
    private func edited(_ text: String) {
        form?.text = text
        if problem == NumberInput.refusal {
            problem = nil
        }
    }

    /// Returns true when the field is done with: the rate was saved and the form is closing,
    /// or its currency takes no rate any more.
    private func save(_ command: LedgerCommand) async -> Bool {
        do {
            try await model.run(command)
            dismiss()
            return true
        } catch LedgerError.currencyChanged {
            // The model shows the ledger as it is by now. When the default currency it has
            // is this form's own, no rate is left to enter: the form says that where its
            // field was and only closes. Filled in again, it would ask for a rate of the
            // currency in itself, which the ledger refuses on every Save.
            if let form, !form.takesQuote(in: model.snapshot) {
                problem = nil
                return true
            }
            // The next rate is entered in the ledger's default currency, over the quote it
            // holds there. The field shows that quote, which the next Save names.
            problem = form?.reloadAfterCurrencyChange(from: model.snapshot)
        } catch LedgerError.rateChanged {
            // Another writer saved a rate while this one was open. The field shows theirs,
            // and the next Save starts from it.
            form?.reload(from: model.snapshot)
            problem = LedgerError.rateChanged.errorDescription
        } catch {
            problem = AppModel.describe(error)
        }
        return false
    }
}
