import SwiftUI

@main
struct ApexHRNSApp: App {
    @State private var session = AppSession.launch()

    var body: some Scene {
        WindowGroup { ContentView(session: session) }
    }
}
