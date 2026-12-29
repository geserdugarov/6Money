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
    @State private var day = Date()
    @State private var rangeStart = Date()
    @State private var rangeEnd = Date()

    var body: some View {
        let options = PeriodOption.all(current: model.period, today: model.today, settings: model.settings)
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    switch picking {
                    case .day:
                        DatePicker("Day", selection: $day, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                        Button("Show this day") {
                            select(.day(LedgerDay(date: day)))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.action)
                    case .range:
                        DatePicker("From", selection: $rangeStart, displayedComponents: .date)
                        DatePicker("To", selection: $rangeEnd, displayedComponents: .date)
                        Button("Show this range") {
                            let first = LedgerDay(date: rangeStart)
                            let last = LedgerDay(date: rangeEnd)
                            select(.range(start: min(first, last), end: max(first, last)))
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
        day = model.today.date
        if let bounds = model.period.bounds(model.settings) {
            rangeStart = bounds.lowerBound.date
            rangeEnd = bounds.upperBound.date
            if case .day(let current) = model.period {
                day = current.date
            }
        } else {
            rangeStart = model.today.adding(days: -29).date
            rangeEnd = model.today.date
        }
    }
}
