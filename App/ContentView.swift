import SwiftUI

struct ContentView: View {
    static let title = "ApexHRNS"

    let session: AppSession

    var body: some View { RootView(session: session) }
}
