import XCTest
@testable import Ten4

final class Settings: XCTestCase {
    func testAuthorization() {
        var request = WebServer.Request(method: "GET", path: "/api/history", query: [:],
                                        headers: ["host": "127.0.0.1:\(WebServer.port)"], body: Data())
        XCTAssertFalse(WebAccess.allows(request))
        request.headers["x-ten4"] = WebAccess.settings
        XCTAssertTrue(WebAccess.allows(request))
        request.path = "/api/ha/states"
        XCTAssertFalse(WebAccess.allows(request))
        request.headers["x-ten4"] = WebAccess.proxy
        XCTAssertTrue(WebAccess.allows(request))
        request.headers["origin"] = "null"
        XCTAssertFalse(WebAccess.allows(request))
        XCTAssertEqual(WebAccess.redacted(WebAccess.proxy), "[private]")
        if case .bad = WebServer.parse(Data("GET / HTTP/1.1\r\nHost: a\r\nhost: b\r\n\r\n".utf8)) {} else { XCTFail() }
    }

    func testHomeSettings() {
        var config = Config()
        config.maxColorTempKelvin = 3000
        let ha = HomeAssistant(config)
        XCTAssertFalse(ha.isEnabled)
        XCTAssertEqual(ha.maxKelvin, 3000)
        XCTAssertTrue(HomeAssistant.hasDecimal("set light to 7.5%"))
        XCTAssertTrue(HomeAssistant.hasDecimal("7,5%"))
        XCTAssertFalse(HomeAssistant.hasDecimal("75%."))
    }

    func testPreservation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ConfigFile(url)
        XCTAssertEqual(try store.read().outputMode, .local)
        try Data("{}".utf8).write(to: url)
        XCTAssertEqual(try store.read().outputMode, .compare)
        let broken = Data(#"{"outputMode":"local","sounds":"false"}"#.utf8)
        try broken.write(to: url)
        XCTAssertThrowsError(try store.read())
        XCTAssertThrowsError(try store.save(Config()))
        XCTAssertEqual(try Data(contentsOf: url), broken)
    }
}
