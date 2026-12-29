import SwiftUI

struct ContentView: View {
    static let title = "ApexHRNS"

    var body: some View {
        NavigationStack {
            Text("Hello")
                .navigationTitle(Self.title)
        }
    }
}

#Preview { ContentView() }
