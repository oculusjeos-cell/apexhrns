import Observation
import SwiftUI

/// What is open and shown on one chat's screen. Kept here so rows that scroll away keep their state.
@MainActor @Observable
final class ChatModel {
    let id: Chat.ID
    var openSteps: Set<ToolStep.ID> = []
    var openThinking: Set<String> = []
    /// Step cards that show their earlier rows.
    var unfolded: Set<String> = []
    /// The message whose actions are shown, when it is not the latest reply.
    var picked: Entry.ID?
    /// The view keeps to the end while a reply grows.
    var follows = true
    /// The person's message that is being written again.
    var editing: Entry.ID?
    @ObservationIgnored let keeper = EndKeeper()

    init(id: Chat.ID, openSteps: Set<ToolStep.ID> = []) {
        self.id = id
        self.openSteps = openSteps
        keeper.follows = { [weak self] in self?.follows == true }
    }

    /// Opening something in the middle must not push it away from under the finger.
    func toggle(_ value: String, in set: ReferenceWritableKeyPath<ChatModel, Set<String>>) {
        let isOpening = !self[keyPath: set].contains(value)
        if isOpening { follows = false }
        withMotion(Motion.snap) {
            if isOpening { self[keyPath: set].insert(value) } else { self[keyPath: set].remove(value) }
        }
    }
}
