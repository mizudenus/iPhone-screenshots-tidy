import SwiftUI

@main
struct ScreenshotVaultApp: App {
    @StateObject private var model = AppModel()

    init() {
        // C-EXPORT-3: clear any export temp file left by an interrupted share
        // on the previous run.
        CardExportFile.removeStaleFiles()
        ContentExportFile.removeStaleFiles()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
    }
}
