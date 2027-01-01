import LedgerPresentation
import SwiftUI
import UIKit

/// The entry form's note: one line that grows to a second, where Return ends the note.
///
/// A SwiftUI field that grows takes Return as a line break and reports only the text after
/// each edit. There the key cannot be told from pasted text that ends in a break. A text view
/// is handed each key by the keyboard as text to insert, before anything changes, and pasted
/// text reaches it another way. So the key is known by how it arrives, and a pasted break
/// stays in the note, also when it is all that was pasted.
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

/// A text view whose Return key ends the editing.
///
/// The keyboard hands every key to the view as text to insert, and Return as one line break.
/// Pasted text is put in by the Paste command instead and does not pass through here.
///
/// The view once asked its delegate about each edit and took a replacement of one line break
/// for the key, unless its Paste command was running at that moment. The system can finish
/// a paste after that command has returned. A clipboard that held one line break then read
/// like the key: the keyboard closed and nothing was pasted.
final class NoteTextView: UITextView {
    override func insertText(_ text: String) {
        guard NoteInput.isReturnKey(text) else {
            super.insertText(text)
            return
        }
        resignFirstResponder()
    }
}
