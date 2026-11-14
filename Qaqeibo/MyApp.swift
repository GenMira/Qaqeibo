import SwiftUI

@main
struct MyApp: App {
    @State private var ledger = LedgerStore()

    var body: some Scene {
        Window("Qaqeibo", id: "ledger") {
            ContentView(ledger: ledger)
                .frame(minWidth: 560, minHeight: 470)
                .preferredColorScheme(.light)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1060, height: 700)
    }
}
