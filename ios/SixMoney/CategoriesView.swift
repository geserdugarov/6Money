import Charts
import LedgerCore
import LedgerPresentation
import SwiftUI

struct CategoriesView: View {
    @Environment(AppModel.self) private var model
    @State private var kind: CategoryKind = .expense
    @State private var showsManager = false
    @State private var editor: CategoryEditor?

    private let columns = 4
    private let spacing: CGFloat = 8

    var body: some View {
        let screen = CategoriesScreen(
            snapshot: model.snapshot, kind: kind, period: model.period, scope: model.scope,
            settings: model.settings
        )
        Screen {
            HeaderBar {
                Button {
                    showsManager = true
                } label: {
                    Image(systemName: "pencil")
                }
                .accessibilityLabel("Edit categories")
            }
            PeriodBar()
        } content: {
            ScrollView {
                layout(screen)
                    .padding(.horizontal, 12)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
            }
        }
        .sheet(isPresented: $showsManager) {
            NavigationStack {
                CategoryListView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsManager = false }
                        }
                    }
            }
        }
        .sheet(item: $editor) { editor in
            CategoryEditView(editor: editor)
        }
    }

    /// Four tiles across the top, two on each side of the ring, and the rest below.
    private func layout(_ screen: CategoriesScreen) -> some View {
        let tiles = screen.tiles
        let top = Array(tiles.prefix(columns))
        let side = Array(tiles.dropFirst(columns).prefix(4))
        let rest = Array(tiles.dropFirst(columns + 4))
        return VStack(spacing: 18) {
            HStack(alignment: .top, spacing: spacing) {
                ForEach(0..<columns, id: \.self) { index in
                    cell(index < top.count ? top[index] : nil)
                }
            }
            HStack(alignment: .center, spacing: spacing) {
                VStack(spacing: 18) {
                    cell(side.count > 0 ? side[0] : nil)
                    cell(side.count > 2 ? side[2] : nil)
                }
                ring(screen)
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
                VStack(spacing: 18) {
                    cell(side.count > 1 ? side[1] : nil)
                    cell(side.count > 3 ? side[3] : nil)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns), spacing: 18) {
                ForEach(rest) { tile in
                    tileButton(tile)
                }
                Button {
                    editor = CategoryEditor(categoryID: nil, kind: kind, parentID: nil)
                } label: {
                    VStack(spacing: 5) {
                        Text("New").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "plus")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 56, height: 56)
                            .overlay(
                                Circle().strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4]))
                                    .foregroundStyle(.secondary)
                            )
                        Text(" ").font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New category")
            }
        }
    }

    @ViewBuilder
    private func cell(_ tile: CategoriesScreen.Tile?) -> some View {
        if let tile {
            tileButton(tile).frame(maxWidth: .infinity)
        } else {
            Color.clear.frame(maxWidth: .infinity).frame(height: 1)
        }
    }

    /// A tile starts an entry in its category. An archived category takes none: its tile
    /// stays for the total the period holds, marked as archived and turned off, so it is
    /// not taken for a button that does nothing.
    private func tileButton(_ tile: CategoriesScreen.Tile) -> some View {
        let hasTotal = tile.hasTotal
        return Button {
            model.entryRequest = EntryRequest(start: .form(EntryForm(
                kind: kind == .income ? .income : .expense, snapshot: model.snapshot, today: model.today,
                accountID: model.newEntryAccountID, categoryID: tile.id
            )))
        } label: {
            VStack(spacing: 5) {
                Text(tile.name)
                    .font(.caption)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                IconTile(icon: tile.icon, color: hasTotal ? tile.color : "gray", size: 56)
                    .opacity(hasTotal ? 1 : 0.45)
                    .overlay(alignment: .bottomTrailing) {
                        if tile.isArchived {
                            Image(systemName: "archivebox.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(Color.gray, in: Circle())
                                .overlay(Circle().stroke(Theme.background, lineWidth: 2))
                                .offset(x: 6, y: 4)
                        }
                    }
                Text(tile.total)
                    .font(.caption)
                    .foregroundStyle(hasTotal ? Theme.palette(tile.color) : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(tile.isArchived)
        .opacity(tile.isArchived ? 0.6 : 1)
        .accessibilityLabel(tile.accessibilityLabel)
    }

    private func ring(_ screen: CategoriesScreen) -> some View {
        Button {
            kind = kind == .expense ? .income : .expense
        } label: {
            ZStack {
                if screen.segments.isEmpty {
                    Circle()
                        .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 14)
                } else {
                    Chart(screen.segments) { segment in
                        SectorMark(angle: .value("Total", segment.value), innerRadius: .ratio(0.84), angularInset: 1)
                            .foregroundStyle(Theme.palette(segment.color))
                    }
                    .chartLegend(.hidden)
                }
                VStack(spacing: 3) {
                    Text(kind == .expense ? "Expenses" : "Income")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                    Text(kind == .expense ? screen.expenseTotal : screen.incomeTotal)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(kind == .expense ? Theme.expense : Theme.income)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(kind == .expense ? screen.incomeTotal : screen.expenseTotal)
                        .font(.subheadline)
                        .foregroundStyle(kind == .expense ? Theme.income : Theme.expense)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                .padding(.horizontal, 26)
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            kind == .expense
                ? "Expenses \(screen.expenseTotal), income \(screen.incomeTotal)"
                : "Income \(screen.incomeTotal), expenses \(screen.expenseTotal)"
        )
        .accessibilityHint("Switches between expenses and income")
    }
}
