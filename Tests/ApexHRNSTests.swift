import XCTest
@testable import ApexHRNS

final class ApexHRNSTests: XCTestCase {
    func testTitleIsSet() {
        XCTAssertFalse(ContentView.title.isEmpty)
    }

    func testBothExtensionsShipInsideTheApp() throws {
        let folder = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let found = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "appex" }
            .compactMap { Bundle(url: $0) }
            .map { bundle -> String in
                let point = bundle.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
                return "\(bundle.bundleIdentifier ?? "") \(point?["NSExtensionPointIdentifier"] as? String ?? "")"
            }
        XCTAssertEqual(found.sorted(), ["com.apexhrns.app.live com.apple.widgetkit-extension",
                                        "com.apexhrns.app.notify com.apple.usernotifications.service"])
    }

    func testLiveActivityStateDecodesFromAPushPayload() throws {
        let state = try JSONDecoder().decode(RunActivity.ContentState.self, from: Data(#"{"state":"Working","count":0}"#.utf8))
        XCTAssertEqual(state, .init(state: "Working", count: 0))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool, true)
    }
}
