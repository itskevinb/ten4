import Foundation

/// Light commands straight to Home Assistant's REST API, no Claude: "turn off the porch lights",
/// "set the office to 40%", "make the living room red". Anything it can't match exactly
/// (unknown name, two equally good matches, other devices) goes to Claude instead.
final class HomeAssistant: @unchecked Sendable {
    struct Light {
        let id: String
        let name: String
        let area: String?
        let modes: [String]
        let fades: Bool       // supports `transition`, so `run` can make it jump
        var hasColor: Bool { modes.contains { ["rgb", "rgbw", "rgbww", "xy", "hs"].contains($0) } }
        var hasTemperature: Bool { modes.contains("color_temp") || hasColor }
    }

    struct Command {
        let label: String     // "Office lights off"
        let service: String   // "turn_off"
        let body: [String: Any]
    }

    private let lock = NSLock()
    private var lights: [Light] = []
    private var lastRefresh: Date?
    /// nil when homeAssistantURL is empty or not a URL: every Home Assistant feature is then off.
    private let base: URL?
    private let tokenFile: String
    /// Colour temperatures are never set cooler (higher) than this; 0 = no cap.
    let maxKelvin: Int

    convenience init(_ config: Config) {
        self.init(base: config.homeAssistantURL, tokenFile: config.homeAssistantTokenFile, maxKelvin: config.maxColorTempKelvin)
    }

    init(base: String, tokenFile: String, maxKelvin: Int, lights: [Light] = []) {
        self.lights = lights
        let trimmed = base.trimmingCharacters(in: .whitespaces)
        self.base = trimmed.isEmpty ? nil : URL(string: trimmed).flatMap { $0.scheme == nil || $0.host == nil ? nil : $0 }
        self.tokenFile = (tokenFile as NSString).expandingTildeInPath
        self.maxKelvin = max(maxKelvin, 0)
    }

    var isEnabled: Bool { base != nil }

    var lightCount: Int { lock.lock(); defer { lock.unlock() }; return lights.count }

    // MARK: Lights list

    /// Every light with its area, fetched with one template call. Cheap; refreshed every 10 min.
    func refresh() async throws {
        // area_name(entity) throws for lights without a registry entry, so map areas the other
        // way round: each area's light entities.
        let template = """
        {%- set ns = namespace(lights=[], areas={}) -%}
        {%- for e in states.light | map(attribute='entity_id') -%}
        {%- set ns.lights = ns.lights + [{'id': e, 'name': state_attr(e, 'friendly_name') or e,
            'modes': (state_attr(e, 'supported_color_modes') or []) | map('string') | list,
            'fades': ((state_attr(e, 'supported_features') or 0) | bitwise_and(32)) > 0}] -%}
        {%- endfor -%}
        {%- for a in areas() -%}
        {%- set ids = area_entities(a) | select('match', 'light\\.') | list -%}
        {%- if ids -%}{%- set ns.areas = dict(ns.areas, **{area_name(a): ids}) -%}{%- endif -%}
        {%- endfor -%}
        {{ {'lights': ns.lights, 'areas': ns.areas} | tojson }}
        """
        struct Raw: Decodable { let lights: [RawLight]; let areas: [String: [String]] }
        struct RawLight: Decodable { let id: String; let name: String; let modes: [String]; let fades: Bool }
        let raw = try JSONDecoder().decode(Raw.self, from: try await request("api/template", body: ["template": template]))
        var areaOf: [String: String] = [:]
        for (area, ids) in raw.areas { for id in ids { areaOf[id] = area } }
        let list = raw.lights.map { Light(id: $0.id, name: $0.name, area: areaOf[$0.id], modes: $0.modes, fades: $0.fades) }
        lock.withLock { lights = list; lastRefresh = Date() }
    }

    func refreshIfStale() async {
        guard isEnabled else { return }
        let stale = lock.withLock { lastRefresh.map { Date().timeIntervalSince($0) > 600 } ?? true }
        if stale { try? await refresh() }
    }

    // MARK: Parsing

    private static let colors = ["red", "orange", "yellow", "green", "blue", "purple", "pink", "violet",
                                 "magenta", "cyan", "teal", "turquoise", "indigo", "gold", "lime", "amber"]

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: "^" + p + "$") }
    private static let onOff = [re(#"(?:turn|switch|shut) (on|off) (?:the )?(.+)"#),
                                re(#"(?:turn|switch|shut) (?:the )?(.+?) (on|off)"#),
                                re(#"(?:the )?(.+?) (on|off)"#)]
    /// Parakeet writes levels as digits or words ("fifty percent", "twenty-five"), so both are accepted.
    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                               "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                               "eighteen", "nineteen"]
    private static let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    private static let level = #"(\d{1,3}|half|full|(?:a |one )?hundred|(?:"# + tens.joined(separator: "|")
        + #")(?:[ -](?:"# + ones[1...9].joined(separator: "|") + #"))?|"# + ones.joined(separator: "|") + ")"
    private static let setLevel = re(#"(?:set|dim|bring|put|turn|make) (?:the )?(.+?) (?:to|at) "# + level + #"(?: ?%| percent)?"#)
    private static let bareLevel = re(#"(?:the )?(.+?) (?:to |at )?"# + level + #"(?: ?%| percent)"#)
    private static let step = re(#"(dim|brighten|lower|raise) (?:the )?(.+?)(?: a bit| a little)?"#)
    private static let tone = re(#"(?:make|set|turn) (?:the )?(.+?) (?:to )?(warm|warmer|white|cool|cooler|daylight)"#)
    private static let color = re(#"(?:make|set|turn) (?:the )?(.+?) (?:to )?("# + colors.joined(separator: "|") + ")")

    static func hasDecimal(_ text: String) -> Bool {
        text.range(of: #"\d[.,]\d"#, options: .regularExpression) != nil
    }

    func match(_ request: String) -> Command? {
        guard isEnabled, !Self.hasDecimal(request) else { return nil }
        var text = request.lowercased()
            .replacingOccurrences(of: #"[.,!?]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        for prefix in ["can you ", "could you ", "please ", "go ahead and "] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasSuffix(" please") { text.removeLast(" please".count) }
        let ns = text as NSString
        func groups(_ r: NSRegularExpression) -> [String]? {
            guard let m = r.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return (1..<m.numberOfRanges).map { ns.substring(with: m.range(at: $0)) }
        }

        if let g = groups(Self.setLevel) ?? groups(Self.bareLevel), let pct = Self.number(g[1]), (0...100).contains(pct),
           let t = resolve(g[0]) {
            if pct == 0 { return Command(label: "\(t.label) off", service: "turn_off", body: ["entity_id": t.ids]) }
            return Command(label: "\(t.label) \(pct)%", service: "turn_on", body: ["entity_id": t.ids, "brightness_pct": pct])
        }
        if let g = groups(Self.color), let t = resolve(g[0], need: \.hasColor) {
            return Command(label: "\(t.label) \(g[1])", service: "turn_on", body: ["entity_id": t.ids, "color_name": g[1]])
        }
        if let g = groups(Self.tone), let t = resolve(g[0], need: \.hasTemperature) {
            let asked = g[1].hasPrefix("warm") ? 2700 : g[1] == "white" ? 4000 : g[1] == "daylight" ? 6500 : 5000
            let kelvin = maxKelvin > 0 ? min(asked, maxKelvin) : asked
            return Command(label: "\(t.label) \(kelvin) K", service: "turn_on",
                           body: ["entity_id": t.ids, "color_temp_kelvin": kelvin])
        }
        if let g = groups(Self.step), let t = resolve(g[1]) {
            let down = g[0] == "dim" || g[0] == "lower"
            return Command(label: "\(t.label) \(down ? "dimmer" : "brighter")", service: "turn_on",
                           body: ["entity_id": t.ids, "brightness_step_pct": down ? -25 : 25])
        }
        for r in Self.onOff {
            guard let g = groups(r) else { continue }
            let (state, target) = r === Self.onOff[0] ? (g[0], g[1]) : (g[1], g[0])
            if let t = resolve(target) {
                return Command(label: "\(t.label) \(state)", service: "turn_\(state)", body: ["entity_id": t.ids])
            }
        }
        return nil
    }

    /// "50", "fifty", "fifty-five", "a hundred", "half", "full".
    private static func number(_ s: String) -> Int? {
        if let n = Int(s) { return n }
        switch s {
        case "half": return 50
        case "full", "hundred", "a hundred", "one hundred": return 100
        default: break
        }
        let parts = s.split { $0 == " " || $0 == "-" }.map(String.init)
        if parts.count == 1, let n = ones.firstIndex(of: parts[0]) { return n }
        guard let t = tens.firstIndex(of: parts[0]) else { return nil }
        let unit = parts.count == 2 ? ones.firstIndex(of: parts[1]) ?? 0 : 0
        return (t + 2) * 10 + unit
    }

    // MARK: Names → lights

    private struct Target { let ids: [String]; let label: String }

    private static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "office lights", "the desk lamp", "bedroom", "all the lights". Exact names beat partial
    /// ones; saying "lights" (plural) prefers a room over a single light with the same name.
    /// "the lights in the living room" / "the living room's lights" → "living room lights".
    private static let lightsIn = try! NSRegularExpression(
        pattern: #"^(?:all )?(?:of )?(?:the )?(lights?|lamps?) (?:in|on|at|for) (?:the )?(.+)$"#)
    private static let possessive = try! NSRegularExpression(pattern: #"^(?:the )?(.+?)'s (lights?|lamps?)$"#)

    private func resolve(_ phrase: String, need: KeyPath<Light, Bool>? = nil) -> Target? {
        var phrase = phrase.replacingOccurrences(of: "-", with: " ")
        let ns = phrase as NSString
        let whole = NSRange(location: 0, length: ns.length)
        if let m = Self.lightsIn.firstMatch(in: phrase, range: whole) {
            phrase = ns.substring(with: m.range(at: 2)) + " " + ns.substring(with: m.range(at: 1))
        } else if let m = Self.possessive.firstMatch(in: phrase, range: whole) {
            phrase = ns.substring(with: m.range(at: 1)) + " " + ns.substring(with: m.range(at: 2))
        }
        let spoken = Self.words(phrase).filter { $0 != "the" }
        var w = spoken
        let plural = w.last == "lights" || w.last == "lamps"
        // Said "light"/"lamp": clearly about lights, so partial name matches are allowed.
        let saidLight = w.last.map { ["lights", "light", "lamp", "lamps"].contains($0) } ?? false
        while let last = w.last, ["lights", "light", "lamp", "lamps"].contains(last) { w.removeLast() }
        guard !w.isEmpty else { return nil }

        lock.lock(); let all = lights; lock.unlock()
        guard !all.isEmpty else { return nil }
        let usable = need.map { k in all.filter { $0[keyPath: k] } } ?? all
        guard !usable.isEmpty else { return nil }

        if w == ["all"] || w == ["all", "of", "the"] || w == ["every"] || w == ["everything"] {
            return Target(ids: usable.map(\.id), label: "All lights")
        }

        let areas = Dictionary(grouping: usable.filter { $0.area != nil }, by: { $0.area! })
        let key = w.joined(separator: " ")
        func areaTarget(_ name: String) -> Target { Target(ids: areas[name]!.map(\.id), label: "\(name) lights") }
        func lightTarget(_ l: Light) -> Target { Target(ids: [l.id], label: l.name) }

        let exactAreas = areas.keys.filter { $0.lowercased() == key }
        // "desk lamp" is the light's whole name; try it before stripping "lamp".
        let fullKey = spoken.joined(separator: " ")
        let exactLights = { () -> [Light] in
            let full = usable.filter { $0.name.lowercased() == fullKey }
            return full.isEmpty ? usable.filter { $0.name.lowercased() == key } : full
        }()
        let partialAreas = areas.keys.filter { Set(w).isSubset(of: Self.words($0)) }
        let partialLights = usable.filter { Set(w).isSubset(of: Self.words($0.name)) }

        let order: [() -> Target?] = [
            { plural && exactAreas.count == 1 ? areaTarget(exactAreas[0]) : nil },
            { exactLights.count == 1 ? lightTarget(exactLights[0]) : nil },
            { exactAreas.count == 1 ? areaTarget(exactAreas[0]) : nil },
            // Partial names only when "light(s)/lamp" was said: "turn the tv off" is not the TV Room.
            { saidLight && partialAreas.count == 1 ? areaTarget(partialAreas[0]) : nil },
            { saidLight && partialAreas.isEmpty && partialLights.count == 1 ? lightTarget(partialLights[0]) : nil },
        ]
        for f in order { if let t = f() { return t } }
        return inArea(spoken, areas: areas)
    }

    /// "the shelf lights in the living room", "the living room shelf lights": the room's
    /// name narrows the lights, the other words pick them by name with spaces ignored ("bookshelf"
    /// = Book Shelf + Book Shelf 2). Only when "light(s)/lamp(s)" is said; one light for the
    /// singular, every match for the plural.
    private func inArea(_ spoken: [String], areas: [String: [Light]]) -> Target? {
        let lightWords: Set = ["light", "lights", "lamp", "lamps"]
        guard spoken.contains(where: lightWords.contains) else { return nil }
        let plural = spoken.contains("lights") || spoken.contains("lamps")
        let filler: Set = ["the", "in", "on", "at", "of", "for", "all"]
        // Longest room names first, so "living room" wins over a room called "room".
        for area in areas.keys.sorted(by: { $0.count > $1.count }) {
            let aw = Self.words(area)
            guard aw.count <= spoken.count,
                  let start = (0...(spoken.count - aw.count)).first(where: { Array(spoken[$0..<$0 + aw.count]) == aw })
            else { continue }
            var rest = spoken
            rest.removeSubrange(start..<start + aw.count)
            let key = rest.filter { !filler.contains($0) && !lightWords.contains($0) }.joined()
            guard !key.isEmpty else { continue }
            let hits = areas[area]!.filter { Self.words($0.name).joined().contains(key) }
            guard plural ? !hits.isEmpty : hits.count == 1 else { continue }
            let label = hits.count == 1 ? hits[0].name
                : hits.count <= 3 ? hits.map(\.name).joined(separator: ", ") : "\(area) \(key) lights"
            return Target(ids: hits.map(\.id), label: label)
        }
        return nil
    }

    // MARK: Calls

    /// Lights that can fade get `transition: 0`, so they jump instead of easing over its default
    /// 0.4 s. They go in their own call, in parallel with the rest, so a slow cloud bulb doesn't
    /// hold them up and lights that can't fade never see the parameter.
    func bodies(_ c: Command) -> [[String: Any]] {
        let ids = c.body["entity_id"] as? [String] ?? []
        let fading = lock.withLock { Set(lights.filter(\.fades).map(\.id)) }
        let parts = [(ids.filter { fading.contains($0) }, true), (ids.filter { !fading.contains($0) }, false)]
        return parts.filter { !$0.0.isEmpty }.map { part, jump in
            var body = c.body
            body["entity_id"] = part
            if jump { body["transition"] = 0 }
            return body
        }
    }

    func run(_ c: Command) async throws -> String {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for body in bodies(c) {
                group.addTask { _ = try await self.request("api/services/light/\(c.service)", body: body) }
            }
            try await group.waitForAll()
        }
        return c.label
    }

    private func request(_ path: String, body: [String: Any]) async throws -> Data {
        let (status, data) = try await send("POST", path, body: try JSONSerialization.data(withJSONObject: body), timeout: 6)
        guard (200..<300).contains(status) else {
            throw Ten4Error.claude("Home Assistant answered \(status): \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        return data
    }

    /// One call to HA with the token added. The token is read per call and never leaves this file.
    private func send(_ method: String, _ path: String, body: Data?, timeout: TimeInterval) async throws -> (Int, Data) {
        guard let base else { throw Ten4Error.claude("Home Assistant is off (homeAssistantURL is empty)") }
        guard let token = try? String(contentsOfFile: tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            throw Ten4Error.claude("Home Assistant token missing at \(tokenFile)")
        }
        var req = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    // MARK: Proxy for the Claude agent

    /// `/api/ha/...` on Ten4's loopback server, so the agent can use Home Assistant without ever
    /// seeing the token:
    ///   GET  /api/ha/states?domain=light&q=office   → [{id, state, name, area}] (q: every word must match)
    ///   GET  /api/ha/states/<entity_id>              → HA's full state object
    ///   POST /api/ha/services/<domain>/<service>     → HA service call (colour temperatures capped at maxKelvin)
    ///   POST /api/ha/template  {"template": "..."}   → rendered text
    /// Must answer inside WebServer's 10 s connection limit.
    func proxy(_ req: WebServer.Request) async -> WebServer.Response {
        guard isEnabled else { return .error(503, "Home Assistant is not set up in Ten4 (homeAssistantURL is empty)") }
        let parts = req.path.dropFirst("/api/ha/".count).split(separator: "/").map(String.init)
        let id = #"^[a-z0-9_]+(\.[a-z0-9_]+)?$"#
        guard parts.allSatisfy({ $0.range(of: id, options: .regularExpression) != nil }) else {
            return .error(400, "bad path")
        }
        let response: WebServer.Response
        do {
            switch (req.method, parts.count, parts.first) {
            case ("GET", 1, "states"):
                response = try await entities(domain: req.query["domain"], query: req.query["q"])
            case ("GET", 2, "states"):
                response = try await pass("GET", "api/states/\(parts[1])", body: nil)
            case ("POST", 3, "services"):
                var body = req.body.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any]
                guard body != nil else { return .error(400, "body must be a JSON object") }
                Self.capColorTemperature(&body!, maxKelvin: maxKelvin)
                response = try await pass("POST", "api/services/\(parts[1])/\(parts[2])",
                                          body: try JSONSerialization.data(withJSONObject: body!))
            case ("POST", 1, "template"):
                response = try await pass("POST", "api/template", body: req.body)
            default:
                return .error(404, "Home Assistant proxy: GET states, GET states/<entity_id>, POST services/<domain>/<service>, POST template")
            }
        } catch {
            response = .error(502, error.localizedDescription)
        }
        NSLog("Ten4 HA proxy: \(req.method) \(req.path) → \(response.status)")
        return response
    }

    private func pass(_ method: String, _ path: String, body: Data?) async throws -> WebServer.Response {
        let (status, data) = try await send(method, path, body: body, timeout: 8)
        let type = path == "api/template" ? "text/plain; charset=utf-8" : "application/json"
        // HA's 401 would read as "Ten4 rejected you"; it means Ten4's token is bad.
        if status == 401 { return .error(502, "Home Assistant rejected Ten4's token") }
        return .init(status: status == 0 ? 502 : status, contentType: type, body: data)
    }

    /// Short list of entities with their area, from one template render (states alone have no area).
    private func entities(domain: String?, query: String?) async throws -> WebServer.Response {
        let template = """
        {%- set ns = namespace(out=[], areas={}) -%}
        {%- for a in areas() -%}{%- for e in area_entities(a) -%}
        {%- set ns.areas = dict(ns.areas, **{e: area_name(a)}) -%}
        {%- endfor -%}{%- endfor -%}
        {%- for s in states -%}
        {%- set ns.out = ns.out + [{'id': s.entity_id, 'state': s.state, 'name': s.name,
            'area': ns.areas.get(s.entity_id)}] -%}
        {%- endfor -%}
        {{ ns.out | tojson }}
        """
        struct Entity: Codable { let id: String; let state: String; let name: String; let area: String? }
        let data = try await request("api/template", body: ["template": template])
        var list = try JSONDecoder().decode([Entity].self, from: data)
        if let domain, !domain.isEmpty { list = list.filter { $0.id.hasPrefix(domain + ".") } }
        let words = Self.words(query ?? "")
        if !words.isEmpty {
            list = list.filter { e in
                let hay = Self.words("\(e.id) \(e.name) \(e.area ?? "")")
                // Also match with spaces removed: "bookshelf" finds "Book Shelf".
                let joined = hay.joined()
                return words.allSatisfy { w in joined.contains(w) || hay.contains { $0.hasPrefix(w) } }
            }
        }
        return .json(list)
    }

    /// Never cooler than maxKelvin, whatever the agent asks for (0 = no cap).
    static func capColorTemperature(_ body: inout [String: Any], maxKelvin: Int) {
        guard maxKelvin > 0 else { return }
        for key in ["color_temp_kelvin", "kelvin"] {
            if let k = (body[key] as? NSNumber)?.doubleValue { body[key] = min(k, Double(maxKelvin)) }
        }
        // Mireds run the other way: 3500 K is 286 mireds.
        let minMireds = (1_000_000 / Double(maxKelvin)).rounded(.up)
        if let m = (body["color_temp"] as? NSNumber)?.doubleValue { body["color_temp"] = max(m, minMireds) }
        for key in ["data", "variables"] {
            if var nested = body[key] as? [String: Any] { capColorTemperature(&nested, maxKelvin: maxKelvin); body[key] = nested }
        }
    }
}
