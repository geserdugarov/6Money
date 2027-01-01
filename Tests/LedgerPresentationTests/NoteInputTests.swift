import Foundation
import Testing
@testable import LedgerPresentation

/// The note field's control reports the text each edit puts in, before the edit happens.
@Suite struct NoteInputTests {
    @Test func returnKeyEndsTheNote() {
        #expect(NoteInput.isReturnKey("\n"))
    }

    /// `first` and a line break, pasted before a note of `second`, used to come out as
    /// `firstsecond` with the keyboard gone. Seen as the text before and after, the paste
    /// looked like the Return key with an autocorrected word before it.
    @Test func pastedLinesStayInTheNote() {
        for pasted in ["first\n", "one\ntwo", "one\ntwo\n", "\n\n", "\nsecond", " \n"] {
            #expect(!NoteInput.isReturnKey(pasted), "\(pasted.debugDescription) is content")
        }
    }

    /// One break and nothing else is what the key puts in. The control knows when it came
    /// from its Paste command instead.
    @Test func pastedBreakOnItsOwnIsContentToo() {
        #expect(!NoteInput.isReturnKey("\n", pasted: true))
        #expect(NoteInput.isReturnKey("\n", pasted: false))
        #expect(!NoteInput.isReturnKey("first\n", pasted: true))
    }

    @Test func typingAndErasingAreNotTheKey() {
        // Erasing puts in nothing. A line feed inside a CRLF pair is content too.
        for typed in ["a", "the", "", " ", "\r\n", "\r", "\u{2028}"] {
            #expect(!NoteInput.isReturnKey(typed), "\(typed.debugDescription) is content")
        }
    }
}
