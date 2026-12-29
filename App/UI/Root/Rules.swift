import Foundation

// The gates between a tap, a link or a text and something the PC does. Kept free of views so they can be tested.

/// What to do with an `apexhrns:` link another app or a web page opened. It never links by itself.
enum IncomingLink: Equatable {
    /// Show what waits. Changes nothing.
    case showAsk
    /// Ask, then link this phone.
    case confirm(String)
    /// Another PC than the linked one: ask whether to leave it.
    case replace(String)
    case ignore

    /// `current` is the fingerprint of the PC this phone knows, if any.
    static func decide(_ url: URL, needsLink: Bool, linking: LinkingState, current: String?) -> IncomingLink {
        guard url.absoluteString.utf8.count <= 2_048, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "apexhrns", parts.host == nil, parts.fragment == nil else { return .ignore }
        if parts.path == "ask", parts.query == nil { return needsLink ? .ignore : .showAsk }
        guard parts.path == "link", let fingerprint = Self.fingerprint(parts.queryItems ?? []) else { return .ignore }
        switch linking {
        case .linking, .waitingForPC: return .ignore
        default: break
        }
        if let current, current != fingerprint { return .replace(url.absoluteString) }
        // Linked, and either to this very PC or to one we cannot compare: nothing to do.
        return needsLink ? .confirm(url.absoluteString) : .ignore
    }

    /// Nil unless the code has every part once.
    private static func fingerprint(_ items: [URLQueryItem]) -> String? {
        var values: [String: String] = [:]
        for item in items {
            guard let value = item.value, !value.isEmpty, values.updateValue(value, forKey: item.name) == nil else { return nil }
        }
        guard values["v"] == "1", values["r"].flatMap({ URL(string: $0) })?.scheme?.lowercased() == "https",
              values["b"] != nil, values["s"] != nil, values["e"].flatMap(Int64.init) != nil else { return nil }
        return values["f"]
    }
}

extension Approval {
    /// The bar shows a title, a folder, the effect and one input. It may allow only what that says whole.
    var canAllowOnCard: Bool {
        canAllow && risk == .low && deadline != nil && !hasChanged && app == nil && scopes.contains(.once)
            && singleInput?.isPlain == true && title.isPlain && effect.isPlain && effect.unicodeScalars.count <= 120
            && ![title, singleInput ?? "", effect].contains { $0.unicodeScalars.contains("%") }
    }

    /// Face ID or the passcode stands before a high risk Allow, a sensitive app and anything lasting. Never before a Deny.
    func needsUnlock(for decision: Decision) -> Bool {
        switch decision {
        case .deny, .allow(.never): false
        case .allow(.always): true
        case .allow(.once): risk == .high || app?.isSensitive == true
        }
    }
}

extension Permission {
    /// The model does not rank the modes, so only the one that changes nothing counts as stricter.
    static let strictest = "plan"

    func loosens(with mode: String) -> Bool { mode != self.mode && mode != Self.strictest }
}

extension URL {
    var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased()) && host()?.isEmpty == false }
}

extension String {
    /// Short, and nothing in it can hide, move or imitate anything else. Only such text may be allowed at a glance.
    var isPlain: Bool {
        unicodeScalars.count <= 500 && unicodeScalars.count(where: { $0 == "\n" }) < 10 && unicodeScalars.allSatisfy(\.isPlain)
    }

    /// The same text with everything that hides or reorders other characters made visible. What is approved must be what is read.
    var revealed: String {
        guard !unicodeScalars.allSatisfy(\.isPlain) else { return self }
        var text = ""
        var last: Unicode.Scalar = " "
        var marks = 0
        for scalar in unicodeScalars {
            marks = scalar.isMark ? marks + 1 : 0
            // The joiner and the picture selector inside an emoji are part of it.
            let isInEmoji = (scalar.value == 0x200D || scalar.value == 0xFE0F) && last.value > 0x2000 && last.properties.isEmoji
            if (scalar.isDeceptive && !isInEmoji) || marks > 2 {
                text += "<U+" + String(scalar.value, radix: 16, uppercase: true) + ">"
            } else {
                text.unicodeScalars.append(scalar)
            }
            if !isInEmoji { last = scalar }
        }
        return text
    }
}

private extension Unicode.Scalar {
    var isPlain: Bool {
        if value < 0x80 { return value >= 0x20 && value != 0x7F || self == "\n" || self == "\t" }
        guard !isDeceptive else { return false }
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .otherLetter, .decimalNumber, .connectorPunctuation, .dashPunctuation, .openPunctuation,
             .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation, .currencySymbol, .mathSymbol: return true
        default: return false
        }
    }

    var isMark: Bool {
        switch properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .spacingMark: true
        default: false
        }
    }

    var isDeceptive: Bool {
        // Braille blank draws nothing, though it is no space.
        if properties.isDefaultIgnorableCodePoint || value == 0x2800 { return true }
        return switch properties.generalCategory {
        case .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: true
        case .spaceSeparator: self != " "
        case .control: self != "\n" && self != "\t" && self != "\r"
        default: false
        }
    }
}
