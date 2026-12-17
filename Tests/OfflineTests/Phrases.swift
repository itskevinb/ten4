import XCTest
@testable import Ten4

final class Phrases: XCTestCase {
    func testModelPins() {
        XCTAssertEqual(Transcriber.revisions.count, SpeechModel.allCases.count)
        XCTAssertTrue(Transcriber.revisions.values.allSatisfy { $0.count == 40 && $0.allSatisfy(\.isHexDigit) })
    }

    func testWake() throws {
        for row in try String(contentsOfFile: "test-phrases/wake.tsv", encoding: .utf8).split(separator: "\n") {
            let parts = row.components(separatedBy: "\t")
            let request = Wake.wakeRequest(parts[0]) ?? "-"
            XCTAssertEqual(Wake.isCancel(request) ? "CANCEL" : request, parts[1], parts[0])
        }
    }

    func testFixtures() throws {
        XCTAssertTrue(checkPhrases("test-phrases/fillers.tsv"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertFalse(checkPhrases(file.path))
        try Data("# empty".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertFalse(checkPhrases(file.path))
    }
}
