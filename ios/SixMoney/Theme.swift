import LedgerCore
import LedgerPresentation
import SwiftUI
import UIKit

extension Color {
    /// A color with separate light and dark values, given as `0xRRGGBB`.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        })
    }
}

enum Theme {
    static let accent = Color(light: 0x3F47A8, dark: 0xA3A9FF)
    /// The fill behind white text on a prominent button. It keeps its contrast in dark mode.
    static let action = Color(light: 0x3F47A8, dark: 0x4F58C2)
    static let income = Color(light: 0x3FA98F, dark: 0x5FD0B5)
    static let expense = Color(light: 0xD4507A, dark: 0xF07A9E)
    static let chrome = Color(light: 0xEFEEF3, dark: 0x1C1C1E)
    static let background = Color(light: 0xF9F7FD, dark: 0x000000)
    static let chip = Color(light: 0xDFE0F4, dark: 0x2B2C47)
    static let ink = Color(light: 0x1C1C2E, dark: 0xF2F2F7)

    static func color(_ tone: Tone) -> Color {
        switch tone {
        case .income: return income
        case .expense: return expense
        case .neutral: return .secondary
        }
    }

    private static let swatches: [String: Color] = [
        "yellow": Color(light: 0xEFC93A, dark: 0xD9B32C),
        "graphite": Color(light: 0x3F3F41, dark: 0x5A5A5E),
        "orange": Color(light: 0xE0782F, dark: 0xE0782F),
        "purple": Color(light: 0x6B3FB0, dark: 0x8A5FD0),
        "indigo": Color(light: 0x3F47A8, dark: 0x5C65CC),
        "teal": Color(light: 0x45A9BB, dark: 0x45A9BB),
        "navy": Color(light: 0x1F2A80, dark: 0x3A47A8),
        "amber": Color(light: 0xEDB23C, dark: 0xD9A030),
        "green": Color(light: 0x4F8F45, dark: 0x5FA554),
        "mint": Color(light: 0x8FC68F, dark: 0x7DB67D),
        "blue": Color(light: 0x3F7FD0, dark: 0x4F8FE0),
        "sky": Color(light: 0x5DB4EE, dark: 0x5DB4EE),
        "brown": Color(light: 0x7A5A4E, dark: 0x8F6E61),
        "slate": Color(light: 0x62798A, dark: 0x768E9F),
        "gray": Color(light: 0x9A9A9E, dark: 0x8A8A8E),
        "red": Color(light: 0xC8321F, dark: 0xDC4632),
        "pink": Color(light: 0xD4507A, dark: 0xE0668E),
    ]

    static func palette(_ key: String) -> Color {
        swatches[key] ?? Color.gray
    }

    /// The symbol name, or a fallback when the system has no symbol by that name.
    static func symbol(_ name: String) -> String {
        UIImage(systemName: name) == nil ? "questionmark" : name
    }
}

/// A colored tile with a white symbol: a rounded square for accounts, a circle for categories.
struct IconTile: View {
    var icon: String
    var color: String
    var size: CGFloat = 52
    var isAccount = false

    var body: some View {
        let base = Theme.palette(color)
        Image(systemName: Theme.symbol(icon))
            .font(.system(size: size * 0.42))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [base.opacity(0.82), base], startPoint: .top, endPoint: .bottom),
                in: isAccount ? AnyShape(RoundedRectangle(cornerRadius: size * 0.2)) : AnyShape(Circle())
            )
            .accessibilityHidden(true)
    }
}

/// The bar at the top of each tab: Settings, what is in scope and its value, and one action.
struct HeaderBar<Trailing: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let header = HeaderModel(snapshot: model.snapshot, scope: model.scope, today: model.today)
        HStack(alignment: .center) {
            Button {
                model.showsSettings = true
            } label: {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 28, weight: .light))
            }
            .accessibilityLabel("Settings")
            .frame(width: 48, alignment: .leading)

            Spacer(minLength: 4)
            Menu {
                Button(AccountChoice.allAccountsTitle) { model.scope = .all }
                ForEach(AccountChoice.active(in: model.snapshot)) { account in
                    Button(account.title) { model.scope = .account(account.id) }
                }
            } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        Text(header.title).font(.subheadline)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    Text(header.total)
                        .font(header.missingRates.isEmpty ? .title2.weight(.medium) : .subheadline)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .accessibilityLabel("\(header.title), \(header.total)")
            Spacer(minLength: 4)

            trailing
                .font(.system(size: 24, weight: .light))
                .frame(width: 48, alignment: .trailing)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

/// The period chip with arrows that step to the previous and next period.
struct PeriodBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Button {
                model.stepPeriod(-1)
            } label: {
                Image(systemName: "chevron.left.2").font(.title3.weight(.light))
            }
            .accessibilityLabel("Previous period")
            .frame(width: 48, alignment: .leading)

            Spacer(minLength: 4)
            Button {
                model.showsPeriodSheet = true
            } label: {
                HStack(spacing: 8) {
                    Text(PeriodText.badge(model.period))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(lineWidth: 1.5))
                    Text(PeriodText.title(model.period, settings: model.settings, today: model.today))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Theme.chip, in: Capsule())
            }
            .accessibilityLabel("Period")
            .accessibilityValue(PeriodText.title(model.period, settings: model.settings, today: model.today))
            Spacer(minLength: 4)

            Button {
                model.stepPeriod(1)
            } label: {
                Image(systemName: "chevron.right.2").font(.title3.weight(.light))
            }
            .accessibilityLabel("Next period")
            .frame(width: 48, alignment: .trailing)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }
}

extension View {
    /// Limits text scaling on the dense custom layouts, which hold up to the first
    /// accessibility size. A sheet does not inherit the limit from the view that presents it.
    func denseLayoutTextLimit() -> some View {
        dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

extension LedgerDay {
    /// Noon on this day in the device's calendar, for date pickers.
    var date: Date {
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = 12
        return Calendar(identifier: .gregorian).date(from: parts) ?? Date()
    }

    init(date: Date) {
        self = LedgerDay.today(now: date)
    }
}
