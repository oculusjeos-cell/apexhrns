import SwiftUI

@main
struct ApexHRNSApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var session = AppSession.launch()

    var body: some Scene {
        WindowGroup { ContentView(session: session) }
    }
}
