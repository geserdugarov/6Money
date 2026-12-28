import Foundation

/// Reads what the note field reports after each edit.
///
/// The field grows to a second line, and a field that does so takes the Return key as a line
/// break in its text. The entry form uses that key to finish the note instead. A note can
/// also hold line breaks of its own: an imported one keeps them, and so does pasted text.
/// Only the break the key has just typed is the key.
public enum NoteInput {
    public struct Edit: Sendable, Equatable {
        /// What the field should hold: the new text, without the line break of a Return.
        public var text: String
        /// True when the edit was the Return key, which ends the editing.
        public var isSubmitted: Bool
    }

    /// Compares the field's text before and after one edit.
    ///
    /// The Return key adds one line break where the cursor is, at the end of whatever else
    /// the edit replaced: autocorrection can settle the word before it in the same step.
    /// Every other line break is content and stays, also one that the changed text holds
    /// further in, as in pasted lines.
    public static func edit(from old: String, to new: String) -> Edit {
        let before = Array(old.unicodeScalars)
        let after = Array(new.unicodeScalars)
        var prefix = 0
        while prefix < before.count, prefix < after.count, before[prefix] == after[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < before.count - prefix, suffix < after.count - prefix,
              before[before.count - 1 - suffix] == after[after.count - 1 - suffix] {
            suffix += 1
        }
        let removed = before[prefix..<(before.count - suffix)]
        let added = after[prefix..<(after.count - suffix)]
        let lineBreak: Unicode.Scalar = "\n"
        guard added.last == lineBreak, added.dropLast().allSatisfy({ $0 != lineBreak }),
              removed.allSatisfy({ $0 != lineBreak }) else {
            return Edit(text: new, isSubmitted: false)
        }
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: after[..<(after.count - suffix - 1)])
        kept.append(contentsOf: after[(after.count - suffix)...])
        return Edit(text: String(kept), isSubmitted: true)
    }
}
