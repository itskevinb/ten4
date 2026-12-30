import XCTest
import FluidAudio
@testable import Ten4

final class ModelTests: XCTestCase {
    func testPinSetup() async {
        do {
            try await Transcriber().load(fetch: { _ in
                XCTAssertEqual(ModelRegistry.revisionOverrides, Transcriber.revisions)
                throw Ten4Error.notReady
            })
            XCTFail()
        } catch {}
    }

    func testCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("model")
        let read = { (url: URL) in try String(contentsOf: url, encoding: .utf8) }
        _ = try await Transcriber.cached(at: cache, local: read) {
            try "good".write(to: $0, atomically: true, encoding: .utf8)
        }
        let stale = root.appendingPathComponent(".ten4-download-stale")
        let foreign = root.appendingPathComponent(".ten4-download-unmarked")
        for dir in [stale, foreign] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data().write(to: stale.appendingPathComponent(".owner"))
        let other = root.appendingPathComponent("second")
        _ = try await Transcriber.cached(at: other, local: read) { stage in
            try "active".write(to: stage, atomically: true, encoding: .utf8)
            _ = try await Transcriber.cached(at: cache, local: read) { _ in XCTFail() }
            XCTAssertEqual(try read(stage), "active")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
        let result = try await Transcriber.cached(at: cache, local: read) { _ in XCTFail() }
        XCTAssertEqual(result, "good")
        do {
            _ = try await Transcriber.cached(at: cache, local: { _ -> String in throw Ten4Error.notReady }) {
                try "unexpected".write(to: $0, atomically: true, encoding: .utf8)
            }
            XCTFail()
        } catch {}
        XCTAssertEqual(try read(cache), "good")
    }
}
