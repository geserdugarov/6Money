import LedgerCore
import LedgerPresentation
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let screen = OverviewScreen(
            snapshot: model.snapshot, period: model.period, scope: model.scope, settings: model.settings
        )
        Screen {
            HeaderBar {
                Color.clear.frame(width: 1, height: 1)
            }
            PeriodBar()
        } content: {
            ScrollView {
                VStack(spacing: 16) {
                    card {
                        ForEach(screen.flows) { line in
                            lineRow(line, emphasized: line.label == "Net change")
                        }
                    }
                    card {
                        ForEach(screen.balances) { line in
                            lineRow(line, emphasized: false)
                        }
                    }
                    if let note = screen.roundingNote {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                    bars("Spending by category", screen.spending, empty: "No spending in this period.")
                    bars("Income by category", screen.income, empty: "No income in this period.")
                }
                .padding(16)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Theme.chrome, in: RoundedRectangle(cornerRadius: 16))
    }

    private func lineRow(_ line: OverviewScreen.Line, emphasized: Bool) -> some View {
        HStack {
            Text(line.label)
                .font(emphasized ? .headline : .body)
                .foregroundStyle(Theme.ink)
            Spacer()
            Text(line.value)
                .font(emphasized ? .headline : .body)
                .foregroundStyle(line.tone == .neutral ? Theme.ink : Theme.color(line.tone))
        }
        .accessibilityElement(children: .combine)
    }

    private func bars(_ title: String, _ items: [OverviewScreen.Bar], empty: String) -> some View {
        card {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            if items.isEmpty {
                Text(empty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(items) { bar in
                HStack(spacing: 12) {
                    IconTile(icon: bar.icon, color: bar.color, size: 36)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(bar.name).font(.subheadline).foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer()
                            Text(bar.total).font(.subheadline).foregroundStyle(Theme.ink)
                            Text(bar.percent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 38, alignment: .trailing)
                        }
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.15))
                                Capsule()
                                    .fill(Theme.palette(bar.color))
                                    .frame(width: max(4, proxy.size.width * bar.share))
                            }
                        }
                        .frame(height: 6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(bar.name), \(bar.total), \(bar.percent)")
            }
        }
    }
}
