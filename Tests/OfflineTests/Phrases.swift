import XCTest
@testable import Ten4

final class Phrases: XCTestCase {
    func testFixtures() throws {
        XCTAssertTrue(checkPhrases("test-phrases/fillers.tsv"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertFalse(checkPhrases(file.path))
        try Data("# empty".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertFalse(checkPhrases(file.path))
    }
}
