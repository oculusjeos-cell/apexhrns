import CoreImage
import Testing
import UIKit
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
    @Test func probe() {
        let text = Drawn.link()
        print("PROBE: error: modules \(Drawn.code(text).width / 8) length \(text.count)")
        let reader = PictureCodes.Reader()
        func mark(_ found: Set<String>) -> String { found.contains(text) ? "1" : "0" }
        for width in [110, 130, 150, 180, 210, 240, 300, 400] as [CGFloat] {
            for scale in [1, 0.8, 0.66, 0.5] as [CGFloat] {
                let sharp = Drawn.screenshot([text], width: width)
                let image = scale == 1 ? sharp : Drawn.soft(sharp, scale)
                let data = scale == 1 ? image.pngData()! : image.jpegData(compressionQuality: 0.3)!
                let picture = UIImage(data: data)!.cgImage!
                var line = "whole \(mark(reader.withCoreImage(picture)))\(mark(reader.withVision(picture)))"
                for factor in [2, 3, 4] as [CGFloat] {
                    let pieces = PictureCodes.pieces(width: picture.width, height: picture.height).compactMap { PictureCodes.enlarge(picture, $0, by: factor) }
                    let core = pieces.reduce(into: Set<String>()) { $0.formUnion(reader.withCoreImage($1)) }
                    let vision = pieces.reduce(into: Set<String>()) { $0.formUnion(reader.withVision($1)) }
                    line += " x\(Int(factor)) \(mark(core))\(mark(vision))"
                }
                let start = Date.now
                let all = mark(PictureCodes.texts(in: data) ?? [])
                print("PROBE: error: \(Int(width)) \(scale) \(line) all \(all) \(Int(Date.now.timeIntervalSince(start) * 1_000))ms")
            }
        }
        let start = Date.now
        _ = PictureCodes.texts(in: Drawn.screenshot([], width: 1).pngData()!)
        print("PROBE: error: nothing \(Int(Date.now.timeIntervalSince(start) * 1_000))ms")
    }
}
