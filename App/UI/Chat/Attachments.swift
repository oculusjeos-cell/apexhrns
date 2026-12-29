import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// What the plus button opened. It lives with the composer, so the pickers survive the button changing place.
struct Attaching: Equatable {
    enum Source { case photos, files, camera }

    var source: Source?
    var isLoading = false
    /// What was not taken, with its size.
    var refused: String?
}

/// The plus button: photos, files or the camera.
struct AttachButton: View {
    let draft: Draft
    @Binding var attaching: Attaching

    var body: some View {
        Menu {
            Button { attaching.source = .photos } label: { Label("Photos", systemImage: "photo") }
            Button { attaching.source = .files } label: { Label("Files", systemImage: "doc") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { attaching.source = .camera } label: { Label("Camera", systemImage: "camera") }
            }
        } label: {
            Group { if attaching.isLoading { ProgressView().controlSize(.small) } else { Glyph(.plus, size: 20) } }
                .foregroundStyle(Ink.label)
                .frame(width: 36, height: 36)
                .background(Ink.fill, in: .circle)
                .modifier(RoundTarget(size: 36))
        }
        .menuOrder(.priority)
        .disabled(draft.attachments.count >= OutgoingAttachment.maxCount || attaching.isLoading)
        .accessibilityLabel("Attach")
        .accessibilityIdentifier("attach")
    }
}

/// The pickers behind the plus button. They fill the draft.
struct AttachPickers: ViewModifier {
    @Binding var draft: Draft
    @Binding var attaching: Attaching
    @State private var picked: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: shows(.photos), selection: $picked, maxSelectionCount: max(1, OutgoingAttachment.maxCount - draft.attachments.count), matching: .images)
            .fileImporter(isPresented: shows(.files), allowedContentTypes: [.pdf, .movie, .image], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                Task { await take(urls) }
            }
            .fullScreenCover(isPresented: shows(.camera)) {
                CameraPicker { image in
                    if let data = image.jpegData(compressionQuality: 0.85) { add(name: "Photo.jpg", mime: "image/jpeg", data: data) }
                }
                .ignoresSafeArea()
            }
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                Task { await take(items) }
            }
    }

    private func shows(_ source: Attaching.Source) -> Binding<Bool> {
        Binding { attaching.source == source } set: { isShown in
            if isShown { attaching.source = source } else if attaching.source == source { attaching.source = nil }
        }
    }

    private func take(_ items: [PhotosPickerItem]) async {
        attaching.isLoading = true
        defer { attaching.isLoading = false }
        attaching.refused = nil
        for (index, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                attaching.refused = "Photo \(index + 1)"
                continue
            }
            let kept = [UTType.png, .jpeg, .gif, .webP].first { type in item.supportedContentTypes.contains(type) }
            if let kept, let mime = kept.preferredMIMEType {
                add(name: "Photo \(draft.attachments.count + 1).\(kept.preferredFilenameExtension ?? "jpg")", mime: mime, data: data)
            } else if let jpeg = await Self.jpeg(data) {
                add(name: "Photo \(draft.attachments.count + 1).jpg", mime: "image/jpeg", data: jpeg)
            } else {
                attaching.refused = "Photo \(index + 1)"
            }
        }
    }

    private func take(_ urls: [URL]) async {
        attaching.isLoading = true
        defer { attaching.isLoading = false }
        attaching.refused = nil
        for url in urls {
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= OutgoingAttachment.maxBytes else {
                attaching.refused = Self.tooLarge(url.lastPathComponent, size)
                continue
            }
            guard let data = await Task.detached(operation: { try? Data(contentsOf: url) }).value else {
                attaching.refused = url.lastPathComponent
                continue
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            add(name: url.lastPathComponent, mime: mime, data: data)
        }
    }

    private func add(name: String, mime: String, data: Data) {
        let total = draft.attachments.reduce(data.count) { $0 + $1.data.count }
        guard draft.attachments.count < OutgoingAttachment.maxCount, data.count <= OutgoingAttachment.maxBytes, total <= OutgoingAttachment.maxTotalBytes else {
            attaching.refused = Self.tooLarge(name, data.count)
            return
        }
        draft.attachments.append(OutgoingAttachment(id: UUID().uuidString, name: name, mime: mime, data: data))
    }

    private static func tooLarge(_ name: String, _ size: Int) -> String {
        "\(name), \(size.formatted(.byteCount(style: .file)))"
    }

    /// Photos from an iPhone are HEIC, which not every agent reads.
    private nonisolated static func jpeg(_ data: Data) async -> Data? {
        await Task.detached { UIImage(data: data)?.jpegData(compressionQuality: 0.85) }.value
    }
}

/// What is attached, each with its own remove button, and what was refused.
struct AttachmentTray: View {
    @Binding var draft: Draft
    @Binding var refused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !draft.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(draft.attachments) { item in
                            AttachmentThumb(name: item.name, data: item.mime.hasPrefix("image/") ? item.data : nil)
                                .overlay(alignment: .topTrailing) {
                                    Button { withMotion(Motion.snap) { draft.attachments.removeAll { $0.id == item.id } } } label: { Glyph(.xmark, size: 12) }
                                        .buttonStyle(RoundButtonStyle(size: 22, fill: Ink.prominent, tint: Ink.onProminent))
                                        .padding(3)
                                        .accessibilityLabel("Remove \(item.name)")
                                }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let refused {
                HStack(spacing: 5) {
                    Glyph(.warn, size: 16)
                    Text(refused).lineLimit(1).truncationMode(.middle)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Ink.red)
                .task(id: refused) {
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { self.refused = nil }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let take: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(take: take, close: { dismiss() }) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let take: (UIImage) -> Void
        let close: () -> Void

        init(take: @escaping (UIImage) -> Void, close: @escaping () -> Void) {
            self.take = take
            self.close = close
        }

        func imagePickerController(_: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { take(image) }
            close()
        }

        func imagePickerControllerDidCancel(_: UIImagePickerController) { close() }
    }
}
