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
    /// Texts, numbers and yes or no only.
    var info: [String: JSONValue] = [:]

    var userInfo: [String: Any] {
        info.compactMapValues { value -> Any? in
            switch value {
            case .string(let text): text
            case .bool(let flag): flag
            default: value.double
            }
        }
    }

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
                info: Self.info(["chatId": content["sessionId"]])
            )
        case "error":
            guard let message = Self.text(content["message"], 1_000) else { return nil }
            self.init(title: "Apex needs you", body: message, info: Self.info(["chatId": content["sessionId"]]))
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

        // Whole means all of it arrived and all of it can be read here. One missing word and there is no Allow.
        let hasArrived = content["complete"]?.bool == true && content["shownInFull"]?.bool == true && content["fields"]?.array != nil && named.count == fields.count
        let isReadable = !shown.isEmpty && shown.isPlainlyReadable() && title.isPlainlyReadable(upTo: 80, lines: 1)
        // A line break in one of several parts could pass for the next part.
        let isClear = named.count <= 1 || !named.contains { ($0.name + $0.value).unicodeScalars.contains("\n") }
        // iOS treats percent signs in notifications in its own way, so what shows may not be what runs.
        let hasPercent = title.unicodeScalars.contains("%") || shown.unicodeScalars.contains("%")
        let isWhole = hasArrived && isReadable && isClear && !hasPercent
        let digest = content["digest"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let isPlainAsk = isLow && content["desktopOnly"]?.bool == false && (content["app"] ?? .null) == .null
        let canAllow = isWhole && isPlainAsk && digest != nil && (deadline != nil || !Self.allowNeedsDeadline)

        self.init(
            title: title,
            subtitle: [Self.text(content["sessionTitle"], 80)?.markingHidden, isLow ? "low risk" : "high risk", deadline.map { "until " + time(Date(milliseconds: $0)) }]
                .compactMap { $0 }.joined(separator: " \u{b7} "),
            body: Self.cut(shown, 1_000),
            category: canAllow ? .full : .limited,
            info: Self.info([
                "approvalId": .string(id), "digest": digest.map { JSONValue.string($0) }, "chatId": content["sessionId"],
                "title": .string(title.markingHidden),
                "deadline": deadline.map { JSONValue.double(Double($0) / 1_000) }, "shownInFull": .bool(isWhole),
            ])
        )
    }

    // MARK: The others

    private init(question id: String, _ content: JSONValue) {
        let title = Self.text(content["title"]) ?? "Apex has a question"
        let digest = content["digest"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        // A form never fits, whatever the message says.
        let isWhole = content["shownInFull"]?.bool == true && digest != nil && content["kind"]?.string != "form"
        self.init(
            title: title, subtitle: Self.text(content["sessionTitle"], 80)?.markingHidden ?? "", body: Self.text(content["message"], 1_000) ?? "Open it to answer.",
            category: .question,
            info: Self.info([
                "questionId": .string(id), "chatId": content["sessionId"], "title": .string(title.markingHidden),
                "digest": isWhole ? digest.map { JSONValue.string($0) } : nil, "shownInFull": .bool(isWhole),
                "deadline": content["deadline"].plausibleTime.map { JSONValue.double(Double($0) / 1_000) },
            ])
        )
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

    private static func info(_ values: [String: JSONValue?]) -> [String: JSONValue] { values.compactMapValues { $0 == .null ? nil : $0 } }
}
