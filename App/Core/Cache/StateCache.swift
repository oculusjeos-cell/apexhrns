import CryptoKit
import Foundation

/// What the phone remembers of the PC and of itself between launches. Never the PC's permission
/// requests or questions: old ones must not come back as if they still waited.
struct SavedState: Codable, Equatable, Sendable {
    static let version = 1

    var version = Self.version
    var pcName: String?
    var apexVersion: String?
    var lastHeard: Date?
    var chats: [Chat] = []
    var capabilities = Capabilities()
    var usage: UsageState?
    var providers: [ProviderStatus]?

    var queues: [Chat.ID: [QueuedMessage]] = [:]
    var drafts: [Chat.ID: Draft] = [:]
    var spots: [Chat.ID: ReadingSpot] = [:]
    var newChatDefaults = NewChatDefaults()
    var seen: [Chat.ID: Date] = [:]
    var seenBaseline: Date?
    var markedUnread: Set<Chat.ID> = []
}

struct SavedTranscript: Codable, Equatable, Sendable {
    var version = SavedState.version
    var id: Chat.ID
    var entries: [Entry]
    var plan: [PlanItem]
    var isComplete: Bool
}

protocol StateCache: Sendable {
    /// Nil when nothing usable is there, a file of another version included.
    func state() -> SavedState?
    func transcript(_ chat: Chat.ID) -> SavedTranscript?
    func save(_ state: SavedState) throws
    func save(_ transcript: SavedTranscript) throws
    func removeTranscript(_ chat: Chat.ID)
    func removeAll()
}

/// Files in the app's own folder, encrypted by iOS until the phone is unlocked once after a restart,
/// so a notification can still find them on a locked phone. Kept out of backups.
struct FileCache: StateCache {
    static let protection: Data.WritingOptions = .completeFileProtectionUntilFirstUserAuthentication

    let folder: URL

    init(folder: URL = .applicationSupportDirectory.appending(path: "Apex", directoryHint: .isDirectory)) { self.folder = folder }

    private var stateFile: URL { folder.appending(path: "state.json") }
    private var transcriptFolder: URL { folder.appending(path: "chats", directoryHint: .isDirectory) }

    /// A chat's ID comes from outside and may hold anything, so it never becomes a file name.
    private func file(for chat: Chat.ID) -> URL { transcriptFolder.appending(path: "\(Data(chat.utf8).sha256.hex).json") }

    func state() -> SavedState? {
        read(SavedState.self, stateFile).flatMap { $0.version == SavedState.version ? $0 : nil }
    }

    func transcript(_ chat: Chat.ID) -> SavedTranscript? {
        read(SavedTranscript.self, file(for: chat)).flatMap { $0.version == SavedState.version && $0.id == chat ? $0 : nil }
    }

    func save(_ state: SavedState) throws { try write(state, to: stateFile) }
    func save(_ transcript: SavedTranscript) throws { try write(transcript, to: file(for: transcript.id)) }
    func removeTranscript(_ chat: Chat.ID) { try? FileManager.default.removeItem(at: file(for: chat)) }
    func removeAll() { try? FileManager.default.removeItem(at: folder) }

    private func read<Value: Decodable>(_ type: Value.Type, _ file: URL) -> Value? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func write(_ value: some Encodable, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, Self.protection])
    }
}

/// Keeps nothing past the app's life. For tests and previews.
final class MemoryCache: StateCache, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: SavedState?
    private var transcripts: [Chat.ID: SavedTranscript] = [:]

    init(state: SavedState? = nil) { saved = state }

    func state() -> SavedState? { lock.withLock { saved } }
    func transcript(_ chat: Chat.ID) -> SavedTranscript? { lock.withLock { transcripts[chat] } }
    func save(_ state: SavedState) { lock.withLock { saved = state } }
    func save(_ transcript: SavedTranscript) { lock.withLock { transcripts[transcript.id] = transcript } }
    func removeTranscript(_ chat: Chat.ID) { lock.withLock { transcripts[chat] = nil } }
    func removeAll() {
        lock.withLock {
            saved = nil
            transcripts = [:]
        }
    }
}
