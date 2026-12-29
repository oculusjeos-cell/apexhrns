import SwiftUI

/// One step in full.
struct ToolDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let chat: Chat.ID
    let step: ToolStep.ID
    @State private var copies = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                if let step = store.transcript(chat).step(step) {
                    if let content = StepContent.of(step) {
                        StepContentView(content: content)
                    } else {
                        waiting(step)
                    }
                }
            }
            .background(Ink.bg)
            .softEdges()
            .navigationTitle(store.transcript(chat).step(step).map(Self.title) ?? "")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                CloseButton()
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: copy) { Glyph(copies > 0 ? .check : .copy) }
                        .accessibilityLabel("Copy")
                        .sensoryFeedback(.selection, trigger: copies)
                        .task(id: copies) {
                            guard copies > 0 else { return }
                            try? await Task.sleep(for: .seconds(1.2))
                            if !Task.isCancelled { copies = 0 }
                        }
                }
            }
        }
        .task {
            if let known = store.transcript(chat).step(step), known.detail == nil { remote.actions.loadDetail(of: step, in: chat) }
        }
        .accessibilityIdentifier("toolDetail")
    }

    private static func title(_ step: ToolStep) -> String {
        guard step.kind == .read || step.kind == .edit else { return step.name }
        return step.summary.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? step.name
    }

    private func waiting(_ step: ToolStep) -> some View {
        VStack(spacing: 16) {
            CodeBlock(text: step.summary)
            if store.state(of: .toolDetail(chat, step.id)).failure != nil {
                Text("Could not load").foregroundStyle(Ink.label2)
                Button("Retry") { remote.actions.loadDetail(of: step.id, in: chat) }.buttonStyle(.action(.quiet, height: 36, isWide: false))
            } else {
                ProgressView()
            }
        }
        .padding(16)
    }

    private func copy() {
        guard let step = store.transcript(chat).step(step) else { return }
        UIPasteboard.general.string = step.detail.map { [$0.input, $0.output].filter { !$0.isEmpty }.joined(separator: "\n\n") } ?? step.summary
        copies += 1
    }
}
