import SwiftUI

@main
struct plyApp: App {
    @State private var library = ScanLibrary()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(library)
        }
    }
}
