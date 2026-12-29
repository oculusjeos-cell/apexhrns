import Foundation

enum SendMode: String, Codable, Sendable {
    /// A new turn. The PC turns it into a steer when a reply is running and nothing is attached.
    case send
    /// Into the running reply, without stopping it. Text only.
    case steer
}

/// What the person is writing in one chat.
struct Draft: Equatable, Codable, Sendable {
    var text = ""
    var attachments: [OutgoingAttachment] = []

    var isEmpty: Bool { attachments.isEmpty && !text.contains { !$0.isWhitespace } }
}

struct OutgoingAttachment: Identifiable, Equatable, Codable, Sendable {
    static let maxCount = 4
    static let maxBytes = 12 * 1024 * 1024
    static let maxTotalBytes = 24 * 1024 * 1024

    let id: String
    var name: String
    var mime: String
    var data: Data
}

/// Waits on the phone and is sent when the running reply ends. The PC knows nothing of it.
struct QueuedMessage: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var draft: Draft

    var canSteer: Bool { draft.attachments.isEmpty }
}

struct NewChat: Equatable, Sendable {
    /// Made once, when the sheet opens. A retry with the same ID never makes a second chat.
    let id: String
    var folderPath: String?
    var model: String?
    var effort: String?
    var first: Draft
}

/// What a new chat starts with. Kept on the phone.
struct NewChatDefaults: Equatable, Codable, Sendable {
    var folderPath: String?
    var model: String?
    var effort: String?
}

/// Where the person was in a chat.
struct ReadingSpot: Equatable, Codable, Sendable {
    var entryID: Entry.ID
    var isAtEnd: Bool
}

/// The scanner's side of linking.
enum LinkingState: Equatable, Sendable {
    case scanning
    case linking
    /// Nothing to do on the phone but wait, and the words say for what: a yes on the PC, the PC itself, or the end
    /// of too many tries. It goes on by itself.
    case waitingForPC(String)
    case expired
    case notAnApexCode
    case noNetwork
    case failed(String)
}
