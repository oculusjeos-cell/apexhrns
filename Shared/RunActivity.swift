import ActivityKit

struct RunActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var state: String
        var count: Int
    }
}
