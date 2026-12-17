import XCTest
@testable import Ten4

final class DeliveryTests: XCTestCase {
    func testFocus() {
        let target = Target(pid: 1, window: 2, control: 3)
        XCTAssertFalse(target.matches(.init(pid: 2)))
        XCTAssertFalse(target.matches(.init(pid: 1, window: 4)))
        XCTAssertFalse(target.matches(.init(pid: 1, window: 2, control: 5)))
        XCTAssertTrue(target.matches(.init(pid: 1, window: 2)))
        XCTAssertTrue(target.matches(.init(pid: 1)))
    }

    func testClipboard() {
        var lease = ClipboardLease<String>()
        lease.own(1, original: "")
        XCTAssertEqual(lease.original(1) { "temporary" }, "")
        XCTAssertEqual(lease.original(2) { "new copy" }, "new copy")
        XCTAssertNil(lease.take(2))
        lease.own(3, original: "")
        XCTAssertEqual(lease.take(3), "")
        XCTAssertNil(lease.take(3))
    }
}
