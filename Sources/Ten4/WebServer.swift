import Foundation
import Network

/// Tiny HTTP/1.1 server for the settings + history page. Loopback only.
/// Its mutable state is touched only on `queue`.
final class WebServer: @unchecked Sendable {
    static let port: UInt16 = 47823
    static let host = IPv4Address.loopback.rawValue.map(String.init).joined(separator: ".") + ":\(port)"
    static let origin = "http://" + host

    struct Request {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String] // lowercased keys
        var body: Data
    }

    struct Response {
        var status: Int
        var contentType: String
        var body: Data

        static func json<T: Encodable>(_ value: T, status: Int = 200) -> Response {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            return Response(status: status, contentType: "application/json", body: (try? enc.encode(value)) ?? Data("{}".utf8))
        }

        static func error(_ status: Int, _ message: String) -> Response {
            .json(["error": message], status: status)
        }
    }

    private(set) var ready = false
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "ten4.web")
    private let handler: (Request) async -> Response
    private static let maxRequest = 1 << 20
    private static let maxConnections = 16
    private var live = Set<ObjectIdentifier>() // touched only on `queue`

    enum Parsed { case incomplete, bad(String), ok(Request) }

    init(handler: @escaping (Request) async -> Response) { self.handler = handler }

    func route(_ req: Request) async -> Response {
        guard WebAccess.allows(req) else { return .error(403, "Reopen settings from the Ten4 menu") }
        if req.path == "/api/session" { return .json(["token": WebAccess.settings]) }
        return await handler(req)
    }

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = false
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                if case .ready = state { self?.ready = true } else { self?.ready = false }
            }
        }
        l.start(queue: queue)
        listener = l
    }

    private func accept(_ c: NWConnection) {
        // Belt and braces: only loopback peers.
        if case .hostPort(let host, _) = c.endpoint {
            let h = "\(host)"
            guard h == "127.0.0.1" || h == "::1" || h.hasPrefix("127.") else { c.cancel(); return }
        }
        guard live.count < Self.maxConnections else { c.cancel(); return }
        let id = ObjectIdentifier(c)
        live.insert(id)
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: self?.live.remove(id)
            default: break
            }
        }
        c.start(queue: queue)
        // Nobody gets to hold a connection open by trickling bytes.
        queue.asyncAfter(deadline: .now() + 10) { [weak c] in c?.cancel() }
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if error != nil { c.cancel(); return }
            if buf.count > Self.maxRequest { self.respond(c, .error(400, "request too large")); return }
            switch Self.parse(buf) {
            case .ok(let req):
                // Async so the Home Assistant proxy can wait on HA without blocking other requests.
                Task {
                    let r = await self.route(req)
                    self.queue.async { self.respond(c, r) }
                }
            case .bad(let why): self.respond(c, .error(400, why))
            case .incomplete: if done { c.cancel() } else { self.receive(c, buffer: buf) }
            }
        }
    }

    /// `.incomplete` until the headers and the full Content-Length body have arrived.
    static func parse(_ buf: Data) -> Parsed {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else { return .incomplete }
        let head = String(decoding: buf[..<sep.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2, start[1].hasPrefix("/") else { return .bad("bad request line") }
        var headers: [String: String] = [:]
        for line in lines {
            guard let i = line.firstIndex(of: ":") else { continue }
            let name = line[..<i].lowercased()
            guard !name.contains(where: { $0.isWhitespace }), headers[name] == nil else { return .bad("ambiguous header") }
            headers[name] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .bad("chunked bodies not supported") }
        guard let length = Int(headers["content-length"] ?? "0"), (0...maxRequest).contains(length) else {
            return .bad("bad Content-Length")
        }
        let body = buf[sep.upperBound...]
        guard body.count >= length else { return .incomplete }

        let target = String(start[1])
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return .ok(Request(method: String(start[0]), path: comps?.path ?? target, query: query,
                           headers: headers, body: Data(body.prefix(length))))
    }

    private func respond(_ c: NWConnection, _ r: Response) {
        let reason = [200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 409: "Conflict", 502: "Bad Gateway"][r.status] ?? "Error"
        var head = "HTTP/1.1 \(r.status) \(reason)\r\n"
        head += "Content-Type: \(r.contentType)\r\n"
        head += "Content-Length: \(r.body.count)\r\n"
        head += "Content-Security-Policy: frame-ancestors 'none'; base-uri 'none'; connect-src 'self'\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(r.body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}

enum WebAccess {
    static let settings = UUID().uuidString + UUID().uuidString
    static let proxy = UUID().uuidString + UUID().uuidString

    private static let lock = NSLock()
    private static var codes: [String: DispatchTime] = [:]

    static func issue() -> String {
        lock.withLock {
            codes = codes.filter { $0.value > .now() }
            let code = UUID().uuidString
            codes[code] = .now() + 60
            return code
        }
    }

    static func allows(_ req: WebServer.Request) -> Bool {
        let host = WebServer.host
        guard req.headers["host"] == host else { return false }
        if let origin = req.headers["origin"], origin != WebServer.origin { return false }
        if req.path == "/api/session" {
            guard req.method == "POST", let code = req.headers["x-ten4"] else { return false }
            return lock.withLock { codes.removeValue(forKey: code).map { $0 > .now() } ?? false }
        }
        if req.path == "/" && req.method == "GET" { return true }
        return req.headers["x-ten4"] == (req.path.hasPrefix("/api/ha/") ? proxy : settings)
    }

    static func redacted(_ text: String) -> String {
        text.replacingOccurrences(of: proxy, with: "[private]").replacingOccurrences(of: settings, with: "[private]")
    }
}
