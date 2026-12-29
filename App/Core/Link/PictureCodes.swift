import CoreImage
import ImageIO
import Vision

/// Finds the QR codes in a picture and gives back what they say. It judges none of it and starts nothing.
enum PictureCodes {
    /// More than this is no use for a code, and only costs memory.
    static let longestSide = 4_096
    /// A code this wide always lies whole in one of the pieces. A wider one is found in the whole picture.
    static let pieceSide = 640

    /// Nil when it is no picture. A code in a screenshot of another screen is small and soft, so without a `wanted` one
    /// the picture is searched again in enlarged pieces that overlap by half.
    static func texts(in data: Data, wanted: (String) -> Bool = { _ in true }) -> Set<String>? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longestSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let reader = Reader()
        var found = reader.read(picture)
        for piece in pieces(width: picture.width, height: picture.height) where !found.contains(where: wanted) {
            autoreleasepool {
                if let enlarged = enlarge(picture, piece) { found.formUnion(reader.read(enlarged)) }
            }
        }
        return found
    }

    static func pieces(width: Int, height: Int) -> [CGRect] {
        let side = max(pieceSide, max(width, height) / 5)
        func starts(_ length: Int) -> [Int] {
            length <= side ? [0] : Array(stride(from: 0, to: length - side, by: side / 2)) + [length - side]
        }
        return starts(height).flatMap { y in
            starts(width).map { x in CGRect(x: x, y: y, width: min(side, width), height: min(side, height)) }
        }
    }

    /// Grey, on white where the picture is clear.
    static func enlarge(_ picture: CGImage, _ piece: CGRect, by factor: CGFloat = 3) -> CGImage? {
        guard let crop = picture.cropping(to: piece) else { return nil }
        let size = CGSize(width: (piece.width * factor).rounded(), height: (piece.height * factor).rounded())
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    /// Two readers, because each finds codes that the other misses.
    struct Reader {
        private let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])

        func read(_ image: CGImage) -> Set<String> { withCoreImage(image).union(withVision(image)) }

        func withCoreImage(_ image: CGImage) -> Set<String> {
            let features = detector?.features(in: CIImage(cgImage: image)) ?? []
            return Set(features.compactMap { ($0 as? CIQRCodeFeature)?.messageString })
        }

        func withVision(_ image: CGImage) -> Set<String> {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try? VNImageRequestHandler(cgImage: image).perform([request])
            return Set((request.results ?? []).compactMap(\.payloadStringValue))
        }
    }
}
