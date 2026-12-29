import Foundation
import Network

/// Says when the phone has a network again, or goes over to another one.
@MainActor
final class NetworkWatch {
    private let monitor = NWPathMonitor()
    private var way = NetworkWay()

    init(changed: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let name = path.status == .satisfied ? path.availableInterfaces.first?.name ?? "" : nil
            MainActor.assumeIsolated {
                if self?.way.isNew(name) == true { changed() }
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }
}

/// The way out of the phone, nil without one.
struct NetworkWay {
    private var current: String?
    private var isKnown = false

    /// The first one is no news, and losing one is nothing to act on.
    mutating func isNew(_ way: String?) -> Bool {
        defer {
            current = way
            isKnown = true
        }
        return isKnown && way != nil && way != current
    }
}
