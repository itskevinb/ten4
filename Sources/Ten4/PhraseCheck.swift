import Foundation

func checkPhrases(_ path: String) -> Bool {
    var failed = 0, total = 0
    let lines = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").components(separatedBy: "\n")
    for line in lines where !line.isEmpty && !line.hasPrefix("#") {
        let cols = line.components(separatedBy: "\t")
        guard cols.count == 2 || cols.count == 3 else { print("bad line: \(line)"); failed += 1; continue }
        total += 1
        let words = cols.count == 3 ? (cols[2] == "-" ? [] : cols[2].components(separatedBy: "|")) : Fillers.defaults
        // The file writes a line break as \\n and a carriage return as \\r.
        let unescape = { (s: String) in s.replacingOccurrences(of: "\\r", with: "\r").replacingOccurrences(of: "\\n", with: "\n") }
        let heard = unescape(cols[0]), expected = unescape(cols[1])
        let actual = Dictation.text(heard, fillers: words)
        if actual == expected { print("ok    \(cols[0])") } else {
            failed += 1
            print("FAIL  \(cols[0])\n      expected: \(cols[1])\n      actual:   \(actual)")
        }
    }
    guard total > 0 else { print("No readable phrases in \(path)"); return false }
    // Repeated letters once made the regex backtrack for seconds; the scanner must stay linear.
    let hostile = ["aaaaaaaaaa", "a-a-a-a", "ab ab ab ab", "mmmmmmmmmmmmmmmmmmmm"]
    let long = String(repeating: "aaaaaaaaaaaaaaaaaaaaaaaaab a-a-a-a-a-ab ab ab ab abx ", count: 400)
    let t0 = Date()
    _ = Fillers.apply(long, words: hostile)
    let ms = Int(Date().timeIntervalSince(t0) * 1000)
    total += 1
    if ms < 1000 { print("ok    hostile word list, \(long.utf16.count) characters in \(ms) ms") } else {
        failed += 1
        print("FAIL  hostile word list took \(ms) ms")
    }
    print(total == 0 ? "no phrases read" : failed == 0 ? "all \(total) passed" : "\(failed) of \(total) FAILED")
    return failed == 0
}
