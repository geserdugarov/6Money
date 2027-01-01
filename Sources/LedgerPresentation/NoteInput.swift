import Foundation

/// Reads what the keyboard hands the note field.
///
/// The field grows to a second line, and a field that does so takes the Return key as a line
/// break in its text. The entry form uses that key to finish the note instead. A note can
/// also hold line breaks of its own: an imported one keeps them, and so does pasted text.
///
/// The keyboard hands the field's control each key as text to insert, before the note
/// changes. That is where the key is told from a paste, which is put in another way and is
/// never asked about here. The text itself cannot tell them apart: a clipboard can hold one
/// line break and nothing else, and the note before and after looks the same for the key
/// with an autocorrected word before it as for a pasted line.
public enum NoteInput {
    /// True when `text`, which the keyboard hands over to insert, is the Return key: one line
    /// break and nothing else. The key ends the editing and adds nothing to the note.
    ///
    /// Autocorrection settles the word before the cursor on its own, ahead of the key. Text
    /// of more than the one break is content, whatever it holds, and stays in the note.
    public static func isReturnKey(_ text: String) -> Bool {
        text == "\n"
    }
}
