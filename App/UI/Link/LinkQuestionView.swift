import SwiftUI

/// A code waits for a yes: which PC it is, and which one it would replace.
struct LinkQuestionView: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router
    /// A code lives a few minutes, and it may end while the question is up.
    @State private var isOver = false

    var body: some View {
        if let question = router.incoming {
            VStack(alignment: .leading, spacing: 18) {
                Text(isOver ? "That code expired" : question.replaces ? "Replace \(store.pcName)?" : "Link this iPhone?")
                    .font(.title2.bold())
                    .foregroundStyle(Ink.label)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("linkTitle")
                if question.replaces {
                    PCIdentity(role: "Now", name: store.link.pcName, code: store.link.shortCode)
                    PCIdentity(role: "New", name: question.code.pcName, code: question.code.shortCode)
                } else {
                    PCIdentity(role: nil, name: question.code.pcName, code: question.code.shortCode)
                }
                AnswerPair {
                    Button("Cancel") { close() }.buttonStyle(.action(.quiet))
                } right: {
                    Button(question.replaces ? "Replace" : "Link") {
                        remote.actions.link(with: question.text)
                        // The question was asked here already.
                        if question.replaces { remote.actions.confirmReplace() }
                        close()
                    }
                    .buttonStyle(.action(.prominent))
                    .disabled(isOver)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: question.text) {
                let left = question.code.expiresAt.timeIntervalSinceNow
                isOver = left <= 0
                // Whoever made the code chose its date. No wait is that long.
                guard !isOver, left < 86_400 else { return }
                try? await Task.sleep(for: .seconds(left))
                if !Task.isCancelled { isOver = true }
            }
        }
    }

    private func close() {
        if router.route == .replace { router.leave() } else { router.incoming = nil }
    }
}

/// A PC's name and the code it shows beside its QR code.
struct PCIdentity: View {
    let role: String?
    let name: String?
    let code: String?

    var body: some View {
        if name != nil || code != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let role { Text(role).font(.footnote).foregroundStyle(Ink.label2) }
                if let name { Text(verbatim: name).font(.headline).foregroundStyle(Ink.label) }
                if let code {
                    Text(verbatim: code)
                        .font(.title2.monospaced().weight(.semibold))
                        .foregroundStyle(Ink.label)
                        .speechSpellsOutCharacters()
                        .accessibilityIdentifier("linkCode")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}
