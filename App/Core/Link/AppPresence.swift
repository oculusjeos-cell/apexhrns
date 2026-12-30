import Foundation

/// The build of this app, the one number the PC shows for this phone.
enum AppBuild {
    static var current: String? { number(in: Bundle.main.infoDictionary) }

    /// Nil when the bundle names none.
    static func number(in info: [String: Any]?) -> String? {
        guard let number = info?["CFBundleVersion"] as? String, !number.isEmpty else { return nil }
        return number
    }
}

/// What `app.state` says. It only ever goes out sealed.
struct AppPresence {
    var isInFront: Bool
    var build: String?

    /// Without a build the field is left out: the PC then keeps the one it knows.
    var fields: [String: JSONValue] {
        var fields: [String: JSONValue] = ["active": .bool(isInFront)]
        if let build { fields["appBuild"] = .string(build) }
        return fields
    }
}
