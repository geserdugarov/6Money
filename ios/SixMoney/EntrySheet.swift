import LedgerCore
import LedgerPresentation
import SwiftUI

/// Adds or edits an entry: choose a category or receiving account, then type the amount.
struct EntrySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var form: EntryForm?
    @State private var isPicking: Bool
    @State private var pickerKind: EntryKind
    /// Why Save is unavailable or an amount was emptied. Kept here so that it is still on the
    /// form after a detour through the picker.
    @State private var problem: String?
    private let presetAccountID: UUID?

    init(request: EntryRequest) {
        switch request.start {
        case .pick(let kind, let accountID):
            _form = State(initialValue: nil)
            _isPicking = State(initialValue: true)
            _pickerKind = State(initialValue: kind)
            presetAccountID = accountID
        case .form(let form):
            _form = State(initialValue: form)
            // A transfer opened from an account still needs its receiving account.
            _isPicking = State(initialValue: form.kind == .transfer && form.counterAccountID == nil)
            _pickerKind = State(initialValue: form.kind)
            presetAccountID = form.accountID
        }
    }

    var body: some View {
        Group {
            if let obstacle = EntryObstacle(for: form, in: model.snapshot) {
                // No account takes a new entry. The picker and the form would lead to a
                // Save that nothing on the sheet can make succeed.
                EntryObstacleView(obstacle: obstacle) { dismiss() }
            } else if !isPicking, form != nil {
                EntryFormView(
                    form: Binding(get: { form! }, set: { form = $0 }),
                    problem: $problem,
                    changeTarget: {
                        pickerKind = form?.kind ?? .expense
                        isPicking = true
                    },
                    done: { dismiss() }
                )
            } else {
                EntryPicker(kind: $pickerKind, sourceAccountID: form?.accountID ?? presetAccountID, choose: choose) {
                    if form != nil, form?.kind != .transfer || form?.counterAccountID != nil {
                        isPicking = false
                    } else {
                        dismiss()
                    }
                }
            }
        }
        .background(Theme.background)
        .denseLayoutTextLimit()
        .waitsForLedger()
        // Any command brings in what other writers changed, also one that has nothing to do
        // with this entry, such as a category added from the picker. An amount typed in a
        // currency its account no longer has is emptied before it can be saved in the new one.
        .onChange(of: model.snapshot.changeSequence) {
            if form?.dropStaleAmounts(in: model.snapshot) == true {
                problem = LedgerError.currencyChanged.errorDescription
            }
        }
    }

    private func choose(_ choice: EntryPicker.Choice) {
        var next = form ?? EntryForm(
            kind: pickerKind, snapshot: model.snapshot, today: model.today, accountID: presetAccountID
        )
        switch choice {
        case .category(let category):
            next.choose(category: category)
        case .account(let id):
            // The form keeps the two accounts distinct, as it does for a preset destination.
            next.choose(counterAccount: id, in: model.snapshot)
        }
        form = next
        isPicking = false
    }
}

/// What the entry sheet shows while the ledger has no account for a new entry: why, and the
/// way to the tab where an account is added or restored.
struct EntryObstacleView: View {
    @Environment(AppModel.self) private var model
    var obstacle: EntryObstacle
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: close)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            Spacer()
            VStack(spacing: 14) {
                Text(obstacle.title)
                    .font(.headline)
                Text(obstacle.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Go to Accounts") {
                    model.tab = .accounts
                    close()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.action)
            }
            .padding(.horizontal, 28)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// The first step: tabs for the entry type over a grid of categories or a list of accounts.
struct EntryPicker: View {
    enum Choice {
        case category(LedgerCore.Category)
        case account(UUID)
    }

    @Environment(AppModel.self) private var model
    @Binding var kind: EntryKind
    /// The transfer's source when it is already fixed. It is left out of the destinations.
    var sourceAccountID: UUID?
    var choose: (Choice) -> Void
    var cancel: () -> Void

    @State private var editor: CategoryEditor?

    private let tabs: [(EntryKind, String)] = [(.income, "INCOME"), (.expense, "EXPENSE"), (.transfer, "TRANSFER")]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: cancel)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            HStack(spacing: 0) {
                ForEach(tabs, id: \.0) { tab in
                    Button {
                        kind = tab.0
                    } label: {
                        VStack(spacing: 8) {
                            Text(tab.1)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(kind == tab.0 ? Theme.ink : .secondary)
                            Rectangle()
                                .fill(kind == tab.0 ? Theme.accent : .clear)
                                .frame(height: 3)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(kind == tab.0 ? .isSelected : [])
                }
            }
            .padding(.top, 14)
            Divider()

            ScrollView {
                if kind == .transfer {
                    accounts
                } else {
                    categories(kind == .income ? .income : .expense)
                }
            }
        }
        .sheet(item: $editor) { editor in
            CategoryEditView(editor: editor)
        }
    }

    private func categories(_ categoryKind: CategoryKind) -> some View {
        let items = model.snapshot.topLevelCategories(categoryKind)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 20) {
            ForEach(items) { category in
                Button {
                    choose(.category(category))
                } label: {
                    VStack(spacing: 6) {
                        IconTile(icon: category.icon, color: category.color, size: 58)
                        Text(category.name)
                            .font(.caption)
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            }
            Button {
                editor = CategoryEditor(categoryID: nil, kind: categoryKind, parentID: nil)
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 58, height: 58)
                        .overlay(Circle().strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4])).foregroundStyle(.secondary))
                    Text("New")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New category")
        }
        .padding(20)
    }

    private var accounts: some View {
        let balances = model.snapshot.balances(through: model.today)
        let items = EntryForm.transferDestinations(in: model.snapshot, from: sourceAccountID)
        return LazyVStack(alignment: .leading, spacing: 0) {
            Text("To account")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.vertical, 12)
            if items.isEmpty {
                Text("A transfer needs a second account. Add one on the Accounts tab.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { account in
                Button {
                    choose(.account(account.id))
                } label: {
                    HStack(spacing: 14) {
                        IconTile(icon: account.icon, color: account.color, size: 48, isAccount: true)
                        VStack(alignment: .leading, spacing: 2) {
                            // Named as the account menus name it, so two that read the
                            // same are told apart here too.
                            Text(AccountChoice.title(of: account.id, in: model.snapshot) ?? account.name)
                                .foregroundStyle(Theme.ink)
                            Text(AmountFormat.string(balances[account.id] ?? .zero, currency: account.currency))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }
}

/// The second step: accounts, amount, note, date, and the keypad.
struct EntryFormView: View {
    @Environment(AppModel.self) private var model
    @Binding var form: EntryForm
    @Binding var problem: String?
    var changeTarget: () -> Void
    var done: () -> Void

    @State private var confirmsDelete = false
    @State private var noteFocused = false

    var body: some View {
        let snapshot = model.snapshot
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: done)
                Spacer()
                Text(title).font(.headline)
                Spacer()
                if form.isNew {
                    Color.clear.frame(width: 56, height: 1)
                } else {
                    Button(role: .destructive) {
                        confirmsDelete = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .frame(width: 56, alignment: .trailing)
                    .accessibilityLabel("Delete entry")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            HStack(spacing: 10) {
                accountCard(snapshot)
                targetCard(snapshot)
            }
            .padding(.horizontal, 16)

            amounts(snapshot)
                .padding(.top, 14)

            subcategories(snapshot)

            VStack(spacing: 0) {
                // Return ends the note. A line break the note already holds, as an imported
                // or a pasted one can, is part of it and stays.
                NoteField(text: $form.note, isEditing: $noteFocused)
                    .overlay(alignment: .topLeading) {
                        if form.note.isEmpty {
                            Text("Note")
                                .foregroundStyle(Color(uiColor: .placeholderText))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, 10)
                Divider()
                DatePicker(
                    "Date",
                    selection: Binding(get: { form.day.date }, set: { form.day = LedgerDay(date: $0) }),
                    displayedComponents: .date
                )
                .padding(.vertical, 6)
            }
            .padding(.horizontal, 20)

            if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.expense)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
            }
            Spacer(minLength: 8)

            if noteFocused {
                Button("Done") { noteFocused = false }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            } else if form.isAmountEditable {
                KeypadView(press: { key in
                    problem = nil
                    form.press(key, in: snapshot)
                }, save: startSave)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            } else {
                Button("Save", action: startSave)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.action)
                    .padding(.bottom, 16)
            }
        }
        .confirmationDialog("Delete this entry?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.start {
                    await delete()
                }
            }
        }
    }

    private var title: String {
        switch form.kind {
        case .income: return "Income"
        case .expense: return "Expense"
        case .transfer: return "Transfer"
        case .adjustment: return "Balance adjustment"
        }
    }

    private var tone: Color {
        switch form.kind {
        case .income: return Theme.income
        case .expense: return Theme.expense
        case .transfer, .adjustment: return Theme.ink
        }
    }

    private func accountCard(_ snapshot: LedgerSnapshot) -> some View {
        let account = form.accountID.flatMap(snapshot.account)
        // The card names the account as the menu did, so the choice can be checked after it
        // is made, also between two accounts of one name and currency. An archived account
        // is in no menu: the form titles it apart from the menu's accounts and from the
        // account on the other card.
        let name = form.accountTitle(in: snapshot)
        return Menu {
            ForEach(AccountChoice.active(in: snapshot)) { item in
                Button {
                    form.choose(account: item.id, in: snapshot)
                    problem = nil
                } label: {
                    Label(item.title, systemImage: Theme.symbol(item.icon))
                }
            }
        } label: {
            card(
                caption: form.kind == .income ? "To account" : "From account",
                name: name ?? "Choose", icon: account?.icon ?? "creditcard",
                color: account?.color ?? "gray", keepsEnd: name != account?.name
            )
        }
        .disabled(form.kind == .adjustment)
        .accessibilityLabel("Account, \(name ?? "none")")
    }

    @ViewBuilder
    private func targetCard(_ snapshot: LedgerSnapshot) -> some View {
        switch form.kind {
        case .income, .expense:
            let root = form.categoryID.flatMap(snapshot.rootCategory)
            Button(action: changeTarget) {
                card(
                    caption: form.kind == .income ? "From category" : "To category",
                    name: root?.name ?? "Choose", icon: root?.icon ?? "questionmark", color: root?.color ?? "gray"
                )
            }
            .accessibilityLabel("Category, \(root?.name ?? "none")")
        case .transfer:
            let account = form.counterAccountID.flatMap(snapshot.account)
            let name = form.counterAccountTitle(in: snapshot)
            Button(action: changeTarget) {
                card(
                    caption: "To account", name: name ?? "Choose",
                    icon: account?.icon ?? "creditcard", color: account?.color ?? "gray",
                    keepsEnd: name != account?.name
                )
            }
            .accessibilityLabel("Receiving account, \(name ?? "none")")
        case .adjustment:
            card(caption: "Type", name: "Adjustment", icon: "arrow.triangle.2.circlepath", color: "gray")
        }
    }

    /// `keepsEnd` is for a name whose end tells it apart from another one, as the currency
    /// and the number added to an account's name do. Half the sheet's width cut exactly that
    /// end off, so such a name shrinks a little and then gives way in the middle.
    private func card(caption: String, name: String, icon: String, color: String, keepsEnd: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: Theme.symbol(icon)).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(caption).font(.caption).opacity(0.85)
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    .minimumScaleFactor(keepsEnd ? 0.8 : 1)
                    .truncationMode(keepsEnd ? .middle : .tail)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Theme.palette(color), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func amounts(_ snapshot: LedgerSnapshot) -> some View {
        if form.needsCounterAmount(in: snapshot) {
            HStack(spacing: 10) {
                amountField(.amount, caption: "Sent", display: form.amount.display, currency: form.currency(in: snapshot))
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                amountField(
                    .counterAmount, caption: "Received", display: form.counterAmount.display,
                    currency: form.counterCurrency(in: snapshot)
                )
            }
            .padding(.horizontal, 16)
        } else {
            VStack(spacing: 2) {
                Text(form.kind == .adjustment ? "Change" : title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(singleAmount(snapshot))
                    .font(.system(size: 38, weight: .regular))
                    .foregroundStyle(tone)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 20)
                    .accessibilityIdentifier("entry-amount")
            }
        }
    }

    private func singleAmount(_ snapshot: LedgerSnapshot) -> String {
        let symbol = CurrencySymbol.symbol(for: form.currency(in: snapshot) ?? "")
        if form.kind == .adjustment, let entry = form.entryID.flatMap(snapshot.entry) {
            return AmountFormat.string(
                entry.postings[0].amount, currency: form.currency(in: snapshot),
                fraction: .upToTwoKeepingSmall, showPlus: true
            )
        }
        return "\(form.amount.display)\u{00A0}\(symbol)"
    }

    private func amountField(_ field: EntryForm.Field, caption: String, display: String, currency: String?) -> some View {
        let active = form.activeField == field
        return Button {
            form.activeField = field
        } label: {
            VStack(spacing: 2) {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                Text("\(display)\u{00A0}\(CurrencySymbol.symbol(for: currency ?? ""))")
                    .font(.title2)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(active ? Theme.accent : Color.secondary.opacity(0.3), lineWidth: active ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(caption) amount")
        .accessibilityValue(display)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder
    private func subcategories(_ snapshot: LedgerSnapshot) -> some View {
        if form.kind == .income || form.kind == .expense,
           let root = form.categoryID.flatMap(snapshot.rootCategory) {
            // The active subcategories, and the archived one a stored entry is filed under.
            let children = form.subcategoryChoices(in: snapshot)
            if !children.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(children) { child in
                            let selected = form.categoryID == child.id
                            Button {
                                form.categoryID = selected ? root.id : child.id
                            } label: {
                                HStack(spacing: 4) {
                                    if child.isArchived {
                                        Image(systemName: "archivebox").font(.caption)
                                    }
                                    Text(child.name)
                                }
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .foregroundStyle(selected ? Color.white : child.isArchived ? Color.secondary : Theme.ink)
                                .background(selected ? Theme.palette(root.color) : Theme.chip, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(child.isArchived ? "\(child.name), archived" : child.name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.top, 10)
            }
        }
    }

    private func startSave() {
        model.start {
            await save()
        }
    }

    private func save() async {
        // What is saved is the form as it is at the tap.
        let sent = form
        do {
            let draft = try await checkedDraft(of: sent)
            if let id = sent.entryID {
                try await model.run(.updateEntry(id, draft, revision: sent.entryRevision))
            } else {
                try await model.run(.recordEntry(draft))
            }
            done()
        } catch LedgerError.currencyChanged {
            // The store has been refreshed by now. The fields take the currencies it shows.
            form.clearAmounts(in: model.snapshot)
            problem = LedgerError.currencyChanged.errorDescription
        } catch let error as LedgerError where error == .entryChanged || error == .unknownEntry {
            showEntryAsItIsNow(after: error)
        } catch LedgerError.ledgerReplaced {
            // The model has closed this sheet with its ledger and says why over the new one.
        } catch {
            problem = form.problem(in: model.snapshot) ?? AppModel.describe(error)
        }
    }

    /// The draft for Save, as the ledger on screen takes it.
    ///
    /// That ledger may be behind the file. When it refuses the draft, for a rate that is
    /// missing or a category that is archived, another writer may have put that right
    /// since, and a refusal that stays here never makes the app read the file. So the file
    /// is read, and a later state gets the draft to check once more. The form checks it as
    /// it checked the first: an entry saved again since its editor opened is still refused,
    /// and so is an amount whose account or valuation has changed currency. So is a
    /// transfer whose receiving account has, with nothing entered as received: the form
    /// that was refused for that missing amount is a whole transfer in the later state, in
    /// a currency it was never shown in. The command then names the entry's revision as
    /// before, for the store to check under its lock.
    private func checkedDraft(of form: EntryForm) async throws -> EntryDraft {
        do {
            return try form.draft(in: model.snapshot)
        } catch {
            guard try await model.takeInLaterState() else { throw error }
            return try form.draft(in: model.snapshot)
        }
    }

    /// Deletes the entry as the editor shows it. The command names the revision the form was
    /// filled in from, so an entry that another writer changed since is kept and shown.
    private func delete() async {
        guard let id = form.entryID else { return }
        do {
            try await model.run(.deleteEntry(id, revision: form.entryRevision))
            done()
        } catch let error as LedgerError where error == .entryChanged || error == .unknownEntry {
            showEntryAsItIsNow(after: error)
        } catch {
            model.errorMessage = AppModel.describe(error)
        }
    }

    /// Another writer saved or deleted the entry while it was open here, and the model shows
    /// the ledger as it is by now. A changed entry is loaded again, so the next Save or
    /// Delete starts from what it holds. A deleted one leaves nothing to edit: the model
    /// says so over the ledger without it.
    private func showEntryAsItIsNow(after error: LedgerError) {
        if error == .entryChanged, let current = form.entryID.flatMap(model.snapshot.entry) {
            form = EntryForm(editing: current, in: model.snapshot)
            problem = AppModel.describe(error)
        } else {
            model.errorMessage = AppModel.describe(LedgerError.unknownEntry)
            done()
        }
    }
}

/// Digits, four operations, and Save.
struct KeypadView: View {
    var press: (Keypad.Key) -> Void
    var save: () -> Void

    private let rowHeight: CGFloat = 52
    private let spacing: CGFloat = 6

    private struct Cell: Identifiable {
        var label: String
        var name: String
        var key: Keypad.Key
        var isOperation = false
        var id: String { name }
    }

    private var rows: [[Cell]] {
        func digit(_ value: Int) -> Cell {
            Cell(label: "\(value)", name: "\(value)", key: .digit(value))
        }
        func operation(_ value: Keypad.Operation, _ name: String) -> Cell {
            Cell(label: value.rawValue, name: name, key: .operation(value), isOperation: true)
        }
        return [
            [operation(.divide, "Divide"), digit(7), digit(8), digit(9)],
            [operation(.multiply, "Multiply"), digit(4), digit(5), digit(6)],
            [operation(.subtract, "Subtract"), digit(1), digit(2), digit(3)],
            [operation(.add, "Add"), Cell(label: AmountFormat.decimalSeparator, name: "Decimal separator", key: .decimal),
             digit(0), Cell(label: "=", name: "Equals", key: .equals, isOperation: true)],
        ]
    }

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            VStack(spacing: spacing) {
                ForEach(rows.indices, id: \.self) { index in
                    HStack(spacing: spacing) {
                        ForEach(rows[index]) { cell in
                            Button {
                                press(cell.key)
                            } label: {
                                Text(cell.label)
                                    .font(.title2)
                                    .foregroundStyle(cell.isOperation ? Theme.accent : Theme.ink)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: rowHeight)
                                    .background(cell.isOperation ? Theme.chip : Theme.chrome, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(cell.name)
                        }
                    }
                }
            }
            VStack(spacing: spacing) {
                side("delete.left", "Backspace", height: rowHeight, tint: Theme.ink, fill: Theme.chrome) {
                    press(.backspace)
                }
                side("xmark", "Clear", height: rowHeight, tint: Theme.ink, fill: Theme.chrome) {
                    press(.clear)
                }
                side("checkmark", "Save", height: rowHeight * 2 + spacing, tint: .white, fill: Theme.action, action: save)
            }
            .frame(width: 68)
        }
    }

    private func side(
        _ icon: String, _ name: String, height: CGFloat, tint: Color, fill: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(fill, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}
