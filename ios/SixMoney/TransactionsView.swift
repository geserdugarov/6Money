import LedgerCore
import LedgerPresentation
import SwiftUI

struct TransactionsView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var isSearching = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let screen = TransactionsScreen(
            snapshot: model.snapshot, period: model.period, scope: model.scope, settings: model.settings,
            today: model.today, query: isSearching ? query : ""
        )
        Screen {
            HeaderBar {
                Button {
                    isSearching.toggle()
                    searchFocused = isSearching
                    if !isSearching {
                        query = ""
                    }
                } label: {
                    Image(systemName: isSearching ? "xmark" : "magnifyingglass")
                }
                .accessibilityLabel(isSearching ? "Close search" : "Search")
            }
            if isSearching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Note, category, or account", text: $query)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }
            PeriodBar()
        } content: {
            List {
                if !isSearching || query.isEmpty {
                    HStack(spacing: 12) {
                        balanceCard("Starting balance", screen.startingBalance)
                        balanceCard("Ending balance", screen.endingBalance)
                    }
                    .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    if let remainder = screen.roundingRemainder {
                        // The days below are rounded one by one, so with the starting balance
                        // they can miss the ending balance by a cent. This is the difference.
                        Text("Rounding \(remainder)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .accessibilityLabel("Rounding, \(remainder)")
                    }
                }

                if screen.sections.isEmpty {
                    Text(isSearching && !query.isEmpty ? "Nothing matches in this period." : "No entries in this period.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                ForEach(screen.sections) { section in
                    DayHeaderView(section: section)
                        .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 4, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    ForEach(section.rows) { row in
                        Button {
                            if let entry = model.snapshot.entry(row.id) {
                                model.entryRequest = EntryRequest(start: .form(EntryForm(editing: entry, in: model.snapshot)))
                            }
                        } label: {
                            TransactionRowView(row: row)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                // The row's own revision: an entry that another writer
                                // changed since it was listed stays, and is shown.
                                model.start {
                                    await model.perform(.deleteEntry(row.id, revision: row.revision))
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(model.isWorking)
                        }
                    }
                }

                Color.clear
                    .frame(height: 72)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .overlay(alignment: .bottomTrailing) {
                Button {
                    model.entryRequest = EntryRequest(start: .pick(.expense, accountID: model.newEntryAccountID))
                } label: {
                    Image(systemName: "plus")
                        .font(.title.weight(.light))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 64, height: 64)
                        .background(Theme.palette("amber"), in: Circle())
                        .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
                }
                .accessibilityLabel("Add entry")
                .padding(20)
            }
        }
    }

    private func balanceCard(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .background(Theme.chrome, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

struct DayHeaderView: View {
    var section: TransactionsScreen.Section

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(section.dayNumber)
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 1) {
                Text(section.relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(section.monthYear)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(section.net)
                .font(.title3)
                .foregroundStyle(Theme.color(section.netTone))
        }
        .accessibilityElement(children: .combine)
    }
}

struct TransactionRowView: View {
    var row: TransactionsScreen.Row

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            IconTile(icon: row.icon, color: row.color, size: 46, isAccount: row.isAccountTile)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.body)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Image(systemName: Theme.symbol(row.subtitleIcon)).font(.caption)
                    Text(row.subtitle).font(.subheadline).lineLimit(1)
                }
                .foregroundStyle(.secondary)
                if !row.note.isEmpty {
                    Text(row.note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Text(row.amount)
                .font(.body)
                .foregroundStyle(row.tone == .neutral ? Theme.ink : Theme.color(row.tone))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        // The label names the kind of entry and the signed amount, which color alone would not.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }
}
