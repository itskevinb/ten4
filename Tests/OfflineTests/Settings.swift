import XCTest
@testable import Ten4

final class Settings: XCTestCase {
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
