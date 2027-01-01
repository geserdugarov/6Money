import LedgerPresentation
import SwiftUI
import UIKit

/// The entry form's note: one line that grows to a second, where Return ends the note.
///
/// A SwiftUI field that grows takes Return as a line break and reports only the text after
/// each edit. There the key cannot be told from pasted text that ends in a break. A text view
/// asks before each edit and names the text it puts in, so a pasted line keeps its break.
struct NoteField: UIViewRepresentable {
    @Binding var text: String
    /// True while the note is being edited. Setting it to false ends the editing.
    @Binding var isEditing: Bool

    private static let lineLimit: CGFloat = 2

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> NoteTextView {
        let view = NoteTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .done
        view.accessibilityIdentifier = "entry-note"
        view.accessibilityLabel = "Note"
        return view
    }

    func updateUIView(_ view: NoteTextView, context: Context) {
        context.coordinator.parent = self
        // The sheet limits how far its text scales. The text view takes its size from there.
        let size = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.environment.dynamicTypeSize))
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: size)
        if view.font != font {
            view.font = font
        }
        if view.text != text {
            view.text = text
        }
        if !isEditing, view.isFirstResponder {
            view.resignFirstResponder()
        }
    }

    /// As wide as offered and as tall as its text, from one line up to the limit. A longer
    /// note scrolls inside that.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NoteTextView, context: Context) -> CGSize? {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 0)).width
        let line = uiView.font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(min(max(fitted, line), line * NoteField.lineLimit)))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NoteField

        init(_ parent: NoteField) {
            self.parent = parent
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            let pasted = (textView as? NoteTextView)?.isPasting ?? false
            guard NoteInput.isReturnKey(text, pasted: pasted) else { return true }
            textView.resignFirstResponder()
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            // The height follows the text between one line and two.
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.isEditing = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.isEditing = false
        }
    }
}

/// A text view that says when an edit comes from its Paste command. Pasted text that is one
/// line break and nothing else reads like the Return key otherwise.
final class NoteTextView: UITextView {
    private(set) var isPasting = false

    override func paste(_ sender: Any?) {
        isPasting = true
        defer { isPasting = false }
        super.paste(sender)
    }
}
