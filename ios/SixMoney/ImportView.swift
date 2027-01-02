import LedgerCore
import LedgerPresentation
import OneMoneyCSV
import SwiftUI
import UniformTypeIdentifiers

/// Brings a 1Money CSV export into an empty ledger: choose the file, check the summary, commit.
struct ImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// A file to read straight away, used by automated checks in place of the picker.
    var initialFile: URL?

    @State private var showsPicker = false
    @State private var isReading = false
    @State private var isImporting = false
    @State private var export: LegacyExport?
    @State private var preview = ImportPreview()
    @State private var currency = ""
    /// What the import names as the valuation it takes over from.
    ///
    /// Its currency is the ledger's default one when the summary was filled in. The field
    /// above starts from it when the file proposes none: confirmed as it opened, the screen
    /// would otherwise put it back over a currency that another writer has set since.
    ///
    /// Its quotes are the ones this screen has shown, which is none to begin with. A ledger
    /// without accounts can still hold a rate that was saved somewhere else, and the rates
    /// entered here are saved over the ones in effect on the balance day. The ledger
    /// refuses that for a quote that is not named, the screen then says which rate the
    /// ledger holds, and the next Import names it.
    @State private var opened = ReplacedValuation(reportingCurrency: "")
    /// The day the closing balances describe. The file's latest day is suggested. A file with
    /// no dated rows leaves this nil until the user chooses a day.
    @State private var cutoff: LedgerDay?
    /// Each typed rate belongs to the default currency it was typed for. Another default
    /// currency starts with empty fields.
    ///
    /// The rates also keep why text pasted into one of their fields was refused. That is
    /// said under the field it was pasted into, which can be a screen away from the Import
    /// button and its message, until that field changes. The form scrolls to the line at
    /// each refusal: the field sits right above the keyboard, and a line under it is behind
    /// the keys.
    @State private var rates = RateInputs()
    private static let rateProblemRow = "rate-problem"
    @State private var problem: String?
    @State private var imported: Int?
    /// The import being prepared. Cancel stops it before it saves.
    @State private var work: Task<Void, Never>?
    /// True once the prepared records are with the ledger file. They are saved as one, off
    /// the main actor, and Cancel can no longer keep that from happening, so it waits.
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { form in
                Form {
                    if let imported {
                        finished(imported)
                    } else if !model.snapshot.acceptsImport {
                        Section {
                            Text("An import needs an empty ledger. Export a copy if you want to keep what is here, then use Delete all data in Settings and import again.")
                        }
                    } else if let export {
                        summary(export)
                        options(export)
                            .disabled(isImporting)
                    } else {
                        Section {
                            Text("In 1Money, export your data as a CSV file and save it to Files or iCloud Drive. Then choose that file here.")
                            Button(isReading ? "Reading…" : "Choose CSV file") {
                                showsPicker = true
                            }
                            .disabled(isReading)
                        } footer: {
                            if let problem {
                                Text(problem).foregroundStyle(Theme.expense)
                            } else {
                                Text("The file is read on this iPhone. Nothing is uploaded.")
                            }
                        }
                    }
                }
                .onChange(of: rates.latestRefusal?.number) { _, refusal in
                    guard refusal != nil else { return }
                    withAnimation {
                        form.scrollTo(ImportView.rateProblemRow, anchor: .bottom)
                    }
                }
            }
            .navigationTitle("Import from 1Money")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(imported == nil ? "Cancel" : "Done") {
                        // Cancel means nothing is saved, also when the import is being
                        // prepared at that moment.
                        work?.cancel()
                        dismiss()
                    }
                    .disabled(isSaving)
                }
            }
            // A swipe would leave the import running behind a closed sheet. Cancel stops it.
            .interactiveDismissDisabled(isImporting)
            .onDisappear {
                work?.cancel()
            }
            .fileImporter(
                isPresented: $showsPicker, allowedContentTypes: [.commaSeparatedText, .plainText, .data]
            ) { result in
                switch result {
                case .success(let url): read(url)
                case .failure(let error): problem = AppModel.describe(error)
                }
            }
            .onAppear {
                if let initialFile, export == nil, !isReading {
                    read(initialFile)
                }
            }
        }
        .showsLedgerWait()
    }

    private var reportingCurrency: String {
        CurrencyCode.typed(currency)
    }

    @ViewBuilder
    private func summary(_ export: LegacyExport) -> some View {
        Section("In this file") {
            LabeledContent("Income", value: "\(preview.incomeCount)")
            LabeledContent("Expenses", value: "\(preview.expenseCount)")
            LabeledContent("Transfers", value: "\(preview.transferCount)")
            LabeledContent("Accounts with a closing balance", value: "\(preview.closingCount)")
            if let first = preview.firstDay, let last = preview.lastDay {
                LabeledContent("Days", value: PeriodText.range(first, last))
            }
            LabeledContent("Currencies", value: preview.currencies.joined(separator: ", "))
        }
        if !preview.unlistedAccounts.isEmpty {
            Section {
                ForEach(preview.unlistedAccounts, id: \.self) { account in
                    LabeledContent(account.name, value: account.currency)
                }
            } header: {
                Text("Accounts without a closing balance (\(preview.unlistedAccounts.count))")
            } footer: {
                Text(
                    (preview.closingCount == 0 ? "This file has no closing balances, so this is every account in it. " : "")
                    + "These accounts are used by transactions and missing from the file's closing balances, so their opening balances cannot be worked out. Each is imported archived, opening at zero, and stays out of the account list and the total."
                )
            }
        }
        if !preview.invalidRows.isEmpty {
            Section {
                ForEach(preview.invalidRows.prefix(5), id: \.ordinal) { row in
                    // The row as a spreadsheet numbers it. The ordinal the receipt keeps
                    // counts transactions from zero, and named the first one `Row 0`.
                    Text("Row \(row.fileRow) of the file: \(row.reason)")
                        .font(.footnote)
                }
                if preview.invalidRows.count > 5 {
                    Text("and \(preview.invalidRows.count - 5) more")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Rows that will be skipped (\(preview.invalidRows.count))")
            } footer: {
                Text("Rows are counted from the top of the file, its header row included, as a spreadsheet numbers them. Skipped rows are kept in the import record. Balances are still matched to the closing table.")
            }
        }
    }

    @ViewBuilder
    private func options(_ export: LegacyExport) -> some View {
        let required = CurrencyCode.isValid(reportingCurrency)
            ? ImportPlanner.requiredRates(export, reportingCurrency: reportingCurrency) : []
        Section {
            HStack {
                Text("Default currency")
                Spacer()
                TextField("USD", text: $currency)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .frame(maxWidth: 120)
                    .accessibilityIdentifier("import-currency")
            }
            if let cutoff {
                DatePicker(
                    "Balances are as of",
                    selection: Binding(get: { cutoff.date }, set: { self.cutoff = LedgerDay(date: $0) }),
                    displayedComponents: .date
                )
                .accessibilityIdentifier("import-cutoff")
            } else {
                LabeledContent("Balances are as of") {
                    Button("Choose a day") { cutoff = model.today }
                }
            }
        } header: {
            Text("Options")
        } footer: {
            if preview.lastDay == nil {
                Text("Totals and reports use the default currency. This file has no dated transactions, so choose the day its closing balances were true, usually the day you exported.")
            } else if preview.closingCount == 0 {
                Text("Totals and reports use the default currency. This file has no closing balances to work back from, so its accounts and the recorded balance all open at zero. The day only dates the import. The latest day in the file is suggested.")
            } else {
                Text("Totals and reports use the default currency. The closing balances in the file are taken as true at the end of the chosen day. The latest day in the file is suggested. Change it if you exported later.")
            }
        }

        if !required.isEmpty {
            Section {
                ForEach(required, id: \.self) { code in
                    HStack {
                        Text("1 \(code) =")
                        NumberField(
                            placeholder: "0",
                            text: Binding(
                                get: { rates.text(for: code, in: reportingCurrency) },
                                set: { rates.setText($0, for: code, in: reportingCurrency) }
                            ),
                            label: "\(code) rate", alignsTrailing: true, identifier: "import-rate-\(code)"
                        ) { rates.refuse($0, for: code, in: reportingCurrency) }
                        Text(reportingCurrency).foregroundStyle(.secondary)
                    }
                    // Under the field that refused the paste, and there until that field
                    // changes. Another rate typed meanwhile leaves it.
                    if let refusal = rates.refusal(for: code, in: reportingCurrency) {
                        Text(refusal.message)
                            .font(.footnote)
                            .foregroundStyle(Theme.expense)
                            .id(ImportView.rateProblemRow)
                    }
                }
            } header: {
                Text("Exchange rates")
            } footer: {
                Text("These rates value the file's balances and entries in other currencies on the chosen day. They are also saved as your exchange rates from that day on, and keep valuing those accounts and new entries until you change them in Settings.")
            }
        }

        Section {
            if let cutoff, let options = importOptions(required),
               let value = try? ImportPlanner.cutoffValue(export, options: options) {
                // Naming the day shows which one the import will use before it is committed.
                // The title is built as plain text: a localized key would group the year's digits.
                let title: String = "Total on \(PeriodText.longDay(cutoff)) \(cutoff.year)"
                LabeledContent(title, value: AmountFormat.string(value, currency: reportingCurrency))
            }
            Button(isImporting ? "Importing…" : "Import") {
                commit(export, required)
            }
            .frame(maxWidth: .infinity)
            .disabled(cutoff == nil)
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(Theme.expense)
            }
        }
    }

    @ViewBuilder
    private func finished(_ count: Int) -> some View {
        Section {
            Label("Imported \(count) entries", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.income)
            Text("Compare the account balances with 1Money. If something is off, delete the data in Settings and import again with a different day or rates.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// The options as entered, or nil while no balance day is set.
    private func importOptions(_ required: [String]) -> ImportOptions? {
        guard let cutoff else { return nil }
        return ImportOptions(
            reportingCurrency: reportingCurrency, cutoffDay: cutoff,
            rates: rates.rates(for: required, in: reportingCurrency)
        )
    }

    private func read(_ url: URL) {
        problem = nil
        isReading = true
        Task {
            let result = await ImportView.load(url)
            isReading = false
            switch result {
            case .success(let file):
                preview = file.preview
                opened = ReplacedValuation(reportingCurrency: model.snapshot.reportingCurrency)
                currency = file.preview.proposedReportingCurrency ?? opened.reportingCurrency
                cutoff = file.preview.lastDay
                export = file.export
            case .failure(let failure):
                problem = failure.message
            }
        }
    }

    private func commit(_ export: LegacyExport, _ required: [String]) {
        guard !isImporting else { return }
        guard let options = importOptions(required) else {
            problem = "Choose the day these balances were true."
            return
        }
        // A message from an earlier attempt stays until this one is answered. Taking it
        // away here and putting the next one back a moment later made the form start over
        // at its top, with the new message out of sight under the Import button.
        isImporting = true
        let delay = model.importDelay
        let replaced = opened
        work = Task {
            let planned = await ImportView.plan(export, options, delay: delay)
            // Cancel and this check both run on the main actor. A cancel lands before the
            // check, and nothing is saved. After it Cancel is off until the ledger has
            // answered, so there is no moment at which it is tapped and the import saved.
            guard !Task.isCancelled else { return }
            switch planned {
            case .success(let batch):
                isSaving = true
                let started = model.start {
                    await save(batch, replacing: replaced)
                    isSaving = false
                    isImporting = false
                }
                if !started {
                    isSaving = false
                    isImporting = false
                    problem = "The ledger is busy with another change. Try again."
                }
            case .failure(let failure):
                isImporting = false
                problem = failure.message
            }
        }
    }

    private func save(_ batch: ImportBatch, replacing replaced: ReplacedValuation) async {
        do {
            try await model.run(.importBatch(batch, replacing: replaced))
            problem = nil
            imported = batch.entries.count
            model.period = .allTime
            model.tab = .accounts
        } catch LedgerError.reportingCurrencyChanged {
            // Another writer changed the default currency while this screen was open. The
            // model shows the ledger as it is by now, and the next Import starts from that.
            let now = model.snapshot.reportingCurrency
            guard now != replaced.reportingCurrency else {
                // The file could not be read after the refusal, so the currency is not known.
                problem = LedgerError.reportingCurrencyChanged.errorDescription
                return
            }
            // A field that only repeated the ledger's currency takes the one it has now. A
            // currency the file proposed or the user typed stays, for the user to confirm.
            if preview.proposedReportingCurrency == nil, batch.reportingCurrency == replaced.reportingCurrency {
                currency = now
            }
            // No quote in the new currency has been shown here yet.
            opened = ReplacedValuation(reportingCurrency: now)
            problem = "The default currency was changed to \(now) somewhere else while this import was open, so nothing was imported. Check the default currency above, then import again."
        } catch LedgerError.rateChanged {
            // The ledger holds a rate that this import would replace and that this screen
            // has not shown. The model shows the ledger as it is by now, and the message
            // names the rate. The rates entered above stay, for the user to confirm over
            // it, and the next Import names what was shown. Without a message the file
            // could not be read after the refusal, and the rate is not known.
            let notice = ImportRateNotice(batch: batch, named: replaced, snapshot: model.snapshot)
            opened = notice.shown
            problem = notice.message ?? LedgerError.rateChanged.errorDescription
        } catch {
            problem = AppModel.describe(error)
        }
    }

    private struct LoadedFile: Sendable {
        var export: LegacyExport
        var preview: ImportPreview
    }

    /// Reads and decodes the file off the main actor, so the screen can show that it is
    /// working. The security scope the Files picker grants is held for the whole read.
    private nonisolated static func load(_ url: URL) async -> Result<LoadedFile, LaunchFailure> {
        await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let export = try LegacyExport(data: try Data(contentsOf: url))
                return .success(LoadedFile(export: export, preview: ImportPlanner.preview(export)))
            } catch {
                return .failure(LaunchFailure(message: AppModel.describe(error)))
            }
        }.value
    }

    /// Builds the records to save off the main actor. The ledger file then commits them in
    /// one transaction on its own queue. `delay` holds the result back, the way a large
    /// file would, so a check can cancel while this is still running.
    private nonisolated static func plan(
        _ export: LegacyExport, _ options: ImportOptions, delay: TimeInterval
    ) async -> Result<ImportBatch, LaunchFailure> {
        await Task.detached(priority: .userInitiated) {
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            do {
                return .success(try ImportPlanner.plan(export, options: options))
            } catch {
                return .failure(LaunchFailure(message: AppModel.describe(error)))
            }
        }.value
    }
}
