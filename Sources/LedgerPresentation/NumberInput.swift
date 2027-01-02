import Foundation

/// Reads text on its way into a one-line number field: a rate, a balance, an import rate.
///
/// A field of one line has no place for a line break, and the system's own puts a space
/// where pasted text has one. The field's text is read after that. `1` and `250` on two
/// lines arrived as `1 250`, which is how a grouped 1250 is written, and Save stored a rate
/// of 1250: once the break is a space, two numbers cannot be told from one. So the text is
/// looked at here as it is handed over, before the field takes it.
public enum NumberInput {
    public enum Insertion: Sendable, Equatable {
        /// The field takes this text.
        case insert(String)
        /// The field takes nothing, and the screen says why: the text is more than one line,
        /// or the clipboard holds more than one text.
        case refuse
    }

    /// What the screen says when pasted text was refused.
    public static let refusal = "The text on the clipboard is more than one line or more than one item, so it is not one number. Nothing was pasted."

    /// What the field does with `text`, which a key or the Paste command hands it.
    ///
    /// Text without a line break goes in as it is. Whether it reads as a number is settled
    /// when the field is saved. One line copied together with its break, as a spreadsheet
    /// cell is, goes in without the break and the space around it. Text with content on
    /// more than one line is refused whole: putting in its first line would save a number
    /// out of a clipboard that holds two.
    public static func insertion(of text: String) -> Insertion {
        guard text.contains(where: \.isNewline) else { return .insert(text) }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.contains(where: \.isNewline) ? .refuse : .insert(line)
    }

    /// What the field does with a paste, given the text of each item on the clipboard.
    ///
    /// A clipboard can hold several items, and the system hands a field their texts joined
    /// into one. `1` and `250` as two items arrived as `1 250` and were saved as a rate of
    /// 1250, like the two lines before them. Where one item ends and the next begins is
    /// known only here, before they are joined. Two items with something in them are two
    /// texts and are refused whole. An item of nothing but space and line breaks is nothing
    /// to paste, so one number beside such an item goes in like one number alone.
    public static func insertion(of items: [String]) -> Insertion {
        guard items.count > 1 else { return insertion(of: items.first ?? "") }
        let filled = items.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return filled.count > 1 ? .refuse : insertion(of: filled.first ?? "")
    }
}
