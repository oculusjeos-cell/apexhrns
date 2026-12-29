import PhotosUI
import SwiftUI

/// What a photo turned out to hold. A code in it comes from outside, so it still has to be asked about.
enum PhotoCode: Equatable, Sendable {
    case code(String)
    case unreadable
    case notApex
    case newerVersion
    case several
    case expired

    static func read(_ data: Data?, now: Date = .now) -> PhotoCode {
        let texts = data.flatMap { PictureCodes.texts(in: $0, wanted: isApex) } ?? []
        guard !texts.isEmpty else { return .unreadable }
        let ours = texts.filter(isApex)
        guard let text = ours.first else { return .notApex }
        guard ours.count == 1 else { return .several }
        guard let code = try? LinkCode(text) else { return .newerVersion }
        return code.expiresAt > now ? .code(text) : .expired
    }

    private static func isApex(_ text: String) -> Bool {
        do throws(LinkCode.Problem) {
            _ = try LinkCode(text)
            return true
        } catch { return error == .newerVersion }
    }

    var note: String? {
        switch self {
        case .code: nil
        case .unreadable: "Could not read a code in this photo"
        case .notApex: "No Apex code in this photo"
        case .newerVersion: "Update ApexHRNS to use this code"
        case .several: "More than one Apex code in this photo"
        case .expired: "The code in this photo expired"
        }
    }
}

/// Choosing a photo with a code, from the tap to what is said about it.
struct PhotoPick: Equatable {
    var isShown = false
    var isReading = false
    /// Why the last photo did not work.
    var note: String?

    var isActive: Bool { isShown || isReading }
}

/// Opens the system's picker for one photo and hands on the code in it. The system shows the photos, so the app
/// needs no permission for them.
struct PhotoPickButton<Content: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.stage) private var stage
    @Binding var pick: PhotoPick
    @ViewBuilder let label: Content
    @State private var item: PhotosPickerItem?

    var body: some View {
        Button {
            pick.note = nil
            if let photo = stage?.photo { read { photo } } else { pick.isShown = true }
        } label: { label }
            .disabled(pick.isReading)
            .photosPicker(isPresented: $pick.isShown, selection: $item, matching: .images, preferredItemEncoding: .current)
            .onChange(of: item) { _, new in
                guard let new else { return }
                item = nil
                read { try? await new.loadTransferable(type: Data.self) }
            }
            .accessibilityIdentifier("choosePhoto")
    }

    private func read(_ load: @escaping () async -> Data?) {
        pick.isReading = true
        Task {
            let data = await load()
            let photo = await Task.detached { PhotoCode.read(data) }.value
            let note = router.ask(about: photo, in: store)
            withMotion(Motion.settle) { pick = PhotoPick(note: note) }
        }
    }
}

extension Router {
    /// On the link screen: the same question as for a code that came as a link. Gives back what to say when there is nothing to ask.
    func ask(about photo: PhotoCode, in store: AppStore) -> String? {
        guard case .code(let text) = photo, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return photo.note }
        // The person left the link screen while the photo was read.
        guard store.needsLink || isChoosingPC else { return nil }
        guard case .ask(let question) = IncomingLink.decide(url, in: store) else { return "Already linked to this PC" }
        incoming = question
        return nil
    }
}
