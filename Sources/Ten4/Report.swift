import Foundation

/// Builds report.html from the log: local Parakeet text vs Claude polish, with timings.
enum Report {
    static func write() throws -> URL {
        let records = Log.readAll().filter { $0.mode == .dictate }.reversed()
        let url = Config.supportDir.appendingPathComponent("report.html")

        func median(_ xs: [Int]) -> String {
            guard !xs.isEmpty else { return "–" }
            let s = xs.sorted()
            return "\(s[s.count / 2]) ms"
        }
        let stt = records.map(\.sttMs)
        let claude = records.compactMap(\.claudeMs)
        let paste = records.compactMap(\.releaseToPasteMs)
        let compared = records.filter { $0.claudeText != nil }
        let changed = compared.filter { $0.claudeText != $0.localText }.count

        func esc(_ s: String?) -> String {
            (s ?? "").replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d HH:mm:ss"

        let rows = records.prefix(300).map { r -> String in
            let same = r.claudeText == r.localText
            let claudeCell = r.claudeError.map { "<em class=err>\(esc($0))</em>" }
                ?? (r.claudeText == nil ? "<em>–</em>" : esc(r.claudeText))
            return """
            <tr class="\(same ? "same" : "")"><td>\(fmt.string(from: r.date))<br><small>\(esc(r.app)) · \(String(format: "%.1f", r.audioSeconds)) s audio</small></td>
            <td>\(esc(r.localText))<br><small>STT \(r.sttMs) ms · paste \(r.releaseToPasteMs.map { "\($0) ms" } ?? "–")</small></td>
            <td>\(claudeCell)<br><small>\(r.claudeMs.map { "Claude \($0) ms" } ?? "")</small></td></tr>
            """
        }.joined(separator: "\n")

        let html = """
        <!doctype html><html><head><meta charset=utf-8><title>Ten4 comparison</title><style>
        :root{color-scheme:light dark;--bg:#fff;--fg:#1d1d1f;--mut:#6e6e73;--line:#d2d2d7;--hl:#fff7d6}
        @media (prefers-color-scheme:dark){:root{--bg:#1c1c1e;--fg:#f5f5f7;--mut:#a1a1a6;--line:#3a3a3c;--hl:#3a3320}}
        body{font:14px -apple-system,system-ui;background:var(--bg);color:var(--fg);margin:24px}
        .stats{display:flex;gap:24px;flex-wrap:wrap;margin-bottom:20px}.stats div{font-size:22px;font-weight:600}
        .stats small{display:block;font-size:12px;color:var(--mut);font-weight:400}
        table{border-collapse:collapse;width:100%}td,th{border-top:1px solid var(--line);padding:8px;vertical-align:top;text-align:left}
        th{color:var(--mut);font-weight:500}tr:not(.same) td:nth-child(3){background:var(--hl)}small{color:var(--mut)}.err{color:#d70015}
        </style></head><body><h1>Local vs Claude</h1><div class=stats>
        <div>\(records.count)<small>dictations</small></div>
        <div>\(median(stt))<small>median local STT</small></div>
        <div>\(median(paste))<small>median release → paste</small></div>
        <div>\(median(claude))<small>median Claude polish</small></div>
        <div>\(changed)/\(compared.count)<small>Claude changed the text</small></div>
        </div><table><tr><th>When</th><th>Local (Parakeet)</th><th>Claude polish</th></tr>
        \(rows)</table></body></html>
        """
        try html.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }
}
