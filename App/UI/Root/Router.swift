import Observation
import SwiftUI

enum ChatPage: String, CaseIterable, Identifiable {
    case plan = "Plan", helpers = "Helpers", settings = "Settings"
    var id: String { rawValue }
}

/// What the one sheet can show.
enum SheetRoute: Equatable, Identifiable {
    case approval(Approval.ID)
    case question(Question.ID)
    case chat(Chat.ID, page: ChatPage)
    case toolDetail(Chat.ID, ToolStep.ID)
    case newChat
    case pc
    /// A code from another PC than the linked one.
    case replace

    /// One chat's pages are one sheet: they switch inside it.
    var id: String {
        switch self {
        case .approval(let id): "approval/\(id)"
        case .question(let id): "question/\(id)"
        case .chat(let id, _): "chat/\(id)"
        case .toolDetail(let chat, let step): "tool/\(chat)/\(step)"
        case .newChat: "new"
        case .pc: "pc"
        case .replace: "replace"
        }
    }

    /// As tall as its content, so the screen behind stays visible.
    var isPartial: Bool {
        switch self {
        case .approval, .question, .chat(_, page: .plan), .chat(_, page: .helpers), .replace: true
        case .chat(_, page: .settings), .toolDetail, .newChat, .pc: false
        }
    }

    var isAsk: Bool {
        switch self {
        case .approval, .question: true
        default: false
        }
    }
}

extension Ask {
    var route: SheetRoute {
        switch self {
        case .approval(let approval): .approval(approval.id)
        case .question(let question): .question(question.id)
        }
    }
}

/// Where the person is: the pushed chat, and the one sheet that swaps its content and never stacks.
@MainActor @Observable
final class Router {
    var path: [Chat.ID] = []
    private(set) var route: SheetRoute?
    var sheetShown = false
    /// The control the sheet grew out of. Fixed while it is up.
    private(set) var source: String?
    private(set) var returnTo: SheetRoute?
    /// The measured height of a partial sheet's content.
    private(set) var partialHeight: CGFloat = 360
    var detent: PresentationDetent = .large
    /// The height of the ask pinned under a page.
    var pinned: CGFloat = 0

    /// Asks the person dragged down to a pill.
    var lowered: Set<Ask.ID> = []
    /// Asks whose result was shown long enough.
    var finished: Set<Ask.ID> = []
    /// The ask an alert was about. It opens as soon as the PC sent it.
    var wanted: SheetRoute?
    /// A code that came in as a link or from a photo and waits for a yes.
    var incoming: LinkQuestion?
    /// A linked phone is on the link screen to choose another PC. Its own link stays until the other one works.
    private(set) var isChoosingPC = false
    /// Half filled answers, kept while their question is put aside.
    var answers: [Question.ID: AnswerDraft] = [:]
    /// Half written words of the small fields, by field.
    var notes: [String: String] = [:]
    /// The new chat being written. Kept until it starts, whatever the sheet shows meanwhile.
    var newChat: NewChatForm?

    var detents: Set<PresentationDetent> {
        route?.isPartial == true ? [.height(partialHeight), .large] : [.large]
    }

    func choosePC() {
        returnTo = nil
        incoming = nil
        isChoosingPC = true
    }

    func stopChoosingPC() { isChoosingPC = false }

    func show(_ new: SheetRoute, from origin: String? = nil) {
        isChoosingPC = false
        if sheetShown {
            withMotion(Motion.settle) { place(new) }
        } else {
            source = origin
            place(new)
            sheetShown = true
        }
    }

    /// Opens something over what the sheet shows now, to come back to it after.
    func visit(_ new: SheetRoute) {
        if sheetShown, returnTo == nil { returnTo = route }
        show(new)
    }

    /// Back to what was there before, or away.
    func leave() {
        if let back = returnTo {
            returnTo = nil
            show(back)
        } else {
            sheetShown = false
        }
    }

    func didDismiss() {
        if route == .replace { incoming = nil }
        route = nil
        returnTo = nil
        source = nil
    }

    func fit(_ height: CGFloat) {
        guard route?.isPartial == true, height > 0, abs(height - partialHeight) > 0.5 else { return }
        let wasLarge = detent == .large
        withMotion(Motion.settle) {
            partialHeight = height
            if !wasLarge { detent = .height(height) }
        }
    }

    func open(_ chat: Chat.ID) {
        sheetShown = false
        if path.last != chat { path = [chat] }
    }

    private func place(_ new: SheetRoute) {
        route = new
        detent = new.isPartial ? .height(partialHeight) : .large
    }
}
