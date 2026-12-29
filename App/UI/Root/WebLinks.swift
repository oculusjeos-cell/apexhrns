import SwiftUI

/// Links in what a model wrote. Only web addresses open, and only after the real address was shown.
struct WebLinks: ViewModifier {
    @State private var address: URL?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                if url.isWeb { address = url }
                return .handled
            })
            .alert(
                "Open \(address?.host(percentEncoded: true) ?? "")?",
                isPresented: Binding { address != nil } set: { if !$0 { address = nil } },
                presenting: address
            ) { url in
                Button("Cancel", role: .cancel) {}
                Button("Open") { UIApplication.shared.open(url) }
            } message: { url in
                Text(verbatim: url.absoluteString)
            }
    }
}
