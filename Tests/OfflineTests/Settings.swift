import XCTest
@testable import Ten4

final class Settings: XCTestCase {
    func testRoute() async {
        let server = WebServer { _ in .json(["ok": true]) }
        var r = WebServer.Request(method: "GET", path: "/api/history", query: [:], headers: ["host": WebServer.host], body: Data())
        let denied = await server.route(r)
        XCTAssertEqual(denied.status, 403)
        r.path = "/api/session"
        r.method = "POST"
        r.headers["x-ten4"] = WebAccess.issue()
        let session = await server.route(r)
        XCTAssertEqual(try? JSONDecoder().decode([String:String].self, from: session.body)["token"], WebAccess.settings)
        let replay = await server.route(r)
        XCTAssertEqual(replay.status, 403)
    }

    func testAuthorization() {
        var request = WebServer.Request(method: "GET", path: "/api/history", query: [:],
                                        headers: ["host": WebServer.host], body: Data())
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
        let client = HomeAssistant(base: WebServer.origin, tokenFile: "", maxKelvin: 0,
                                   lights: [.init(id: "light.test", name: "test", area: nil, modes: [], fades: false)])
        XCTAssertNotNil(client.match("set test to 75%"))
        XCTAssertNil(client.match("set test to 7.5%"))
    }

    func testHistoryPages() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = Data()
        for i in 1...5 {
            let row = Record(mode: .dictate, outputMode: "local", mic: "", audioSeconds: 1, sttMs: i,
                             localText: String(repeating: "x", count: 40000),
                             speechModel: i == 5 ? SpeechModel.parakeetV3.rawValue : SpeechModel.parakeetV2.rawValue)
            data.append(try encoder.encode(row))
            data.append(10)
        }
        try data.write(to: file)
        let page = try Log.page(file, before: nil, limit: 2)
        let delta = try Log.page(file, before: nil, limit: 2000, since: page.before, fileID: page.fileID)
        XCTAssertEqual(delta.rows.map(\.sttMs), [5, 4])
        XCTAssertEqual(page.rows.map(\.sttMs), [5, 4])
        XCTAssertEqual(page.rows.compactMap(\.speechModel), ["parakeet-v3", "parakeet-v2"])
        XCTAssertEqual(try Log.page(file, before: page.before, limit: 3).rows.map(\.sttMs), [3, 2, 1])
    }

    func testHistory() throws {
        XCTAssertFalse(Config().keepFailedAudio)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("log.jsonl")
        let old = Data("{\"date\":\"2000-01-01T00:00:00Z\"}\nunknown\n".utf8)
        try old.write(to: log)
        try Log.maintain(in: dir, days: 0, delete: false)
        XCTAssertEqual(try Data(contentsOf: log), old)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: log.path)[.posixPermissions] as? Int, 0o600)
        try Log.maintain(in: dir, days: 1, delete: false)
        XCTAssertEqual(try Data(contentsOf: log), Data("unknown\n".utf8))
        try Log.maintain(in: dir, days: 0, delete: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
    }

    @MainActor func testLoginAndReload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let app = AppDelegate()
        app.settings = ConfigFile(url)
        try Data("{".utf8).write(to: url)
        XCTAssertThrowsError(try app.loadSettings { XCTFail() })
        let old = app.homeAssistant
        var cfg = Config()
        cfg.maxColorTempKelvin = 3300
        try JSONEncoder().encode(cfg).write(to: url)
        try app.reloadSettings()
        XCTAssertFalse(old === app.homeAssistant)
        XCTAssertEqual(app.homeAssistant.maxKelvin, 3300)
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
