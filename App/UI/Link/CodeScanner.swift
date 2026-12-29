import SwiftUI
import VisionKit

/// The live camera, looking for QR codes only.
struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        guard DataScannerViewController.isSupported else { return UIViewController() }
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false, isPinchToZoomEnabled: true, isGuidanceEnabled: false, isHighlightingEnabled: false
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.found = found
        if let scanner = controller as? DataScannerViewController, !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        (controller as? DataScannerViewController)?.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        private var last: (code: String, date: Date)?

        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) { read(items) }
        func dataScanner(_: DataScannerViewController, didUpdate items: [RecognizedItem], allItems: [RecognizedItem]) { read(items) }

        /// The same code in view counts once every few seconds, not once a frame.
        private func read(_ items: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard let text = code.payloadStringValue else { continue }
                if let last, last.code == text, last.date.timeIntervalSinceNow > -4 { return }
                last = (text, .now)
                found(text)
                return
            }
        }
    }
}
