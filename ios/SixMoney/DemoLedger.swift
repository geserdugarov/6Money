import Foundation
import LedgerCore
import LedgerStore

/// A fictional ledger for screenshots and manual checks. Launch with `-demo` to use it.
/// Nothing here comes from a real person's accounts.
enum DemoLedger {
    static func fill(_ store: LedgerStore, today: LedgerDay) throws {
        func account(_ name: String, _ currency: String, _ icon: String, _ color: String) throws -> UUID {
            try store.apply(.createAccount(AccountDraft(name: name, currency: currency, icon: icon, color: color)))!
        }
        func category(_ kind: CategoryKind, _ name: String, _ icon: String, _ color: String, parent: UUID? = nil) throws -> UUID {
            try store.apply(.createCategory(
                CategoryDraft(kind: kind, parentID: parent, name: name, icon: icon, color: color)
            ))!
        }
        func amount(_ text: String) -> Amount {
            Amount(text: text)!
        }

        let card = try account("Everyday card", "USD", "creditcard", "indigo")
        let cash = try account("Cash", "USD", "banknote", "green")
        let savings = try account("Savings", "USD", "building.columns", "amber")
        let trip = try account("Trip fund", "EUR", "globe", "teal")

        let groceries = try category(.expense, "Groceries", "cart", "sky")
        let eatingOut = try category(.expense, "Eating out", "fork.knife", "navy")
        let transport = try category(.expense, "Transport", "tram", "amber")
        let home = try category(.expense, "Home", "house", "orange")
        let health = try category(.expense, "Health", "cross.case", "green")
        let leisure = try category(.expense, "Leisure", "film", "pink")
        let clothes = try category(.expense, "Clothes", "tshirt", "purple")
        let gifts = try category(.expense, "Gifts", "gift", "red")
        let phone = try category(.expense, "Phone", "phone", "slate")
        let coffee = try category(.expense, "Coffee", "cup.and.saucer", "navy", parent: eatingOut)
        let salary = try category(.income, "Salary", "banknote", "mint")
        let sideWork = try category(.income, "Side work", "briefcase", "teal")

        try store.apply(.setRate(currency: "EUR", day: today.adding(days: -70), value: amount("1.1")))

        func entry(_ daysAgo: Int, _ kind: EntryKind, _ account: UUID, _ category: UUID, _ value: String, _ note: String = "") throws {
            try store.apply(.recordEntry(EntryDraft(
                kind: kind, day: today.adding(days: -daysAgo), accountID: account, amount: amount(value),
                categoryID: category, note: note
            )))
        }
        func transfer(_ daysAgo: Int, _ from: UUID, _ to: UUID, _ value: String, received: String? = nil, _ note: String = "") throws {
            try store.apply(.recordEntry(EntryDraft(
                kind: .transfer, day: today.adding(days: -daysAgo), accountID: from, amount: amount(value),
                counterAccountID: to, counterAmount: received.map(amount), note: note
            )))
        }

        try entry(62, .income, card, salary, "3200")
        try transfer(61, card, savings, "900")
        try transfer(60, card, cash, "200")
        try entry(58, .expense, card, home, "1150", "Rent")
        try entry(55, .expense, card, groceries, "84.30")
        try entry(51, .expense, cash, eatingOut, "32")
        try entry(47, .expense, card, phone, "25")
        try entry(44, .expense, card, clothes, "119.90", "Winter jacket")
        try entry(40, .expense, card, groceries, "67.15")
        try entry(36, .expense, card, transport, "48", "Monthly pass")

        try entry(32, .income, card, salary, "3200")
        try transfer(31, card, savings, "700")
        try transfer(30, card, trip, "330", received: "300", "For the spring trip")
        try entry(29, .expense, card, home, "1150", "Rent")
        try entry(27, .expense, card, groceries, "92.40")
        try entry(24, .expense, cash, coffee, "4.50")
        try entry(22, .expense, card, health, "60", "Dentist")
        try entry(20, .income, card, sideWork, "450", "Logo sketches")
        try entry(18, .expense, card, leisure, "28", "Cinema")
        try entry(16, .expense, card, groceries, "58.75")
        try entry(13, .expense, trip, transport, "89", "Train tickets")
        try entry(11, .expense, card, gifts, "75", "Birthday present")
        try entry(9, .expense, card, phone, "25")
        try entry(7, .expense, cash, eatingOut, "41.20", "Dinner with friends")
        try entry(5, .expense, card, groceries, "73.10")
        try entry(3, .expense, card, transport, "48", "Monthly pass")
        try entry(2, .expense, cash, coffee, "3.80")
        try entry(1, .expense, card, leisure, "19.99", "Board game")
        try entry(1, .expense, card, groceries, "36.45")
        try entry(0, .expense, card, eatingOut, "14.50", "Lunch")
        try entry(0, .expense, cash, coffee, "4.20")
    }
}
