import Foundation
import LedgerCore
import Testing
@testable import LedgerPresentation

/// A number field asks about each change with the text as it is handed over. The Simulator
/// check covers that the pasted text reaches it with its line break.
@Suite struct NumberInputTests {
    /// `1` and `250` on two lines were pasted into the rate field. The field put a space
    /// where the break was, `1 250` read as a grouped 1250, and that rate was saved.
    @Test func textOnTwoLinesIsRefused() {
        let pasted = [
            "1\n250", "1,25\n9", "3\r\n000", "1\r250", "1\u{2028}250", "1\u{2029}250", "1\u{0085}250",
            "1\n\n250", " 1 \n 250 ", "1\n250\n", "\n1\n250", "total\n12",
        ]
        for text in pasted {
            #expect(NumberInput.insertion(of: text) == .refuse, "\(text.debugDescription)")
        }
        // What the field would have made of the first one is a number, which is why the
        // text is read before the field takes it.
        #expect(Amount(typed: "1 250")?.text == "1250")
        #expect(Amount(typed: "1\n250") == nil)
    }

    /// A spreadsheet cell or a line of a note is copied with the break that ends it.
    @Test func oneLineGoesInWithoutItsBreak() {
        #expect(NumberInput.insertion(of: "1250,5\n") == .insert("1250,5"))
        #expect(NumberInput.insertion(of: "1 250\r\n") == .insert("1 250"))
        #expect(NumberInput.insertion(of: "\n 1,25 \n\n") == .insert("1,25"))
        // A break and nothing else puts nothing in.
        #expect(NumberInput.insertion(of: "\n") == .insert(""))
        #expect(NumberInput.insertion(of: " \r\n ") == .insert(""))
    }

    /// Keys, erasing, and a paste of one line are passed through as they are. Whether the
    /// field then holds a number is for Save to say.
    @Test func textWithoutABreakIsLeftAlone() {
        for text in ["1", ",", "", " ", "1 250,5", "2\u{00A0}507\u{00A0}318,60", "1\t250", "abc", " 12 "] {
            #expect(NumberInput.insertion(of: text) == .insert(text), "\(text.debugDescription)")
        }
    }
}
