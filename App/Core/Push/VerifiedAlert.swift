import CryptoKit
import Foundation

/// An alert whose buttons and contents this phone's own extension wrote, after it opened the sealed part.
/// iOS shows an alert also when the extension did not run, and then a sender chose everything in it.
/// Ask for one of these before acting on any alert. Nil means: open the app and do nothing else.
struct VerifiedAlert: Equatable, Sendable {
    /// Nil when the alert has no buttons.
    let category: AlertText.Category?
    private let info: [String: JSONValue]

    /// Both as iOS hands them over with the alert.
    init?(userInfo: [AnyHashable: Any], categoryIdentifier: String, vault: any NotifyVault = SharedKeychainVault()) {
        guard let key = (try? vault.load())?.proofKey, let proof = (userInfo[Self.proof] as? String).flatMap({ Data(base64URL: $0) }),
              let info = Self.read(userInfo) else { return nil }
        let category = AlertText.Category(rawValue: categoryIdentifier)
        guard category != nil || categoryIdentifier.isEmpty,
              HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Self.signed(info, category), using: SymmetricKey(data: key)) else { return nil }
        self.category = category
        self.info = info
    }

    var approvalID: String? { info["approvalId"]?.string }
    var questionID: String? { info["questionId"]?.string }
    var chatID: String? { info["chatId"]?.string }
    var digest: String? { info["digest"]?.string }
    var title: String { info["title"]?.string ?? "The request" }
    var deadline: Date? { info["deadline"]?.double.map { Date(timeIntervalSince1970: $0) } }
    var shownInFull: Bool { info["shownInFull"]?.bool == true }
    /// Also when the PC did not say.
    var isHighRisk: Bool { info["highRisk"]?.bool != false }
    /// It wants to use an app on the PC. Also when the PC did not say.
    var involvesApp: Bool { info["app"]?.bool != false }

    /// A yes reaches past this one call. Also when the PC did not say.
    var isLasting: Bool { info["lasting"]?.bool != false }

    /// The alert carries a warning. Also when the PC did not say that there is none.
    var hasWarning: Bool { info["warned"]?.bool != false }

    /// Whether an Allow on this alert may be sent.
    var canAllow: Bool {
        category == .full && approvalID != nil && digest != nil && shownInFull && !isHighRisk && !involvesApp && !isLasting && !hasWarning
            && (deadline != nil || !AlertText.allowNeedsDeadline)
    }

    /// For an alert the app shows in its place, such as "Not sent". It can never carry an Allow.
    func userInfo(for category: AlertText.Category?, vault: any NotifyVault = SharedKeychainVault()) -> [String: Any] {
        guard category != .full, let key = (try? vault.load())?.proofKey else { return [:] }
        return Self.userInfo(info, category, key: key)
    }
}

extension VerifiedAlert {
    private static let proof = "proof"
    private static let texts = ["approvalId", "questionId", "chatId", "digest", "title"]
    private static let flags = ["shownInFull", "highRisk", "app", "lasting", "warned", "closed"]

    static func userInfo(_ info: [String: JSONValue], _ category: AlertText.Category?, key: Data) -> [String: Any] {
        var result = info.compactMapValues { value -> Any? in
            switch value {
            case .string(let text): text
            case .bool(let flag): flag
            default: value.double
            }
        }
        result[proof] = Data(HMAC<SHA256>.authenticationCode(for: signed(info, category), using: SymmetricKey(data: key))).base64URL
        return result
    }

    private static func signed(_ info: [String: JSONValue], _ category: AlertText.Category?) -> Data {
        JSONValue.array(["apex/alert/v1", category.map { JSONValue.string($0.rawValue) } ?? .null, .object(info)]).data
    }

    /// Exactly what `userInfo` wrote. Nil when a value is of another kind.
    private static func read(_ userInfo: [AnyHashable: Any]) -> [String: JSONValue]? {
        var info: [String: JSONValue] = [:]
        for name in texts {
            guard let value = userInfo[name] else { continue }
            guard let text = value as? String else { return nil }
            info[name] = .string(text)
        }
        for name in flags {
            guard let value = userInfo[name] else { continue }
            guard let flag = value as? Bool else { return nil }
            info[name] = .bool(flag)
        }
        if let value = userInfo["deadline"] {
            guard let seconds = value as? Double, seconds.isFinite else { return nil }
            info["deadline"] = .double(seconds)
        }
        return info
    }
}
