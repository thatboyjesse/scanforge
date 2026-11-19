import SwiftUI

@main
struct ScanForgeCaptureApp: App {
    @State private var store = CaptureStore()

    var body: some Scene {
        WindowGroup {
            CaptureListView()
                .environment(store)
        }
    }
}
