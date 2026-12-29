import Foundation

/// The home title is the live fact, and the line under it the counts.
struct Headline: Equatable {
    var title: String
    var summary: String
}

extension AppStore {
    var pcName: String { link.pcName ?? "PC" }

    var headline: Headline {
        switch link.phase {
        case .phoneOffline: return Headline(title: "No connection", summary: "This iPhone is offline")
        case .pcOffline(let reason):
            let title = switch reason {
            case .asleep: "PC asleep"
            case .apexClosed: "Apex closed"
            case nil: "PC offline"
            }
            return Headline(title: title, summary: [pcName, lastHeardText].compactMap { $0 }.joined(separator: " · "))
        case .mismatch(.pc): return Headline(title: "Update needed", summary: "Apex on \(pcName) is too old")
        case .mismatch(.phone): return Headline(title: "Update needed", summary: "Update ApexHRNS")
        case .refused(let refusal):
            return Headline(title: refusal.code == .waitingForApproval ? "Allow on the PC" : "Not connected", summary: refusal.code == .waitingForApproval ? pcName : refusal.text)
        case .clockWrong(let offset):
            let length = Duration.seconds(abs(offset)).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1))
            return Headline(title: "Clock is wrong", summary: "This iPhone is \(length) \(offset > 0 ? "ahead" : "behind")")
        case .notLinked, .connecting, .live, .reconnecting: break
        }

        let counts = summary
        let ready = counts.ready > 0 ? "\(counts.ready) ready" : nil
        let helpers = counts.helpers > 0 ? "\(counts.helpers) helper\(counts.helpers == 1 ? "" : "s")" : nil
        func line(_ parts: String?...) -> String {
            let text = parts.compactMap { $0 }.joined(separator: " · ")
            return text.isEmpty ? pcName : text
        }
        if counts.needYou > 0 {
            let working = counts.working > 0 ? "\(counts.working) working" : nil
            return Headline(title: counts.needYou == 1 ? "1 needs you" : "\(counts.needYou) need you", summary: line(working, helpers, ready))
        }
        if counts.working > 0 { return Headline(title: "\(counts.working) working", summary: line(helpers, ready)) }
        return Headline(title: "Nothing running", summary: line(ready))
    }

    var lastHeardText: String? { link.lastHeard.map { "last heard \(Clock.heard($0))" } }

    /// The PC is there to answer. Everything that needs it is off otherwise.
    var canReachPC: Bool { link.phase == .live || link.phase == .reconnecting || link.phase == .connecting }

    /// The state of the PC in words, for its page.
    var linkText: String {
        switch link.phase {
        case .live, .reconnecting: "Connected"
        case .connecting: "Connecting"
        case .pcOffline(let reason):
            [reason == .asleep ? "Asleep" : reason == .apexClosed ? "Apex closed" : "Offline", lastHeardText].compactMap { $0 }.joined(separator: ", ")
        case .phoneOffline: "No connection"
        case .mismatch: "Update needed"
        case .refused(let refusal): refusal.text
        case .clockWrong: "Clock is wrong"
        case .notLinked: "Not linked"
        }
    }

    func modelName(_ id: String?) -> String? { id.map { capabilities.model($0)?.name ?? $0 } }

    func effortName(_ id: String?, model: String?) -> String? {
        id.map { id in capabilities.efforts(for: model).first { $0.id == id }?.name ?? id.capitalized }
    }
}

extension Chat {
    /// What it does now, in plain words.
    var phaseText: String {
        switch activity {
        case .thinking: "Thinking"
        case .replying: "Replying"
        case .helpers: "Helpers working"
        case .step(let name, let summary): ToolStep.phaseText(name: name, summary: summary)
        case nil: isStreaming ? "Working" : "Helpers working"
        }
    }

    /// The same for a PC that is away: what it was doing when last heard.
    var lastPhaseText: String {
        switch activity {
        case .helpers: "Helpers were working"
        case nil: isStreaming ? "Was working" : "Helpers were working"
        default: "Was \(phaseText.prefix(1).lowercased())\(phaseText.dropFirst())"
        }
    }
}

extension ToolStep {
    static func phaseText(name: String, summary: String) -> String {
        let short = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = short.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? short
        guard !short.isEmpty else { return "Using \(name)" }
        return switch Kind(toolName: name) {
        case .command: "Running \(short)"
        case .read: "Reading \(file)"
        case .edit: "Editing \(file)"
        case .search: "Searching for \(short)"
        case .web: "On the web, \(short)"
        case .helper: "Starting a helper"
        case .plan: "Updating the plan"
        case .other: "\(name), \(short)"
        }
    }

    var glyph: Glyph.Name {
        switch kind {
        case .command: .cmd
        case .read: .read
        case .edit: .edit
        case .search: .search
        case .web: .web
        case .helper: .helper
        case .plan: .plan
        case .other: .cmd
        }
    }
}
