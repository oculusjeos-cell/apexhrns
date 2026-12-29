import Foundation

/// What a notification says once its sealed part is open, and what the app reads from it later.
/// The extension only copies this over, so all the rules are here.
struct AlertText: Equatable, Sendable {
    /// The buttons. No category, no buttons.
    enum Category: String, Sendable {
        case full = "APPROVAL_FULL", limited = "APPROVAL_LIMITED", question = "QUESTION"
    }

    /// A yes from outside the app needs an end, or someone who held it back could hand it in much later.
    /// Can go once every PC promises a deadline.
    static let allowNeedsDeadline = true

    var title: String
    var subtitle = ""
    var body: String
    var category: Category?
    /// What the app reads later through `VerifiedAlert`, which knows these names.
    var info: [String: JSONValue] = [:]

    /// Nil when it does not open or makes no sense. Then the general text stays, without buttons.
    init?(_ apex: JSONValue, setup: NotifySetup, time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) {
        guard let key = apex["keyId"]?.string.flatMap(setup.key(named:)), let event = apex["event"]?.string, let collapse = apex["collapse"]?.string,
              let content = PushSeal.open(apex, key: key, installID: setup.installID), content.object != nil else { return nil }
        switch event {
        case "approval":
            guard let id = content["approvalId"]?.string, !id.isEmpty, collapse == AlertID.approval(id) else { return nil }
            self.init(approval: id, content, time: time)
        case "question":
            guard let id = content["askId"]?.string, !id.isEmpty, collapse == AlertID.question(id) else { return nil }
            self.init(question: id, content)
        case "finished":
            self.init(
                title: Self.text(content["sessionTitle"]) ?? "Reply finished", body: Self.text(content["preview"], 1_000) ?? "The reply is finished.",
                info: Self.info(["chatId": Self.id(content["sessionId"])])
            )
        case "error":
            guard let message = Self.text(content["message"], 1_000) else { return nil }
            self.init(title: "Apex needs you", body: message, info: Self.info(["chatId": Self.id(content["sessionId"])]))
        case "closed": self.init(title: "No longer waiting", body: Self.ending(content), info: ["closed": true])
        default: return nil
        }
    }

    private init(title: String, subtitle: String = "", body: String, category: Category? = nil, info: [String: JSONValue]) {
        self.title = title.markingHidden
        self.subtitle = subtitle
        self.body = body.markingHidden
        self.category = category
        self.info = info
    }

    /// Whether everything that was asked can be read in the alert, for requests and questions alike. It goes by
    /// the texts as the PC sent them, before anything is cut or trimmed: one that passes here also shows as it is.
    /// `title` is nil when the PC sent something that is no text, `parts` is what `shown` was put together from.
    static func isWhole(title: String?, shown: String, parts: [String]) -> Bool {
        guard let title, isPlainLine(title), !shown.isEmpty, shown.unicodeScalars.count <= bodyLimit, shown.isPlainlyReadable() else { return false }
        // A long gap can push the rest out of sight.
        guard gap(in: shown) < 16 else { return false }
        // A line break in one of several parts could pass for the next part.
        guard parts.count <= 1 || !parts.contains(where: { $0.unicodeScalars.contains("\n") }) else { return false }
        // iOS treats percent signs in notifications in its own way, so what shows may not be what was asked.
        return !shown.unicodeScalars.contains("%")
    }

    /// The same for something that has one line of its own: the title, and the name of the chat.
    private static func isPlainLine(_ text: String) -> Bool {
        text.isPlainlyReadable(upTo: 80, lines: 1) && gap(in: text) < 8 && !text.unicodeScalars.contains("%")
    }

    /// A chat without a name hides nothing. A name that shows differently from how it was sent does.
    private static func isChatPlain(_ content: JSONValue) -> Bool {
        let name = content["sessionTitle"] ?? .null
        return name == .null || name.string.map(isPlainLine) == true
    }

    /// The most spaces in a row.
    private static func gap(in text: String) -> Int {
        var now = 0, most = 0
        for scalar in text.unicodeScalars {
            now = scalar == " " ? now + 1 : 0
            most = max(most, now)
        }
        return most
    }

    private static let bodyLimit = 1_000

    // MARK: A request

    private init(approval id: String, _ content: JSONValue, time: (Date) -> String) {
        let title = Self.title(content["title"], content["toolName"], or: "Apex needs you")
        let fields = content["fields"]?.array ?? []
        let named: [(name: String, value: String)] = fields.compactMap { field in
            guard let name = field["name"]?.string, let value = field["value"]?.string else { return nil }
            return (name, value)
        }
        let input = named.count == 1 ? named[0].value : named.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
        let warning = content["warning"]?.string
        // Something without input is its own effect. A warning comes before all of it.
        let request = input.isEmpty ? content["effect"]?.string ?? "" : input
        var parts: [String] = named.map { $0.name + $0.value }, shown = request
        if let warning, !warning.isEmpty {
            parts = [warning, request]
            shown = warning + "\n" + request
        }
        let isLow = content["risk"]?.string == "low"
        let deadline = content["deadline"].plausibleTime

        // One missing word and there is no Allow.
        let hasArrived = content["complete"]?.bool == true && content["shownInFull"]?.bool == true && content["fields"]?.array != nil && named.count == fields.count
        let isWhole = hasArrived && Self.isChatPlain(content) && Self.isWhole(title: title.sent, shown: shown, parts: parts)
        let digest = content["digest"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let hasApp = (content["app"] ?? .null) != .null
        let isLasting = content["lasting"]?.bool != false
        let isPlainAsk = isLow && content["desktopOnly"]?.bool == false && !hasApp && !isLasting && warning == ""
        let canAllow = isWhole && isPlainAsk && digest != nil && (deadline != nil || !Self.allowNeedsDeadline)
        let end: JSONValue? = deadline.map { JSONValue.double(Double($0) / 1_000) }
        let mark: JSONValue? = digest.map { JSONValue.string($0) }

        self.init(
            title: title.shown,
            subtitle: [Self.text(content["sessionTitle"], 80)?.markingHidden, isLow ? "low risk" : "high risk", deadline.map { "until " + time(Date(milliseconds: $0)) }]
                .compactMap { $0 }.joined(separator: " \u{b7} "),
            body: Self.cut(shown, Self.bodyLimit),
            category: canAllow ? .full : .limited,
            info: Self.info([
                "approvalId": .string(id), "digest": mark, "chatId": Self.id(content["sessionId"]),
                "title": .string(title.shown.markingHidden),
                "deadline": end, "shownInFull": .bool(isWhole),
                "highRisk": .bool(!isLow), "app": .bool(hasApp), "lasting": .bool(isLasting), "warned": .bool(warning != ""),
            ])
        )
    }

    // MARK: The others

    private init(question id: String, _ content: JSONValue) {
        let title = Self.title(content["title"], or: "Apex has a question")
        let digest = content["digest"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let message = content["message"]?.string ?? ""
        // The words on the buttons are part of the question. Nil when they do not fit in, or when it is of a kind that does not.
        let choices = Self.choices(content)
        let parts: [String] = [message] + (choices ?? [])
        let shown = parts.enumerated().map { $0.offset == 0 ? $0.element : "\u{2022} " + $0.element }.joined(separator: "\n")
        let hasArrived = content["shownInFull"]?.bool == true && digest != nil && !message.isEmpty && choices != nil
        let isWhole = hasArrived && Self.isChatPlain(content) && Self.isWhole(title: title.sent, shown: shown, parts: parts)
        let end: JSONValue? = content["deadline"].plausibleTime.map { JSONValue.double(Double($0) / 1_000) }
        let mark: JSONValue? = isWhole ? digest.map { JSONValue.string($0) } : nil
        self.init(
            title: title.shown, subtitle: Self.text(content["sessionTitle"], 80)?.markingHidden ?? "", body: Self.text(message.isEmpty ? nil : .string(shown), Self.bodyLimit) ?? "Open it to answer.",
            category: .question,
            info: Self.info([
                "questionId": .string(id), "chatId": Self.id(content["sessionId"]), "title": .string(title.shown.markingHidden),
                "digest": mark, "shownInFull": .bool(isWhole),
                "deadline": end,
            ])
        )
    }

    /// Nil for a form, a change, a kind this version does not know, an option that lets the chat do more, and
    /// anything that is not as it should be.
    private static func choices(_ content: JSONValue) -> [String]? {
        let values = content["options"] ?? .null, marks = content["optionMarks"] ?? .null
        guard let options = values == .null ? [] : values.array else { return nil }
        guard marks == .null || (marks.array?.count == options.count && marks.array?.allSatisfy { $0 == .null } == true) else { return nil }
        let words: [JSONValue]
        switch content["kind"]?.string {
        case "choice" where !options.isEmpty: words = options
        case "confirm" where options.isEmpty: words = [content["confirmLabel"], content["cancelLabel"]].compactMap { $0 }.filter { $0 != .null }
        case "ask" where options.isEmpty: words = []
        default: return nil
        }
        let texts = words.compactMap { $0.string.flatMap { $0.isEmpty ? nil : $0 } }
        return texts.count == words.count ? texts : nil
    }

    private static func ending(_ content: JSONValue) -> String {
        let place = switch content["by"]?.string {
        case "desktop": " on the PC"
        case "phone": " on a phone"
        default: ""
        }
        return switch content["outcome"]?.string {
        case "allow", "allowed": "Allowed\(place)."
        case "deny", "denied": "Denied\(place)."
        case "answered": "Answered\(place)."
        case "expired": "The time ran out."
        case "stopped": "The chat was stopped."
        default: "This was settled."
        }
    }

    /// The first of these that says something: how it shows, and how it was sent. `sent` is nil when one of them was no text.
    private static func title(_ values: JSONValue?..., or general: String) -> (shown: String, sent: String?) {
        for value in values where value != nil && value != .null && value != "" {
            let sent = value?.string
            // Something that is only blank says nothing, and no blank title is whole.
            return (text(value) ?? general, text(value) == nil ? nil : sent)
        }
        return (general, general)
    }

    private static func text(_ value: JSONValue?, _ limit: Int = 200) -> String? {
        value?.string.map { cut($0, limit).trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Counts code points: a pile of accents is one character of any length.
    private static func cut(_ text: String, _ limit: Int) -> String { String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit))) }

    private static func id(_ value: JSONValue?) -> JSONValue? { value?.string.flatMap { $0.isEmpty ? nil : .string($0) } }
    private static func info(_ values: [String: JSONValue?]) -> [String: JSONValue] { values.compactMapValues { $0 == .null ? nil : $0 } }
}
