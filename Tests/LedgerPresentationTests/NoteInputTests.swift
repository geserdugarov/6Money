import Foundation
import Testing
@testable import LedgerPresentation

/// The keyboard hands the note field's control each key as text to insert, before the note
/// changes. Pasted text is put in another way and is not asked about here: the Simulator
/// checks cover a pasted line and a pasted break on its own.
@Suite struct NoteInputTests {
    @Test func returnKeyEndsTheNote() {
        #expect(NoteInput.isReturnKey("\n"))
    }

    /// Only one line break on its own is the key. A break among other characters is content,
    /// should the keyboard ever hand over more than one key at a time.
    @Test func textWithABreakInItStaysInTheNote() {
        for inserted in ["first\n", "one\ntwo", "one\ntwo\n", "\n\n", "\nsecond", " \n"] {
            #expect(!NoteInput.isReturnKey(inserted), "\(inserted.debugDescription) is content")
        }
    }

    @Test func typingAndErasingAreNotTheKey() {
        // Erasing puts in nothing. A line feed inside a CRLF pair is content too.
        for typed in ["a", "the", "", " ", "\r\n", "\r", "\u{2028}"] {
            #expect(!NoteInput.isReturnKey(typed), "\(typed.debugDescription) is content")
        }
    }
}
