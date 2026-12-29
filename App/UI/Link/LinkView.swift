import AVFoundation
import SwiftUI

/// The first screen of a phone without a PC: a camera and one line.
struct LinkView: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    let stage: Stage?
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var flashes = false
    /// Linking takes a second or two. After that there is a way out.
    @State private var isSlow = false

    private static let hole: CGFloat = 272

    var body: some View {
        ZStack {
            (isCameraOff ? Ink.bg : .black).ignoresSafeArea()
            if !isCameraOff {
                if camera == .authorized, stage == nil {
                    CodeScanner { code in
                        if canScan { scanned(code) }
                    }
                    .ignoresSafeArea()
                }
                finder.ignoresSafeArea()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { panel }
        .ignoresSafeArea(edges: .bottom)
        .preferredColorScheme(isCameraOff ? nil : .dark)
        .task {
            guard stage == nil, camera == .notDetermined else { return }
            _ = await AVCaptureDevice.requestAccess(for: .video)
            camera = AVCaptureDevice.authorizationStatus(for: .video)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { camera = AVCaptureDevice.authorizationStatus(for: .video) }
        }
        .onChange(of: store.linking, initial: true) { _, state in
            guard state == .notAnApexCode else { return }
            flashes = true
        }
        .task(id: flashes) {
            guard flashes, stage == nil else { return }
            try? await Task.sleep(for: .milliseconds(600))
            withMotion(Motion.fade) { flashes = false }
        }
        .task(id: isPairing) {
            isSlow = false
            guard isPairing, stage == nil else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withMotion(Motion.settle) { isSlow = true }
        }
        .group("link")
    }

    /// No PC has taken the phone yet. Once one has, only its name is awaited and nothing is left to give up.
    private var isPairing: Bool {
        store.linking == .linking && store.needsLink && (store.link.fingerprint == nil || store.wasRemoved)
    }

    private var isLinked: Bool { !store.needsLink && !store.isReplacing || stage?.route == "linked" }

    /// Replacing the PC did not work, and the one of before is back. It is said before Home returns.
    private var isKept: Bool {
        guard isLinked else { return false }
        return switch store.linking {
        case .expired, .failed: true
        default: false
        }
    }

    private var canGiveUp: Bool {
        if store.isReplacing || (isPairing && isSlow) { return true }
        return if case .waitingForPC = store.linking { !isLinked } else { false }
    }

    private var isBusy: Bool {
        if store.isReplacing { return true }
        return switch store.linking {
        case .linking, .waitingForPC: true
        default: false
        }
    }

    private var isCameraOff: Bool {
        if isLinked || isBusy { return false }
        return stage?.route == "camera" || (stage == nil && (camera == .denied || camera == .restricted))
    }

    private var canScan: Bool { !isLinked && !isBusy && !isAsking }

    /// A code came in as a link. The person did not point a camera at it, so it needs a yes.
    private var isAsking: Bool { router.incoming != nil && !isLinked && !isBusy }

    /// Pointing the camera at a code is the yes, unless it means leaving another PC.
    private func scanned(_ text: String) {
        if let question = LinkQuestion(text, current: store.link.fingerprint), question.replaces {
            router.incoming = question
        } else {
            remote.actions.link(with: text)
        }
    }

    private var finder: some View {
        GeometryReader { space in
            let center = CGPoint(x: space.size.width / 2, y: 298)
            let outline = RoundedRectangle(cornerRadius: 34, style: .continuous)
            Color.black.opacity(0.5)
                .mask {
                    ZStack {
                        Rectangle()
                        outline.frame(width: Self.hole, height: Self.hole).position(center).blendMode(.destinationOut)
                    }
                    .compositingGroup()
                }
            FinderEdge(closed: isLinked || isBusy ? 1 : 0)
                .stroke(isLinked && !isKept ? Ink.green : flashes ? Ink.red : .white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .frame(width: Self.hole, height: Self.hole)
                .position(center)
                .animated(Motion.snap, value: isLinked || isBusy)
        }
        .accessibilityHidden(true)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 18) {
            if isAsking {
                LinkQuestionView()
            } else {
            HStack(spacing: 12) {
                if isKept {
                    EmptyView()
                } else if isLinked {
                    Glyph(.check, size: 26).foregroundStyle(Ink.green)
                } else if isBusy {
                    ProgressView()
                }
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(Ink.label)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("linkTitle")
            }
            }
            if isCameraOff, !isAsking {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.action(.prominent))
            }
            if canGiveUp {
                Button("Cancel") { remote.actions.cancelLinking() }.buttonStyle(.action(.quiet))
            }
            if store.wasRemoved, !isLinked, !isAsking {
                ConfirmRow(title: "Erase chats from this iPhone", question: "Erase for good?", verb: "Erase", isEnabled: !isBusy) {
                    remote.actions.unlink()
                }
                .group("erase")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 26, leading: 22, bottom: 40, trailing: 22))
        .glassSurface(UnevenRoundedRectangle(topLeadingRadius: 38, bottomLeadingRadius: 56, bottomTrailingRadius: 56, topTrailingRadius: 38, style: .continuous))
        .padding(6)
        .animated(Motion.snap, value: title)
    }

    private var title: String {
        if isLinked, !isKept { return store.link.pcName.map { "Linked to \($0)" } ?? "Linked" }
        if isCameraOff { return "Camera is off" }
        switch store.linking {
        case .linking: return "Linking"
        case .waitingForPC(let words): return words
        case .expired: return "That code expired"
        case .noNetwork: return "No connection"
        case .failed(let words): return words
        case .scanning, .notAnApexCode:
            if store.wasRemoved { return "Removed on \(store.pcName)" }
            return "Scan the code on your PC"
        }
    }
}

/// Four corners that close into one outline.
private struct FinderEdge: Shape {
    var closed: CGFloat

    var animatableData: CGFloat {
        get { closed }
        set { closed = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 34
        let arm = 14 + (rect.width / 2 - radius - 14) * closed
        var path = Path()
        for corner in 0..<4 {
            var piece = Path()
            piece.move(to: CGPoint(x: rect.minX, y: rect.minY + radius + arm))
            piece.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
            piece.addArc(center: CGPoint(x: rect.minX + radius, y: rect.minY + radius), radius: radius, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            piece.addLine(to: CGPoint(x: rect.minX + radius + arm, y: rect.minY))
            let turn = CGAffineTransform(translationX: rect.midX, y: rect.midY)
                .rotated(by: CGFloat(corner) * .pi / 2)
                .translatedBy(x: -rect.midX, y: -rect.midY)
            path.addPath(piece.applying(turn))
        }
        return path
    }
}
