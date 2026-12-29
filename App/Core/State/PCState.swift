import Foundation

/// What the PC offers: models, effort levels, shortcuts.
struct Capabilities: Equatable, Codable, Sendable {
    struct Model: Identifiable, Equatable, Codable, Sendable {
        let id: String
        var name: String
        /// The PC's own word for the provider. It is the key into `efforts`.
        var provider: String
        var window: Int?
    }

    struct Effort: Identifiable, Equatable, Codable, Sendable {
        let id: String
        var name: String
        var shortName: String
    }

    /// A chat the PC can open or make with one tap. Opaque: the app shows the label and sends the kind back.
    struct Shortcut: Identifiable, Equatable, Codable, Sendable {
        var id: String { kind }
        var kind: String
        var label: String
        var detail: String?
    }

    enum FastSwitch: String, Codable, Sendable {
        case fast, fastMode
    }

    var models: [Model] = []
    var efforts: [String: [Effort]] = [:]
    var defaultModel: String?
    /// In the PC's order. Empty on a desktop that sends none.
    var shortcuts: [Shortcut] = []

    func model(_ id: String?) -> Model? { models.first { $0.id == id } }

    /// The levels for a model. Empty when it has none.
    func efforts(for model: String?) -> [Effort] { self.model(model).flatMap { efforts[$0.provider] } ?? [] }

    /// Which speed switch a chat has, or nil when its provider has none.
    func fastSwitch(for chat: Chat) -> FastSwitch? {
        switch model(chat.model)?.provider {
        case "claude": .fast
        case "codex", "xai": .fastMode
        default: nil
        }
    }

    /// Providers in the order their models come.
    var providers: [String] {
        models.reduce(into: []) { if !$0.contains($1.provider) { $0.append($1.provider) } }
    }
}

/// How much a chat asks before it acts.
struct Permission: Equatable, Sendable {
    struct Mode: Identifiable, Equatable, Sendable {
        let id: String
        var label: String
        var detail: String
        /// The PC asks the person at the keyboard first.
        var confirmsOnPC: Bool
        /// 0 is the strictest, higher asks less. Nil means the PC did not say.
        var rank: Int?
    }

    var mode: String
    /// Goes back with a change, so a change made from an old screen is refused.
    var epoch: Int
    var modes: [Mode]
    /// Set while the PC waits for a click there.
    var waiting: Waiting?
    /// False once the connection it came on is gone, until the PC says it again: the chat may ask more by now.
    /// Then it is only there to be shown, and no rule counts on it.
    var isCurrent = true

    struct Waiting: Equatable, Sendable {
        var mode: String
        var until: Date
    }

    /// The rank of the mode now.
    var rank: Int? { modes.first { $0.id == mode }?.rank }

    /// Face ID or the passcode comes first, unless the new mode is known to be stricter than the one now.
    func needsUnlock(toSwitchTo mode: String) -> Bool {
        guard isCurrent, let new = modes.first(where: { $0.id == mode })?.rank, let current = rank else { return true }
        return new >= current
    }
}

/// Skills, connectors, plugins, apps and tools of a chat.
struct AccessList: Equatable, Sendable {
    struct Group: Identifiable, Equatable, Sendable {
        /// `skills`, `connectors`, `plugins`, `apps` or `tools`.
        let id: String
        var note: String?
        var items: [AccessItem]
    }

    var isSupported: Bool
    var groups: [Group]
}

struct AccessItem: Identifiable, Equatable, Sendable {
    struct Reference: Hashable, Sendable {
        var kind: String
        var id: String
    }

    let id: String
    var name: String
    var isOn: Bool
    var isAvailable: Bool
    var isViewOnly: Bool
    /// Turning it off changes every chat.
    var isGlobal: Bool
    var detail: String?
}

struct UsageWindow: Identifiable, Equatable, Codable, Sendable {
    /// The PC's key, such as the 5 hour or the 7 day window.
    let id: String
    var label: String
    /// 0 is unused, 1 is the limit. It can pass 1.
    var used: Double
    var resetsAt: Date?
    var status: String?
    var provider: String?
    var isExhausted: Bool { used >= 1 }
}

struct AccountUsage: Identifiable, Equatable, Codable, Sendable {
    enum Freshness: String, Codable, Sendable {
        case fresh, stale, missing
    }

    let id: String
    var provider: String
    var email: String?
    var label: String?
    var plan: String?
    var isActive: Bool
    var windows: [UsageWindow]
    var freshness: Freshness
    var fetchedAt: Date?
    var error: String?
}

struct ProviderStatus: Identifiable, Equatable, Codable, Sendable {
    struct Account: Identifiable, Equatable, Codable, Sendable {
        let id: String
        var email: String?
        /// The name the person gave it on the PC. Older desktops do not send it.
        var label: String?
        var plan: String?
        var isActive: Bool
    }

    let id: String
    var label: String
    var isSignedIn: Bool
    /// How it is signed in, in the PC's words.
    var mode: String?
    var activeEmail: String?
    var accounts: [Account]
}

/// Nil in the store means the PC has not said. `isSupported` false means it cannot tell.
struct UsageState: Equatable, Codable, Sendable {
    var windows: [UsageWindow] = []
    var accounts: [AccountUsage] = []
    var error: String?
}

struct PCUpdate: Equatable, Sendable {
    enum Phase: String, Sendable {
        case current = "live"
        case available, staged, updating, error
    }

    var isSupported: Bool
    var phase: Phase
    var current: String
    var latest: String?
    var hasUpdate: Bool
    var notes: String?
    var error: String?
    /// Set once after a restart: the version it came from.
    var updatedFrom: String?
}

/// A problem the PC reports outside any answer: limits, provider errors, a needed sign-in.
struct Notice: Identifiable, Equatable, Sendable {
    enum Level: String, Sendable {
        case warn, error
    }

    let id: Int
    var level: Level
    /// The PC's code, such as `rate_limit`, `usage_cap` or `auth`.
    var code: String
    var message: String
    var chatID: Chat.ID?
    var provider: String?
    var retryAt: Date?
    var date: Date
}

/// A folder on the PC, for picking where a new chat works.
struct FolderListing: Equatable, Sendable {
    struct Folder: Identifiable, Equatable, Sendable {
        var id: String { path }
        var name: String
        var path: String
    }

    var path: String
    var parent: String?
    var folders: [Folder]
}

/// What arrived and could not be used. Shown in diagnostics, never dropped without a count.
struct Diagnostics: Equatable, Sendable {
    /// Message types this version does not know.
    var unknown: [String: Int] = [:]
    /// Messages, rows and fields that did not fit their shape, by type and field.
    var malformed: [String: Int] = [:]
    /// Sealed frames refused, by reason.
    var refused: [String: Int] = [:]

    var total: Int { [unknown, malformed, refused].reduce(0) { $0 + $1.values.reduce(0, +) } }
}
