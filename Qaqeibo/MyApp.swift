import SwiftUI

@main
struct MyApp: App {
    @State private var ledger = LedgerStore()

    var body: some Scene {
        Window("Qaqeibo", id: "ledger") {
            ContentView(ledger: ledger)
                .frame(minWidth: 660, minHeight: 450)
        }
        .defaultSize(width: 820, height: 560)
    }
}
