import Foundation
import Testing
@testable import LedgerPresentation

@Suite struct NoteInputTests {
    private func edit(_ old: String, _ new: String) -> NoteInput.Edit {
        NoteInput.edit(from: old, to: new)
    }

    /// An imported note can hold a line break. Every edit of such a note used to count as
    /// the Return key: the break was replaced, the keyboard went away after one character,
    /// and the rest of what was typed never reached the note.
    @Test func typingIntoAMultilineNoteKeepsItsLineBreaks() {
        let note = "first\nsecond"
        var text = note
        for character in "ABCD" {
            let typed = text + String(character)
            let result = edit(text, typed)
            #expect(!result.isSubmitted)
            #expect(result.text == typed)
            text = result.text
        }
        #expect(text == "first\nsecondABCD")

        // Typing, erasing and replacing anywhere leave the break alone.
        #expect(edit(note, "Afirst\nsecond") == .init(text: "Afirst\nsecond", isSubmitted: false))
        #expect(edit(note, "first\nsecon") == .init(text: "first\nsecon", isSubmitted: false))
        #expect(edit(note, "firstsecond") == .init(text: "firstsecond", isSubmitted: false))
        #expect(edit(note, "first\nthird") == .init(text: "first\nthird", isSubmitted: false))
        #expect(edit(note, note) == .init(text: note, isSubmitted: false))
        // A line feed inside a CRLF pair is content too.
        #expect(edit("first\r\nsecond", "first\r\nsecond!") == .init(text: "first\r\nsecond!", isSubmitted: false))
    }

    @Test func returnKeyEndsTheNoteWithoutALineBreak() {
        #expect(edit("", "\n") == .init(text: "", isSubmitted: true))
        #expect(edit("Paperback", "Paperback\n") == .init(text: "Paperback", isSubmitted: true))
        // With the cursor inside the text.
        #expect(edit("Paperback", "Paper\nback") == .init(text: "Paperback", isSubmitted: true))
        // In a note with breaks of its own, only the typed one goes.
        #expect(edit("first\nsecond", "first\nsecond\n") == .init(text: "first\nsecond", isSubmitted: true))
        #expect(edit("first\nsecond", "first\n\nsecond") == .init(text: "first\nsecond", isSubmitted: true))
        #expect(edit("first\nsecond", "\nfirst\nsecond") == .init(text: "first\nsecond", isSubmitted: true))
        #expect(edit("a\n\nb", "a\n\n\nb") == .init(text: "a\n\nb", isSubmitted: true))
        #expect(edit("first\r", "first\r\n") == .init(text: "first\r", isSubmitted: true))
        // Autocorrection can settle the last word in the same step.
        #expect(edit("teh", "the\n") == .init(text: "the", isSubmitted: true))
        #expect(edit("first\nteh", "first\nthe\n") == .init(text: "first\nthe", isSubmitted: true))
    }

    @Test func pastedLinesStayInTheNote() {
        #expect(edit("", "one\ntwo") == .init(text: "one\ntwo", isSubmitted: false))
        #expect(edit("list: ", "list: one\ntwo\nthree") == .init(text: "list: one\ntwo\nthree", isSubmitted: false))
        #expect(edit("", "one\ntwo\n") == .init(text: "one\ntwo\n", isSubmitted: false))
        // Replacing a selection that held a break is an edit of the content, not the key.
        #expect(edit("first\nsecond", "fir\nond") == .init(text: "fir\nond", isSubmitted: false))
        #expect(edit("first\nsecond", "first\n") == .init(text: "first\n", isSubmitted: false))
    }
}
