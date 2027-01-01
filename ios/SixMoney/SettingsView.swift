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
                        LabeledContent("Exchange rates", value: "\(snapshot.foreignCurrencies.count)")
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
                        do {
                            shared = SharedFile(url: try model.exportCopy())
                        } catch {
                            model.errorMessage = AppModel.describe(error)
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
                    model.perform(.deleteAllData)
                }
            } message: {
                Text("This cannot be undone. Export a copy first if you might want it back.")
            }
        }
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
                    do {
                        try model.run(.setReportingCurrency(code.trimmingCharacters(in: .whitespaces).uppercased()))
                        dismiss()
                    } catch {
                        problem = AppModel.describe(error)
                    }
                }
                .disabled(locked)
            }
        }
        .onAppear {
            code = model.snapshot.reportingCurrency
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
    @FocusState private var focused: Bool

    var body: some View {
        let reporting = model.snapshot.reportingCurrency
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("1 \(editor.currency) =")
                        TextField("0", text: Binding(get: { form?.text ?? "" }, set: { form?.text = $0 }))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focused)
                        Text(reporting).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(problem ?? "Applies from today.")
                        .foregroundStyle(problem == nil ? Color.secondary : Theme.expense)
                }
            }
            .navigationTitle("\(editor.currency) rate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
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
    }

    private func save() {
        guard let command = form?.command else {
            problem = "Enter a number, such as 1,25."
            return
        }
        do {
            try model.run(command)
            dismiss()
        } catch LedgerError.currencyChanged {
            // The model shows the ledger as it is by now. The next rate is entered in its
            // default currency, over the quote it holds there.
            form?.reload(from: model.snapshot)
            form?.text = ""
            problem = LedgerError.currencyChanged.errorDescription
        } catch LedgerError.rateChanged {
            // Another writer saved a rate while this one was open. The field shows theirs,
            // and the next Save starts from it.
            form?.reload(from: model.snapshot)
            problem = LedgerError.rateChanged.errorDescription
        } catch {
            problem = AppModel.describe(error)
        }
    }
}
