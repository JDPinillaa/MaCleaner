import SwiftUI

@main
struct MaCleanerApp: App {
    @State private var viewModel = CacheCleanerViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
        }
        .defaultSize(width: 1040, height: 680)
    }
}
