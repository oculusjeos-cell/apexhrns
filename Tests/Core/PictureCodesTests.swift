import CoreImage
import Testing
import UIKit
import Vision
@testable import ApexHRNS

/// Pictures with invented codes, made here.
enum Drawn {
    /// As long as a real one: about 60 squares wide.
    static func link(name: String = "Studio", key: String = "Q", expires: Int = 1_900_000_000, version: Int = 1) -> String {
        "apexhrns:link?v=\(version)&r=https%3A%2F%2Frelay.example.com&b=" + String(repeating: "ab", count: 32)
            + "&s=" + Data((0..<32).map { UInt8($0 * 7) }).base64URL + "&e=\(expires)&n=\(name)&f=" + String(repeating: key, count: 42) + "A"
    }

    static func code(_ text: String) -> CGImage {
        let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(text.utf8), "inputCorrectionLevel": "M"])!
        let image = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext().createCGImage(image, from: image.extent)!
    }

    /// A phone's screenshot full of small things, with the codes somewhere in it, `width` pixels wide each.
    static func screenshot(_ texts: [String], width: CGFloat, size: CGSize = CGSize(width: 1_206, height: 2_622)) -> UIImage {
        render(size) { context in
            UIColor(white: 0.16, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for row in 0..<Int(size.height / 23) {
                for column in 0..<Int(size.width / 31) where (row * 7 + column * 5) % 4 != 0 {
                    UIColor(white: 0.4 + CGFloat((row + column) % 5) / 10, alpha: 1).setFill()
                    context.fill(CGRect(x: column * 31, y: row * 23, width: 9 + (row * column) % 19, height: 11))
                }
            }
            for (index, text) in texts.enumerated() {
                let place = CGRect(x: size.width * 0.31 + 0.4, y: size.height * 0.23 + 0.7 + CGFloat(index) * (width * 1.3 + 40), width: width, height: width)
                UIColor.white.setFill()
                context.fill(place.insetBy(dx: -width * 0.06, dy: -width * 0.06))
                context.cgContext.interpolationQuality = .high
                UIImage(cgImage: code(text)).draw(in: place)
            }
        }
    }

    /// Made smaller and larger again, as on its way through a remote desktop and a messenger.
    static func soft(_ image: UIImage, _ scale: CGFloat) -> UIImage {
        let small = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let less = render(small) { _ in image.draw(in: CGRect(origin: .zero, size: small)) }
        return render(image.size) { _ in less.draw(in: CGRect(origin: .zero, size: image.size)) }
    }

    private static func render(_ size: CGSize, _ draw: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image(actions: draw)
    }
}

@Suite("Codes in pictures")
struct PictureCodesTests {
    @Test(arguments: [110, 130, 150, 180, 210, 240, 300] as [CGFloat])
    func probe(width: CGFloat) {
        let text = Drawn.link()
        let reader = PictureCodes.Reader()
        for scale in [1, 0.8, 0.66, 0.5, 0.4] as [CGFloat] {
            let sharp = Drawn.screenshot([text], width: width)
            let image = scale == 1 ? sharp : Drawn.soft(sharp, scale)
            let data = scale == 1 ? image.pngData()! : image.jpegData(compressionQuality: 0.3)!
            let picture = UIImage(data: data)!.cgImage!
            var line = "whole \(reader.withCoreImage(picture).count)"
            let place = CGRect(x: 320, y: 320, width: 640, height: 640)
            var time = 0.0
            for factor in [1, 1.5, 2, 3, 4] as [CGFloat] {
                let piece = PictureCodes.enlarge(picture, place, by: factor)!
                let start = Date.now
                line += " x\(factor) \(reader.withCoreImage(piece).count)"
                time = Date.now.timeIntervalSince(start)
                if scale == 1, width == 180 {
                    let start = Date.now
                    let vision = reader.withVision(piece).count
                    print("PROBE: error: time x\(factor) core \(Int(time * 1_000)) vision \(Int(Date.now.timeIntervalSince(start) * 1_000)) found \(vision)")
                }
            }
            print("PROBE: error: \(Int(width)) \(scale) \(line)")
        }
    }

    @Test func visionError() {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(cgImage: Drawn.code(Drawn.link())).perform([request])
            print("PROBE: error: vision \(request.results?.count ?? -1) revision \(request.revision) of \(VNDetectBarcodesRequest.supportedRevisions)")
        } catch { print("PROBE: error: vision threw \((error as NSError).domain) \((error as NSError).code)") }
    }
}
