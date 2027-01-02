import LedgerCore
import LedgerPresentation
import SwiftUI

/// Which account the account form edits. Nil creates one.
struct AccountEditor: Identifiable {
    let id = UUID()
    var accountID: UUID?
}

/// Which category the category form edits. Nil creates one of `kind` under `parentID`.
struct CategoryEditor: Identifiable {
    let id = UUID()
    var categoryID: UUID?
    var kind: CategoryKind
    var parentID: UUID?
}

/// Grids for choosing a color and a symbol.
struct AppearancePicker: View {
    @Binding var icon: String
    @Binding var color: String
    var icons: [String]
    var isAccount: Bool

    var body: some View {
        Section("Color") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                ForEach(Appearance.colors, id: \.self) { key in
                    Button {
                        color = key
                    } label: {
                        Circle()
                            .fill(Theme.palette(key))
                            .frame(width: 36, height: 36)
                            .overlay {
                                if color == key {
                                    Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(key)
                    .accessibilityAddTraits(color == key ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
        Section("Icon") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                ForEach(icons, id: \.self) { name in
                    Button {
                        icon = name
                    } label: {
                        IconTile(icon: name, color: icon == name ? color : "gray", size: 40, isAccount: isAccount)
                            .opacity(icon == name ? 1 : 0.55)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(icon == name ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
    }
}

struct AccountEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var editor: AccountEditor

    @State private var name = ""
    @State private var currency = ""
    @State private var icon = Appearance.accountIcons[0]
    @State private var color = Appearance.colors[4]
    /// The revision of the account the fields were filled in from. Save, Archive and
    /// Restore name it, and the ledger refuses them when the account has been saved again
    /// since.
    @State private var revision: Int?
    @State private var problem: String?
    /// Why the star, Archive or Restore was refused. It is shown under those buttons, which
    /// can be a screen away from the name.
    @State private var actionProblem: String?
    @State private var loaded = false

    var body: some View {
        let existing = editor.accountID.flatMap(model.snapshot.account)
        let currencyLocked = existing?.isCurrencyLocked ?? false
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    HStack {
                        Text("Currency")
                        Spacer()
                        TextField("USD", text: $currency)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .disabled(currencyLocked)
                            .foregroundStyle(currencyLocked ? .secondary : .primary)
                            .frame(maxWidth: 120)
                    }
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(Theme.expense)
                    } else if currencyLocked {
                        Text("An account that has held entries keeps its currency.")
                    }
                }
                AppearancePicker(icon: $icon, color: $color, icons: Appearance.accountIcons, isAccount: true)
                if let existing {
                    Section {
                        if !existing.isArchived, !existing.isDefault {
                            Button("Make default account") {
                                // The star is for the account the fields above show, as
                                // Archive below is.
                                let revision = revision
                                model.start {
                                    await makeDefault(id: existing.id, revision: revision)
                                }
                            }
                        }
                        Button(existing.isArchived ? "Restore account" : "Archive account") {
                            // The action is for the account the fields above were filled in
                            // from, which is the revision Save names too.
                            let archived = !existing.isArchived
                            let revision = revision
                            model.start {
                                await setArchived(archived, id: existing.id, revision: revision)
                            }
                        }
                    } footer: {
                        if let actionProblem {
                            Text(actionProblem).foregroundStyle(Theme.expense)
                        } else {
                            Text("An archived account keeps its history. It leaves the account lists and the total.")
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New account" : "Edit account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // The draft is the fields as they are at the tap.
                        let draft = AccountDraft(
                            name: name, currency: CurrencyCode.typed(currency),
                            icon: icon, color: color
                        )
                        let revision = revision
                        model.start {
                            await save(draft, revision: revision)
                        }
                    }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let existing {
                    load(existing)
                } else {
                    currency = model.snapshot.reportingCurrency
                    icon = Appearance.accountIcon(at: model.snapshot.accounts.count)
                    color = Appearance.color(at: model.snapshot.accounts.count + 4)
                }
            }
        }
        .waitsForLedger()
    }

    private func load(_ account: Account) {
        name = account.name
        currency = account.currency
        icon = account.icon
        color = account.color
        revision = account.revision
    }

    private func save(_ draft: AccountDraft, revision: Int?) async {
        do {
            if let id = editor.accountID {
                try await model.run(.updateAccount(id, draft, revision: revision))
            } else {
                try await model.run(.createAccount(draft))
            }
            dismiss()
        } catch LedgerError.accountChanged {
            // Another writer saved the account while it was open here, and the model shows
            // the ledger as it is by now. The fields start again from what the account holds,
            // so the next Save changes that and puts nothing earlier back.
            if let current = editor.accountID.flatMap(model.snapshot.account) {
                load(current)
            }
            problem = LedgerError.accountChanged.errorDescription
        } catch {
            problem = AppModel.describe(error)
        }
    }

    /// Archives or restores the account the fields were filled in from, and names that
    /// revision, as Save does.
    ///
    /// It once named the revision of the account in the snapshot at the tap. That snapshot
    /// can be later than the fields: a Save the ledger refused, for a name that was emptied,
    /// reads the file again and leaves the editor open. Archive then acted on an account
    /// that another writer had renamed or starred, under fields that still showed it as it
    /// was before.
    private func setArchived(_ archived: Bool, id: UUID, revision: Int?) async {
        do {
            try await model.run(.setAccountArchived(id, archived, revision: revision))
            dismiss()
        } catch LedgerError.accountChanged {
            // Another writer saved the account since the fields were filled in: it may have
            // the star now, which archiving would clear. The model shows the ledger as it
            // is by now, so the section reads the account as it is, and the fields start
            // again from it as they do after a refused Save.
            if let current = model.snapshot.account(id) {
                load(current)
            }
            actionProblem = LedgerError.accountChanged.errorDescription
        } catch {
            actionProblem = AppModel.describe(error)
        }
    }

    /// Gives the star to the account the fields were filled in from, and names that
    /// revision, as Save and Archive do.
    ///
    /// The button is drawn from the account in the snapshot, which can be later than the
    /// fields, as it can for Archive. Sent without a revision, the star went to an account
    /// that another writer had renamed and moved to another currency, under fields that
    /// still showed the earlier name and currency, and new entries then started on it.
    private func makeDefault(id: UUID, revision: Int?) async {
        do {
            try await model.run(.setDefaultAccount(id, revision: revision))
            dismiss()
        } catch LedgerError.accountChanged {
            // The fields start again from the account as it is, and the next tap stars that.
            if let current = model.snapshot.account(id) {
                load(current)
            }
            actionProblem = LedgerError.accountChanged.errorDescription
        } catch {
            actionProblem = AppModel.describe(error)
        }
    }
}

struct CategoryEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var editor: CategoryEditor

    @State private var name = ""
    @State private var icon = Appearance.categoryIcons[0]
    @State private var color = Appearance.colors[0]
    /// The revision of the category the fields were filled in from. Save, Archive and
    /// Restore name it, as for an account.
    @State private var revision: Int?
    @State private var problem: String?
    /// Why Archive or Restore was refused, shown under that button.
    @State private var archiveProblem: String?
    @State private var loaded = false
    @State private var child: CategoryEditor?

    var body: some View {
        let existing = editor.categoryID.flatMap(model.snapshot.category)
        let parentID = existing?.parentID ?? editor.parentID
        let parent = parentID.flatMap(model.snapshot.category)
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(Theme.expense)
                    } else if let parent {
                        Text("A subcategory of \(parent.name).")
                    }
                }
                AppearancePicker(icon: $icon, color: $color, icons: Appearance.categoryIcons, isAccount: false)
                if let existing {
                    if existing.parentID == nil {
                        Section("Subcategories") {
                            ForEach(model.snapshot.subcategories(of: existing.id, includeArchived: true)) { item in
                                Button {
                                    child = CategoryEditor(categoryID: item.id, kind: item.kind, parentID: existing.id)
                                } label: {
                                    HStack {
                                        Text(item.name).foregroundStyle(item.isArchived ? .secondary : .primary)
                                        Spacer()
                                        if item.isArchived {
                                            Text("Archived").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            Button("Add subcategory") {
                                child = CategoryEditor(categoryID: nil, kind: existing.kind, parentID: existing.id)
                            }
                        }
                    }
                    Section {
                        Button(existing.isArchived ? "Restore category" : "Archive category") {
                            // The action is for the category the fields above were filled in
                            // from, which is the revision Save names too.
                            let archived = !existing.isArchived
                            let revision = revision
                            model.start {
                                await setArchived(archived, id: existing.id, revision: revision)
                            }
                        }
                    } footer: {
                        if let archiveProblem {
                            Text(archiveProblem).foregroundStyle(Theme.expense)
                        } else {
                            Text("An archived category keeps its history. It is no longer offered for new entries.")
                        }
                    }
                }
            }
            .navigationTitle(title(existing, parent))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // The draft is the fields as they are at the tap.
                        let draft = CategoryDraft(kind: editor.kind, parentID: parentID, name: name, icon: icon, color: color)
                        let revision = revision
                        model.start {
                            await save(draft, revision: revision)
                        }
                    }
                }
            }
            .sheet(item: $child) { editor in
                CategoryEditView(editor: editor)
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let existing {
                    load(existing)
                } else if let parent {
                    icon = parent.icon
                    color = parent.color
                } else {
                    let count = model.snapshot.categories.count
                    icon = Appearance.categoryIcon(at: count)
                    color = Appearance.color(at: count)
                }
            }
        }
        .waitsForLedger()
    }

    private func title(_ existing: LedgerCore.Category?, _ parent: LedgerCore.Category?) -> String {
        if existing != nil {
            return parent == nil ? "Edit category" : "Edit subcategory"
        }
        return parent == nil ? "New category" : "New subcategory"
    }

    private func load(_ category: LedgerCore.Category) {
        name = category.name
        icon = category.icon
        color = category.color
        revision = category.revision
    }

    private func save(_ draft: CategoryDraft, revision: Int?) async {
        do {
            if let id = editor.categoryID {
                try await model.run(.updateCategory(id, draft, revision: revision))
            } else {
                try await model.run(.createCategory(draft))
            }
            dismiss()
        } catch LedgerError.categoryChanged {
            // As for an account: the fields start again from the category as it is now.
            if let current = editor.categoryID.flatMap(model.snapshot.category) {
                load(current)
            }
            problem = LedgerError.categoryChanged.errorDescription
        } catch {
            problem = AppModel.describe(error)
        }
    }

    /// Archives or restores the category the fields were filled in from, and names that
    /// revision, as for an account.
    ///
    /// Saving a subcategory from this editor reads the file again and leaves the editor
    /// open. With Food renamed to Groceries somewhere else meanwhile, the name field still
    /// read Food, and Archive, naming the revision in the snapshot, archived Groceries with
    /// no refusal.
    private func setArchived(_ archived: Bool, id: UUID, revision: Int?) async {
        do {
            try await model.run(.setCategoryArchived(id, archived, revision: revision))
            dismiss()
        } catch LedgerError.categoryChanged {
            if let current = model.snapshot.category(id) {
                load(current)
            }
            archiveProblem = LedgerError.categoryChanged.errorDescription
        } catch {
            archiveProblem = AppModel.describe(error)
        }
    }
}

/// Every category of one kind, including archived ones, for editing.
struct CategoryListView: View {
    @Environment(AppModel.self) private var model
    @State private var kind: CategoryKind = .expense
    @State private var editor: CategoryEditor?

    var body: some View {
        List {
            Picker("Type", selection: $kind) {
                Text("Expenses").tag(CategoryKind.expense)
                Text("Income").tag(CategoryKind.income)
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)

            ForEach(model.snapshot.topLevelCategories(kind, includeArchived: true)) { category in
                let children = model.snapshot.subcategories(of: category.id, includeArchived: true)
                Button {
                    editor = CategoryEditor(categoryID: category.id, kind: category.kind, parentID: nil)
                } label: {
                    HStack(spacing: 12) {
                        IconTile(icon: category.icon, color: category.color, size: 36)
                            .opacity(category.isArchived ? 0.45 : 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.name)
                                .foregroundStyle(category.isArchived ? .secondary : .primary)
                            if !children.isEmpty {
                                Text(children.map(\.name).joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if category.isArchived {
                            Text("Archived").font(.caption).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Button("Add category") {
                editor = CategoryEditor(categoryID: nil, kind: kind, parentID: nil)
            }
        }
        .navigationTitle("Categories")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { editor in
            CategoryEditView(editor: editor)
        }
    }
}
