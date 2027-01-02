import LedgerPresentation
import SwiftUI
import UIKit

/// A one-line field for a number that is typed or pasted: a rate, a balance, an import rate.
///
/// SwiftUI's own field reports its text after each change. By then the system has put a
/// space where pasted text had a line break: `1` and `250` on two lines read `1 250`, which
/// is how a grouped 1250 is written, and that was saved as a rate. The text field under it
/// hands a paste to its paste delegate first, with the text as the clipboard holds it. So
/// this field is that control, and what is pasted is read there, break and all.
struct NumberField: UIViewRepresentable {
    var placeholder: String
    @Binding var text: String
    /// What VoiceOver calls the field. The placeholder is gone once the field holds text.
    var label: String
    var keyboard: UIKeyboardType = .decimalPad
    var alignsTrailing = false
    /// The name a check finds the field by.
    var identifier: String?
    /// True while the field has the keyboard, and set to give or take it. Nil leaves the
    /// keyboard to the user.
    var focus: Binding<Bool>?
    /// Called with what to say when pasted text was refused.
    var refused: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> NumberTextField {
        let field = NumberTextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.keyboardType = keyboard
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.pasteDelegate = context.coordinator
        // Text dragged into the field would be another way in for two lines, so it takes
        // no drop.
        field.textDropDelegate = context.coordinator
        field.accessibilityIdentifier = identifier
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: NumberTextField, context: Context) {
        context.coordinator.parent = self
        field.placeholder = placeholder
        field.accessibilityLabel = label
        // The screens limit how far their text scales. The field takes its size from there.
        let size = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.environment.dynamicTypeSize))
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: size)
        if field.font != font {
            field.font = font
        }
        let trailing: NSTextAlignment = context.environment.layoutDirection == .rightToLeft ? .left : .right
        field.textAlignment = alignsTrailing ? trailing : .natural
        field.isEnabled = context.environment.isEnabled
        field.textColor = field.isEnabled ? .label : .tertiaryLabel
        if field.text != text {
            field.text = text
        }
        if let focus {
            field.wantsKeyboard = focus.wrappedValue
            if !focus.wrappedValue, field.isFirstResponder {
                field.resignFirstResponder()
            }
        }
    }

    /// As wide as offered and as tall as one line of its text.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NumberTextField, context: Context) -> CGSize? {
        let fitted = uiView.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: proposal.width ?? fitted.width, height: fitted.height)
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate, UITextDropDelegate, UITextPasteDelegate {
        var parent: NumberField

        init(_ parent: NumberField) {
            self.parent = parent
        }

        /// Asked before a change that is not a paste, such as a key. A paste is not checked
        /// here: with this check alone on the iOS 27.3 Simulator, a pasted `1` and `250` on
        /// two lines still went in as `1 250`. Text that something else inserts, as another
        /// keyboard may, is held to the same rule.
        func textField(
            _ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String
        ) -> Bool {
            switch NumberInput.insertion(of: string) {
            case .insert(let taken) where taken == string:
                return true
            case .insert(let line):
                // One line that was copied with its break. The line goes in and the break
                // does not.
                if let start = field.position(from: field.beginningOfDocument, offset: range.location),
                   let end = field.position(from: start, offset: range.length),
                   let replaced = field.textRange(from: start, to: end) {
                    field.replace(replaced, withText: line)
                    changed(field)
                }
                return false
            case .refuse:
                parent.refused(NumberInput.refusal)
                return false
            }
        }

        /// Asked to put pasted text in, with the text as the clipboard holds it: `1\n250`
        /// arrives with its break. The field leaves the change to this method, so the text
        /// that is taken is put in here and reported as a change.
        func textPasteConfigurationSupporting(
            _ textPasteConfigurationSupporting: UITextPasteConfigurationSupporting,
            performPasteOf attributedString: NSAttributedString, to textRange: UITextRange
        ) -> UITextRange {
            guard let field = textPasteConfigurationSupporting as? UITextField else { return textRange }
            switch NumberInput.insertion(of: attributedString.string) {
            case .insert(let text):
                field.replace(textRange, withText: text)
                changed(field)
                return field.selectedTextRange ?? textRange
            case .refuse:
                parent.refused(NumberInput.refusal)
                return field.textRange(from: textRange.start, to: textRange.start) ?? textRange
            }
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable, proposalForDrop drop: UITextDropRequest
        ) -> UITextDropProposal {
            UITextDropProposal(operation: .cancel)
        }

        @objc func changed(_ field: UITextField) {
            let text = field.text ?? ""
            if parent.text != text {
                parent.text = text
            }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return false
        }

        func textFieldDidBeginEditing(_ field: UITextField) {
            setFocus(true)
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            setFocus(false)
        }

        private func setFocus(_ focused: Bool) {
            if let focus = parent.focus, focus.wrappedValue != focused {
                focus.wrappedValue = focused
            }
        }
    }
}

/// The text field of a `NumberField`, which takes the keyboard when its screen asks for it.
///
/// A screen asks as it appears, before the field is in a window, and a field outside a
/// window cannot take the keyboard. The request is kept and met once the field is shown.
final class NumberTextField: UITextField {
    var wantsKeyboard = false {
        didSet {
            if wantsKeyboard, !oldValue {
                takeKeyboard()
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeKeyboard()
    }

    private func takeKeyboard() {
        guard wantsKeyboard, window != nil, !isFirstResponder else { return }
        // After the update that asked for it: taking the keyboard reports back to the screen.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsKeyboard, self.window != nil, !self.isFirstResponder else { return }
            self.becomeFirstResponder()
        }
    }
}
