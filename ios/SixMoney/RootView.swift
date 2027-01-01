import LedgerCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            AccountsView()
                .tabItem { Label("Accounts", systemImage: "wallet.bifold") }
                .tag(AppTab.accounts)
            CategoriesView()
                .tabItem { Label("Categories", systemImage: "chart.pie") }
                .tag(AppTab.categories)
            TransactionsView()
                .tabItem { Label("Transactions", systemImage: "list.bullet.rectangle.portrait") }
                .tag(AppTab.transactions)
            OverviewView()
                .tabItem { Label("Overview", systemImage: "chart.bar.xaxis") }
                .tag(AppTab.overview)
        }
        // Everything a tab holds belongs to one ledger: search text and focus, selections, and
        // the editors it presents with their drafts and IDs. A new ledger gets new tabs, which
        // closes those editors. The sheets below are closed by the model.
        .id(model.snapshot.ledgerID)
        .tint(Theme.ink)
        .showsLedgerWait(inset: 64)
        .sheet(item: $model.entryRequest) { request in
            EntrySheet(request: request)
        }
        .sheet(isPresented: $model.showsSettings) {
            SettingsView()
        }
        .sheet(item: $model.launchImport) { request in
            ImportView(initialFile: request.url)
        }
        .sheet(isPresented: $model.showsPeriodSheet) {
            PeriodSheet()
                .presentationDetents([.fraction(0.7), .large])
        }
        .alert(
            "That did not work",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// A tab's frame: header on the chrome color, content on the page background.
struct Screen<Header: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(maxWidth: .infinity)
                .background(Theme.chrome)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
        }
        .background(Theme.chrome.ignoresSafeArea(edges: .top))
    }
}
