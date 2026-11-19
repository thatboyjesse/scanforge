import SwiftUI

@main
struct ScanForgeCaptureApp: App {
    @State private var store = CaptureStore()

    init() {
        Diagnostics.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            CaptureListView()
                .environment(store)
        }
    }
}
