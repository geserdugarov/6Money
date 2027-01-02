import LedgerCore
import LedgerPresentation
import SwiftUI

struct AccountsView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: AccountsScreen.Row?
    @State private var editor: AccountEditor?
    @State private var showsArchived = false
    @State private var showsImport = false

    var body: some View {
        let screen = AccountsScreen(snapshot: model.snapshot, today: model.today)
        Screen {
            HeaderBar {
                Button {
                    editor = AccountEditor(accountID: nil)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add account")
            }
        } content: {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Accounts")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                        Spacer()
                        if let subtotal = screen.subtotal {
                            Text(subtotal)
                                .font(.title2)
                                .foregroundStyle(Theme.income)
                        }
                    }
                    .padding(.vertical, 16)

                    switch screen.emptyState {
                    case .noAccounts(let offersImport): noAccounts(offersImport: offersImport)
                    case .allArchived: allArchived
                    case nil: EmptyView()
                    }
                    ForEach(screen.rows) { row in
                        Button {
                            selected = row
                        } label: {
                            AccountRowView(row: row)
                        }
                        .buttonStyle(.plain)
                    }

                    if !screen.archived.isEmpty {
                        // With nothing else to show, the archived accounts are the list.
                        let expanded = showsArchived || screen.emptyState == .allArchived
                        Button {
                            withAnimation { showsArchived.toggle() }
                        } label: {
                            Label(
                                "Archived (\(screen.archived.count))",
                                systemImage: expanded ? "chevron.down" : "chevron.right"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                        .disabled(screen.emptyState == .allArchived)
                        .padding(.vertical, 16)
                        if expanded {
                            ForEach(screen.archived.map(ArchivedAccount.init)) { item in
                                let row = item.row
                                HStack(spacing: 12) {
                                    Button {
                                        selected = row
                                    } label: {
                                        AccountRowView(row: row).opacity(0.6)
                                    }
                                    .buttonStyle(.plain)
                                    Button("Restore") {
                                        model.start {
                                            await model.perform(.setAccountArchived(row.id, false, revision: row.revision))
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(model.isWorking)
                                    .accessibilityLabel("Restore \(row.name)")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .sheet(item: $selected) { row in
            AccountActionSheet(accountID: row.id)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $editor) { editor in
            AccountEditView(editor: editor)
        }
        .sheet(isPresented: $showsImport) {
            ImportView()
        }
    }

    /// A ledger without accounts. The import is offered only while the ledger takes one: it
    /// needs a ledger that holds nothing, categories included.
    private func noAccounts(offersImport: Bool) -> some View {
        VStack(spacing: 14) {
            Text("No accounts yet")
                .font(.headline)
            Text(
                offersImport
                    ? "Bring your history over from 1Money, or start fresh with a new account."
                    : "Add an account to start recording."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            if offersImport {
                Button("Import a 1Money CSV") { showsImport = true }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.action)
                Button("Add an account") { editor = AccountEditor(accountID: nil) }
            } else {
                Button("Add an account") { editor = AccountEditor(accountID: nil) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.action)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    /// A ledger whose accounts are all archived: after archiving the last one, or after an
    /// import whose file had transactions and no closing balances. The accounts and their
    /// history are listed below, each with Restore.
    private var allArchived: some View {
        VStack(spacing: 14) {
            Text("Every account is archived")
                .font(.headline)
            Text("Archived accounts keep their history and stay out of the list and the total. Restore one below to use it again, or add a new account.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Add an account") { editor = AccountEditor(accountID: nil) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.action)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

/// An archived account's place in the list, under an ID that is not the account's own. The
/// list is lazy and keeps a row's view by its ID: an account that moved between the two
/// sections in one update, as the last one to be archived does, kept the look of the
/// section it came from.
private struct ArchivedAccount: Identifiable {
    var row: AccountsScreen.Row
    var id: String { "archived-\(row.id.uuidString)" }
}

struct AccountRowView: View {
    var row: AccountsScreen.Row

    var body: some View {
        HStack(spacing: 16) {
            IconTile(icon: row.icon, color: row.color, size: 60, isAccount: true)
                .overlay(alignment: .bottomTrailing) {
                    if row.isDefault {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Theme.palette("amber"), in: Circle())
                            .overlay(Circle().stroke(Theme.background, lineWidth: 2))
                            .offset(x: 8, y: 6)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name)
                    .font(.title3)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(row.balance)
                    .font(.title3)
                    .foregroundStyle(row.isNegative ? Theme.expense : Theme.income)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name), \(row.balance)\(row.isDefault ? ", default account" : "")")
    }
}

/// The card and six actions shown when an account is tapped.
struct AccountActionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var accountID: UUID

    @State private var entry: EntryRequest?
    @State private var editor: AccountEditor?
    @State private var showsBalance = false
    /// Why the star was refused. The alert is this sheet's own: the one the tabs share is
    /// under the sheet.
    @State private var starProblem: String?

    var body: some View {
        if let account = model.snapshot.account(accountID) {
            let balance = model.snapshot.balance(of: accountID, through: model.today)
            VStack(spacing: 0) {
                VStack(spacing: 18) {
                    HStack(spacing: 14) {
                        Image(systemName: Theme.symbol(account.icon)).font(.title2)
                        Text(account.name).font(.title2.weight(.medium)).lineLimit(1)
                        Spacer()
                        Button {
                            // The star is for the account as this card shows it: its name,
                            // and the currency of the balance below. The command names that
                            // revision. The ledger refuses it once another writer has saved
                            // the account again, and the card then shows it as it is.
                            let revision = account.revision
                            model.start {
                                do {
                                    try await model.run(.setDefaultAccount(accountID, revision: revision))
                                } catch {
                                    starProblem = AppModel.describe(error)
                                }
                            }
                        } label: {
                            Image(systemName: account.isDefault ? "star.fill" : "star")
                                .font(.title3)
                                .padding(12)
                                .background(.white.opacity(0.25), in: Circle())
                        }
                        .disabled(account.isDefault || account.isArchived)
                        .accessibilityLabel(account.isDefault ? "Default account" : "Make default account")
                    }
                    VStack(spacing: 2) {
                        Text("Account balance").font(.subheadline)
                        Text(AmountFormat.string(balance, currency: account.currency))
                            .font(.largeTitle)
                    }
                }
                .foregroundStyle(.white)
                .padding(20)
                .frame(maxWidth: .infinity)
                .background(Theme.palette(account.color), in: RoundedRectangle(cornerRadius: 24))
                .padding(.horizontal, 12)
                .padding(.top, 20)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 22) {
                    action("Edit", "pencil", Theme.palette("amber")) {
                        editor = AccountEditor(accountID: accountID)
                    }
                    // An archived account takes no new entries, and a balance correction is
                    // one. Its history stays open.
                    action("Balance", "arrow.clockwise", .gray, enabled: !account.isArchived) {
                        showsBalance = true
                    }
                    action("Transactions", "list.bullet.rectangle.portrait", Theme.palette("amber")) {
                        model.showTransactions(of: accountID)
                        dismiss()
                    }
                    action("Recharge", "arrow.up", Theme.income, enabled: !account.isArchived) {
                        entry = EntryRequest(start: .pick(.income, accountID: accountID))
                    }
                    action("Withdraw", "arrow.down", Theme.expense, enabled: !account.isArchived) {
                        entry = EntryRequest(start: .pick(.expense, accountID: accountID))
                    }
                    action("Transfer", "arrow.right", .gray, enabled: !account.isArchived) {
                        entry = EntryRequest(start: .form(EntryForm(
                            kind: .transfer, snapshot: model.snapshot, today: model.today, accountID: accountID
                        )))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 26)
                Spacer(minLength: 0)
            }
            .background(Theme.chrome)
            .denseLayoutTextLimit()
            .waitsForLedger()
            .sheet(item: $entry) { request in
                EntrySheet(request: request)
            }
            .sheet(item: $editor) { editor in
                AccountEditView(editor: editor)
            }
            .sheet(isPresented: $showsBalance) {
                BalanceSheet(accountID: accountID)
                    .presentationDetents([.medium])
            }
            .alert(
                "That did not work",
                isPresented: Binding(get: { starProblem != nil }, set: { if !$0 { starProblem = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(starProblem ?? "")
            }
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }

    private func action(
        _ title: String, _ icon: String, _ color: Color, enabled: Bool = true, perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title2.weight(.light))
                    .foregroundStyle(color)
                    .frame(width: 64, height: 64)
                    .background(color.opacity(0.18), in: Circle())
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityIdentifier("account-action-\(title)")
    }
}

/// Asks for the real balance and posts the difference as an adjustment.
struct BalanceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var accountID: UUID

    /// Holds the field and the day together, so the field can follow the day while untouched.
    @State private var form: BalanceForm?
    @State private var problem: String?
    /// True while the field has the keyboard.
    @State private var focused = false

    /// The picker shows the form's own day, which is the day Save sends.
    ///
    /// The picker once kept a moment in time of its own, and the form took a ledger day from
    /// it when it changed. A moment falls on another day once the time zone changes, so the
    /// picker then showed one day while Save still sent the other.
    private var day: Binding<Date> {
        Binding(
            get: { (form?.day ?? model.today).date },
            set: { value in
                form?.setDay(LedgerDay(date: value), in: model.snapshot)
                problem = nil
            }
        )
    }

    var body: some View {
        let account = model.snapshot.account(accountID)
        // Through today. A day the form already holds stays in range when today moves back.
        let lastDay = max(model.today, form?.day ?? model.today)
        NavigationStack {
            Form {
                Section {
                    HStack {
                        NumberField(
                            placeholder: "Actual balance",
                            text: Binding(get: { form?.text ?? "" }, set: { edited($0) }),
                            label: "Actual balance", keyboard: .numbersAndPunctuation,
                            identifier: "Actual balance", focus: $focused
                        ) { problem = $0 }
                        Text(CurrencySymbol.symbol(for: account?.currency ?? ""))
                            .foregroundStyle(.secondary)
                    }
                    DatePicker("As of", selection: day, in: ...lastDay.date, displayedComponents: .date)
                } footer: {
                    Text(problem ?? "The difference is saved as a balance adjustment, separate from income and spending.")
                        .foregroundStyle(problem == nil ? Color.secondary : Theme.expense)
                }
            }
            .navigationTitle("Balance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // What is saved is the form as it is at the tap. The keyboard is
                        // away until the ledger has answered, and comes back if the sheet
                        // stays open.
                        guard let form else { return }
                        if form.isEdited, form.target == nil {
                            problem = "Enter a number, such as 1250,50."
                            return
                        }
                        model.start {
                            if await !save(form) {
                                focused = true
                            }
                        }
                    }
                }
            }
            .onAppear {
                // The field starts at the balance through the chosen day, which is the balance
                // Save compares it with. A later entry is not part of it.
                if form == nil {
                    form = BalanceForm(accountID: accountID, day: model.today, snapshot: model.snapshot)
                }
                focused = true
            }
            // A field that was not edited shows the ledger's balance, also after the app has
            // taken in what another writer did.
            // A typed balance is an amount of the currency its account had. When the
            // account reads in another one, the field is emptied and says why.
            .onChange(of: model.snapshot.changeSequence) {
                if form?.follow(model.snapshot) == true {
                    problem = LedgerError.currencyChanged.errorDescription
                }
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

    /// Returns true when the balance was saved and the sheet is closing.
    private func save(_ form: BalanceForm) async -> Bool {
        guard form.isEdited else {
            // Nothing was typed, so there is no balance to correct to. The field repeats what
            // the ledger held when the sheet opened. Sent as a target, it would be compared
            // with the balance the file holds now, and an expense another writer recorded
            // since would be undone by an adjustment. The field is brought up to date instead.
            do {
                try await model.readFile()
            } catch {
                // The file could not be read, so the field may be behind it. Saying that the
                // balance matches would vouch for a balance nobody looked at.
                problem = "The ledger could not be read, so this balance was not checked against it. Try again."
                return false
            }
            self.form?.follow(model.snapshot)
            problem = self.form?.text == form.text
                ? LedgerError.nothingToAdjust.errorDescription
                : "The balance changed somewhere else while this was open. It is shown as it is now."
            return false
        }
        guard let target = form.target else {
            problem = "Enter a number, such as 1250,50."
            return false
        }
        do {
            try await model.run(.setBalance(accountID: accountID, target: target, day: form.day, note: ""))
            dismiss()
            return true
        } catch LedgerError.currencyChanged {
            self.form?.text = ""
            problem = LedgerError.currencyChanged.errorDescription
        } catch {
            problem = AppModel.describe(error)
        }
        return false
    }
}
