import AppKit
import XCTest
@testable import Ten4

final class UnreadableFormat: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {}
}

final class PrivatePasteboardTests: XCTestCase {
    typealias Format = NSPasteboard.PasteboardType

    @MainActor func testItemRoundTrips() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paster = Paster()
        paster.board = board
        var restore: DispatchWorkItem?
        paster.schedule = { restore = $0 }
        var posts = 0
        paster.post = { pid in
            XCTAssertEqual(pid, 7)
            XCTAssertEqual(board.string(forType: .string), "replacement")
            posts += 1
            return true
        }
        func payload() throws -> [[Format: Data]] {
            try (board.pasteboardItems ?? []).map { item in
                var data = [Format: Data]()
                for type in item.types { data[type] = try XCTUnwrap(item.data(forType: type)) }
                return data
            }
        }

        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 4, bitsPerPixel: 32))
        let pixel = try XCTUnwrap(bitmap.bitmapData)
        for i in 0..<4 { pixel[i] = 255 }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let tiff = try XCTUnwrap(bitmap.tiffRepresentation)
        let text = Data("original".utf8)
        let fixtures: [[[Format: Data]]] = [
            [], [[.string: text]], [[.rtf: Data(#"{\rtf1 original}"#.utf8), .string: text]],
            [[.html: Data("<b>original</b>".utf8), .string: text]],
            [[.URL: Data("https://example.invalid/path".utf8)]],
            [[.fileURL: Data("file:///synthetic/sample.txt".utf8)]],
            [[.png: png]], [[.tiff: tiff]], [[.pdf: Data("%PDF-1.4\n%%EOF".utf8)]],
            [[.string: text, .png: png, Format("org.example.binary"): Data([0, 255])]],
            [[.string: text], [.string: Data("other".utf8), .tiff: tiff]]
        ]
        for (index, fixture) in fixtures.enumerated() {
            board.clearContents()
            if !fixture.isEmpty {
                let items = fixture.map { formats in
                    let item = NSPasteboardItem()
                    for (type, data) in formats { XCTAssertTrue(item.setData(data, forType: type)) }
                    return item
                }
                XCTAssertTrue(board.writeObjects(items))
            }
            let original = try payload()
            XCTAssertEqual(original.count, fixture.count)
            let formats = Set(board.types ?? [])
            restore = nil
            XCTAssertEqual(paster.paste("replacement", pid: 7) { true }, .attempted, "fixture \(index)")
            XCTAssertEqual(posts, index + 1)
            try XCTUnwrap(restore).perform()
            XCTAssertEqual(try payload(), original, "fixture \(index)")
            XCTAssertEqual(Set(board.types ?? []), formats)
        }
    }

    @MainActor func testDeclinedDataAndInterveningCopies() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paster = Paster()
        paster.board = board
        var posts = 0
        paster.post = { _ in posts += 1; return true }
        var restore: DispatchWorkItem?
        paster.schedule = { restore = $0 }
        let provider = UnreadableFormat()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString("keep", forType: .string))
        XCTAssertTrue(item.setDataProvider(provider, forTypes: [Format("org.example.missing")]))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        let before = board.changeCount
        withExtendedLifetime(provider) {
            XCTAssertEqual(paster.paste("text", pid: 7) { true }, .unreadable)
        }
        XCTAssertEqual(board.changeCount, before)
        XCTAssertEqual(board.string(forType: .string), "keep")
        XCTAssertEqual(posts, 0)
        for at in [2, 3, 4] {
            board.clearContents()
            board.setString("original", forType: .string)
            var checks = 0
            let delivery = paster.paste("text", pid: 7) {
                checks += 1
                if checks == at {
                    board.clearContents()
                    board.setString("new", forType: .string)
                }
                return true
            }
            if at == 4 {
                XCTAssertEqual(delivery, .attempted)
                board.clearContents()
                board.setString("new", forType: .string)
                restore?.perform()
            } else { XCTAssertEqual(delivery, .failed) }
            XCTAssertEqual(board.string(forType: .string), "new")
        }
        XCTAssertEqual(posts, 1)
    }
}
