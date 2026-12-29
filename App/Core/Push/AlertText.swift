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
    /// what is really shown: `shown` is the whole body before it is cut, `parts` what it was put together from.
    static func isWhole(title: String, shown: String, parts: [String]) -> Bool {
        guard !shown.isEmpty, shown.unicodeScalars.count <= bodyLimit, shown.isPlainlyReadable(), title.isPlainlyReadable(upTo: 80, lines: 1) else { return false }
        // A line break in one of several parts could pass for the next part.
        guard parts.count <= 1 || !parts.contains(where: { $0.unicodeScalars.contains("\n") }) else { return false }
        // iOS treats percent signs in notifications in its own way, so what shows may not be what was asked.
        return !title.unicodeScalars.contains("%") && !shown.unicodeScalars.contains("%")
    }

    private static let bodyLimit = 1_000

    // MARK: A request

    private init(approval id: String, _ content: JSONValue, time: (Date) -> String) {
        let title = Self.text(content["title"]) ?? Self.text(content["toolName"]) ?? "Apex needs you"
        let fields = content["fields"]?.array ?? []
        let named: [(name: String, value: String)] = fields.compactMap { field in
            guard let name = field["name"]?.string, let value = field["value"]?.string else { return nil }
            return (name, value)
        }
        let input = named.count == 1 ? named[0].value : named.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
        // Something without input is its own effect.
        let shown = input.isEmpty ? content["effect"]?.string ?? "" : input
        let isLow = content["risk"]?.string == "low"
        let deadline = content["deadline"].plausibleTime

        // One missing word and there is no Allow.
        let hasArrived = content["complete"]?.bool == true && content["shownInFull"]?.bool == true && content["fields"]?.array != nil && named.count == fields.count
        let isWhole = hasArrived && Self.isWhole(title: title, shown: shown, parts: named.map { $0.name + $0.value })
        let digest = content["digest"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let hasApp = (content["app"] ?? .null) != .null
        let isPlainAsk = isLow && content["desktopOnly"]?.bool == false && !hasApp
        let canAllow = isWhole && isPlainAsk && digest != nil && (deadline != nil || !Self.allowNeedsDeadline)

        self.init(
            title: title,
            subtitle: [Self.text(content["sessionTitle"], 80)?.markingHidden, isLow ? "low risk" : "high risk", deadline.map { "until " + time(Date(milliseconds: $0)) }]
                .compactMap { $0 }.joined(separator: " \u{b7} "),
            body: Self.cut(shown, Self.bodyLimit),
            category: canAllow ? .full : .limited,
            info: Self.info([
                "approvalId": .string(id), "digest": digest.map { JSONValue.string($0) }, "chatId": Self.id(content["sessionId"]),
                "title": .string(title.markingHidden),
                "deadline": deadline.map { JSONValue.double(Double($0) / 1_000) }, "shownInFull": .bool(isWhole),
                "highRisk": .bool(!isLow), "app": .bool(hasApp),
            ])
        )
    }

    // MARK: The others

    private init(question id: String, _ content: JSONValue) {
        let title = Self.text(content["title"]) ?? "Apex has a question"
        let digest = content["digest"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let message = content["message"]?.string ?? ""
        // The words on the buttons are part of the question. Nil when they do not fit in, or when it is of a kind that does not.
        let choices = Self.choices(content)
        let shown = ([message] + (choices ?? []).map { "\u{2022} \($0)" }).joined(separator: "\n")
        let isWhole = content["shownInFull"]?.bool == true && digest != nil && !message.isEmpty && choices != nil
            && ((content["title"] ?? .null) == .null || content["title"]?.string != nil)
            && Self.isWhole(title: title, shown: shown, parts: [message] + (choices ?? []))
        self.init(
            title: title, subtitle: Self.text(content["sessionTitle"], 80)?.markingHidden ?? "", body: Self.text(message.isEmpty ? nil : .string(shown), Self.bodyLimit) ?? "Open it to answer.",
            category: .question,
            info: Self.info([
                "questionId": .string(id), "chatId": Self.id(content["sessionId"]), "title": .string(title.markingHidden),
                "digest": isWhole ? digest.map { JSONValue.string($0) } : nil, "shownInFull": .bool(isWhole),
                "deadline": content["deadline"].plausibleTime.map { JSONValue.double(Double($0) / 1_000) },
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

    private static func text(_ value: JSONValue?, _ limit: Int = 200) -> String? {
        value?.string.map { cut($0, limit).trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Counts code points: a pile of accents is one character of any length.
    private static func cut(_ text: String, _ limit: Int) -> String { String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit))) }

    private static func id(_ value: JSONValue?) -> JSONValue? { value?.string.flatMap { $0.isEmpty ? nil : .string($0) } }
    private static func info(_ values: [String: JSONValue?]) -> [String: JSONValue] { values.compactMapValues { $0 == .null ? nil : $0 } }
}
