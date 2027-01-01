import SwiftUI
import UIKit

/// Holds a sheet as it is while the ledger file is at work, and says so when that lasts.
///
/// A command is sent from the main actor and answered off it, so the screen stays live in
/// between. That is some milliseconds as a rule, and some seconds while another connection
/// holds the file. A form that is being saved takes no taps in that time: what it shows is
/// what was sent. It cannot be swiped away either, and so closes only once its command is
/// answered.
///
/// The keyboard is not reached by any of that, so it is put away for the length of the
/// work. With it up, a 2 was sent as the balance, a 3 was typed behind it, and the sheet
/// closed on 23 with 2 saved. A form that stays open after a refusal takes the keyboard
/// back itself.
private struct LedgerHold: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!model.isWorking)
            .interactiveDismissDisabled(model.isWorking)
            .modifier(LedgerWaitNotice(inset: 12))
            .onChange(of: model.isWorking) { _, working in
                if working {
                    // Whichever field has the keyboard gives it up.
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
                    )
                }
            }
    }
}

/// The notice at the foot of a screen whose command is waiting for the ledger file.
///
/// Every sheet and the tabs under them carry one. A sheet is attached to the bottom of the
/// screen, so it covers the notice of whatever it was opened over, and only the one in
/// front is seen.
private struct LedgerWaitNotice: ViewModifier {
    @Environment(AppModel.self) private var model
    /// Room under the notice: the tab bar, for the tabs.
    var inset: CGFloat

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if model.isWaiting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Waiting for the ledger file")
                        .font(.subheadline)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                .padding(.bottom, inset)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Waiting for the ledger file")
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// For the root of a sheet that sends commands: see `LedgerHold`.
    func waitsForLedger() -> some View {
        modifier(LedgerHold())
    }

    /// For a screen that stays in use while a command is under way, such as the tabs, or
    /// that holds its own input, as the import does: it shows the notice and nothing more.
    /// A command from such a screen goes through `AppModel.start`, which takes one at a time.
    func showsLedgerWait(inset: CGFloat = 12) -> some View {
        modifier(LedgerWaitNotice(inset: inset))
    }
}
