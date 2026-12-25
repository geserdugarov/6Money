import Foundation

/// The names an account or category can use for its color and icon.
/// Colors are palette keys the app maps to real colors. Icons are SF Symbol names.
public enum Appearance {
    public static let colors = [
        "yellow", "graphite", "orange", "purple", "indigo", "teal", "navy", "amber",
        "green", "mint", "blue", "sky", "brown", "slate", "gray", "red", "pink",
    ]

    public static let accountIcons = [
        "creditcard", "banknote", "wallet.bifold", "building.columns", "lock.square",
        "dollarsign.circle", "bag", "briefcase", "gift", "globe", "house", "iphone",
    ]

    public static let categoryIcons = [
        "fork.knife", "car", "cart", "house", "heart", "figure.walk", "bag", "tshirt",
        "airplane", "gamecontroller", "book", "pawprint", "cross.case", "wrench.and.screwdriver",
        "gift", "graduationcap", "building.2", "doc.text", "sparkles", "ellipsis.circle",
        "banknote", "chart.line.uptrend.xyaxis", "building.columns", "person", "bolt",
        "phone", "tram", "cup.and.saucer", "film", "leaf",
    ]

    public static func color(at index: Int) -> String {
        colors[((index % colors.count) + colors.count) % colors.count]
    }

    public static func accountIcon(at index: Int) -> String {
        accountIcons[((index % accountIcons.count) + accountIcons.count) % accountIcons.count]
    }

    public static func categoryIcon(at index: Int) -> String {
        categoryIcons[((index % categoryIcons.count) + categoryIcons.count) % categoryIcons.count]
    }
}
