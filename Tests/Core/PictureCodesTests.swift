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
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func read(_ image: UIImage) -> PhotoCode { PhotoCode.read(image.pngData(), now: now) }

    @Test(arguments: [110, 180, 300] as [CGFloat])
    func aSmallCodeInAScreenshotIsRead(width: CGFloat) {
        #expect(read(Drawn.screenshot([Drawn.link()], width: width)) == .code(Drawn.link()))
    }

    /// The smallest that is read after a picture lost half, or a third, of its sharpness and was pressed hard.
    @Test(arguments: [(180, 0.5), (150, 0.66), (240, 0.4)] as [(CGFloat, CGFloat)])
    func aSoftCodeInAPressedScreenshotIsRead(width: CGFloat, scale: CGFloat) {
        let data = Drawn.soft(Drawn.screenshot([Drawn.link()], width: width), scale).jpegData(compressionQuality: 0.3)
        #expect(PhotoCode.read(data, now: now) == .code(Drawn.link()))
    }

    @Test func aCodeTooSoftToReadSaysSo() {
        let data = Drawn.soft(Drawn.screenshot([Drawn.link()], width: 110), 0.4).jpegData(compressionQuality: 0.3)
        #expect(PhotoCode.read(data, now: now) == .unreadable)
    }

    @Test func noCodeAndNoPicture() {
        #expect(read(Drawn.screenshot([], width: 0)) == .unreadable)
        #expect(PhotoCode.read(Data("not a picture".utf8), now: now) == .unreadable)
        #expect(PhotoCode.read(Data(), now: now) == .unreadable)
        #expect(PhotoCode.read(nil, now: now) == .unreadable)
    }

    @Test func aForeignCodeIsIgnored() {
        let foreign = "https://example.com/menu"
        #expect(read(Drawn.screenshot([foreign], width: 300)) == .notApex)
        #expect(read(Drawn.screenshot([foreign, Drawn.link()], width: 300)) == .code(Drawn.link()))
    }

    @Test func aCodeThatOnlyLooksLikeOursIsNone() {
        #expect(read(Drawn.screenshot(["apexhrns:link?v=1&n=Studio"], width: 300)) == .notApex)
    }

    @Test func severalAreNotGuessedBetween() {
        #expect(read(Drawn.screenshot([Drawn.link(), Drawn.link(name: "Attic", key: "g")], width: 300)) == .several)
        #expect(read(Drawn.screenshot([Drawn.link(), Drawn.link()], width: 300)) == .code(Drawn.link()), "the same one twice")
    }

    @Test func anExpiredCodeIsSaidBeforeTrying() {
        #expect(read(Drawn.screenshot([Drawn.link(expires: 1_799_999_999)], width: 300)) == .expired)
    }

    @Test func aCodeOfALaterApexAsksForAnUpdate() {
        #expect(read(Drawn.screenshot([Drawn.link(version: 2)], width: 300)) == .newerVersion)
    }
}
