import LedgerCore
import LedgerPresentation
import SwiftUI

/// Chooses what stretch of time the Categories, Transactions, and Overview tabs cover.
struct PeriodSheet: View {
    private enum Picking {
        case day, range
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picking: Picking?
    /// The days the pickers show, as ledger days. They are set when the sheet appears.
    ///
    /// The sheet once kept a moment in time for each picker and took the ledger day from it
    /// at the button. A moment falls on another day once the time zone changes: 2 March
    /// picked at noon in Novosibirsk was 1 March in Los Angeles, and the button then showed
    /// a day nobody had picked.
    @State private var day = LedgerDay.today()
    @State private var rangeStart = LedgerDay.today()
    @State private var rangeEnd = LedgerDay.today()

    /// A picker's date for a day the sheet holds: noon on that day where the device is now,
    /// read back as the day it falls on there.
    private func date(of day: Binding<LedgerDay>) -> Binding<Date> {
        Binding(get: { day.wrappedValue.date }, set: { day.wrappedValue = LedgerDay(date: $0) })
    }

    var body: some View {
        let options = PeriodOption.all(current: model.period, today: model.today, settings: model.settings)
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    switch picking {
                    case .day:
                        DatePicker("Day", selection: date(of: $day), displayedComponents: .date)
                            .datePickerStyle(.graphical)
                        Button("Show this day") {
                            select(.day(day))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.action)
                    case .range:
                        DatePicker("From", selection: date(of: $rangeStart), displayedComponents: .date)
                        DatePicker("To", selection: date(of: $rangeEnd), displayedComponents: .date)
                        Button("Show this range") {
                            select(.range(start: min(rangeStart, rangeEnd), end: max(rangeStart, rangeEnd)))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.action)
                        .padding(.top, 8)
                    case nil:
                        if let range = options.first(where: { $0.kind == .range }) {
                            tile(range)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                            ForEach(options.filter { $0.kind != .range }) { option in
                                tile(option)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Period")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(picking == nil ? "Close" : "Back") {
                        if picking == nil {
                            dismiss()
                        } else {
                            picking = nil
                        }
                    }
                }
            }
        }
        .onAppear(perform: prepare)
        .denseLayoutTextLimit()
    }

    private func tile(_ option: PeriodOption) -> some View {
        Button {
            if let period = option.period {
                select(period)
            } else {
                picking = option.kind == .range ? .range : .day
            }
        } label: {
            VStack(spacing: 6) {
                Text(option.badge)
                    .font(.headline)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(lineWidth: 1.5))
                Text(option.title)
                    .font(.body.weight(.medium))
                Text(option.subtitle.isEmpty ? " " : option.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 92)
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .background(option.isSelected ? Theme.chip : Theme.chrome, in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(option.isSelected ? Theme.accent : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.subtitle.isEmpty ? option.title : "\(option.title), \(option.subtitle)")
        .accessibilityAddTraits(option.isSelected ? .isSelected : [])
    }

    private func select(_ period: Period) {
        model.period = period
        dismiss()
    }

    private func prepare() {
        day = model.today
        if let bounds = model.period.bounds(model.settings) {
            rangeStart = bounds.lowerBound
            rangeEnd = bounds.upperBound
            if case .day(let current) = model.period {
                day = current
            }
        } else {
            rangeStart = model.today.adding(days: -29)
            rangeEnd = model.today
        }
    }
}
