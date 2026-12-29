import XCTest
@testable import ApexHRNS

final class ApexHRNSTests: XCTestCase {
    func testTitleIsSet() {
        XCTAssertFalse(ContentView.title.isEmpty)
    }
}
