import SwiftUI

@main
struct WohnmobilScannerApp: App {
    @StateObject private var scanManager = ScanManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(scanManager)
        }
    }
}
