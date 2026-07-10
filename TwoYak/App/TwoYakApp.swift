import SwiftUI

@main
struct TwoYakApp: App {
    @StateObject private var model = TranslationViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 720, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
    }
}
