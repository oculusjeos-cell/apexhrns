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
        func decode(_ json: String) throws -> RunActivity.ContentState {
            try JSONDecoder().decode(RunActivity.ContentState.self, from: Data(json.utf8))
        }
        let state = try decode(#"{"waiting":1,"working":2,"helpers":7,"deadline":1767000000,"lifetime":60,"canDeny":true,"pcReachable":true}"#)
        XCTAssertEqual(state, .init(waiting: 1, working: 2, helpers: 7, deadline: 1_767_000_000, lifetime: 60, canDeny: true, pcReachable: true))
        let short = try decode(#"{"waiting":0,"working":1,"helpers":0,"canDeny":false,"pcReachable":true,"later":[1]}"#)
        XCTAssertNil(short.deadline)
        XCTAssertNil(short.lifetime)
        XCTAssertThrowsError(try decode(#"{"waiting":"1","working":2,"helpers":7,"canDeny":true,"pcReachable":true}"#))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool, true)
    }
}
