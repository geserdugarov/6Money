import Foundation

/// Reads what the note field is about to take in.
///
/// The field grows to a second line, and a field that does so takes the Return key as a line
/// break in its text. The entry form uses that key to finish the note instead. A note can
/// also hold line breaks of its own: an imported one keeps them, and so does pasted text.
///
/// The field's control reports each edit before it happens, as the text the edit puts in.
/// That is where the key can be told from a paste. The note before and after cannot: the key
/// with an autocorrected word before it and a pasted line both add text that ends in a break.
public enum NoteInput {
    /// True when `replacement`, the text one edit puts in, is the Return key: one line break
    /// and nothing else. The key ends the editing and adds nothing to the note.
    ///
    /// Autocorrection settles the word before the cursor as an edit of its own, ahead of the
    /// key. Pasted text arrives whole, so a break it holds or ends in comes with other
    /// characters and stays in the note. Text that is one break and nothing else reads like
    /// the key, so the control passes `pasted` for an edit that comes from its Paste command.
    public static func isReturnKey(_ replacement: String, pasted: Bool = false) -> Bool {
        !pasted && replacement == "\n"
    }
}
