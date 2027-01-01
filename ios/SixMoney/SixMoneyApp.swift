import Combine
import SwiftUI
import UIKit

@main
struct SixMoneyApp: App {
    /// Nil while the ledger file is being opened, which happens off the main actor.
    @State private var launch: Result<AppModel, LaunchFailure>?
    @Environment(\.scenePhase) private var scenePhase

    /// The ledger day can change while the app stays in front: at midnight, and when the clock
    /// or the time zone is set. The calendar's notice may arrive off the main thread.
    private static let dayChanges = NotificationCenter.default
        .publisher(for: UIApplication.significantTimeChangeNotification)
        .merge(with: NotificationCenter.default.publisher(for: .NSCalendarDayChanged))
        .receive(on: DispatchQueue.main)

    var body: some Scene {
        WindowGroup {
            switch launch {
            case nil:
                Theme.background
                    .ignoresSafeArea()
                    .task {
                        launch = await AppModel.launch()
                    }
            case .success(let model):
                RootView()
                    .environment(model)
                    .denseLayoutTextLimit()
                    .preferredColorScheme(model.forcedColorScheme)
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active {
                            model.refreshToday()
                        }
                    }
                    // New entries and rates then start on the new day. A form that is already
                    // open keeps the day it shows.
                    .onReceive(SixMoneyApp.dayChanges) { _ in
                        model.refreshToday()
                    }
            case .failure(let failure):
                ContentUnavailableView(
                    "The ledger could not be opened",
                    systemImage: "exclamationmark.triangle",
                    description: Text(failure.message)
                )
            }
        }
    }
}
