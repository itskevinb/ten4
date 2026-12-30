import Foundation

/// Requests simple enough to skip Claude: Spotify transport controls run straight through
/// AppleScript in well under a second. Everything else goes to the agent.
enum QuickCommands {
    struct Command {
        let label: String
        let script: String
    }

    private static func rule(_ pattern: String, _ label: String, _ verb: String) -> (NSRegularExpression, Command) {
        let script = """
        with timeout of 5 seconds
            tell application "Spotify" to \(verb)
        end timeout
        """
        return (try! NSRegularExpression(pattern: "^(?:" + pattern + ")$", options: .caseInsensitive), Command(label: label, script: script))
    }

    // Matched against the request with trailing punctuation removed. Bare "stop" is the cancel
    // command, so pause needs "pause …" or "stop the music".
    private static let rules: [(NSRegularExpression, Command)] = [
        rule(#"pause(?: (?:the )?(?:music|song|spotify|playback|it))?(?: please)?|stop (?:the )?(?:music|song|spotify|playback)(?: please)?|turn (?:the )?(?:music|spotify) off|turn off (?:the )?(?:music|spotify)"#,
             "Paused Spotify", "pause"),
        rule(#"(?:play|resume|unpause|continue)(?: (?:the )?(?:music|song|spotify|playback))?(?: please)?|turn (?:the )?(?:music|spotify) (?:back )?on|turn on (?:the )?(?:music|spotify)"#,
             "Playing", "play"),
        rule(#"(?:next|skip)(?: (?:the |this )?(?:song|track|one))?(?: please)?|skip it|skip ahead|(?:change|new) (?:the )?(?:song|track)(?: please)?|play (?:the )?next (?:song|track)"#,
             "Next track", "next track"),
        rule(#"(?:previous|last|go back(?: a)?)(?: (?:song|track|one))?(?: please)?|back(?: (?:a )?(?:song|track))?"#,
             "Previous track", "previous track"),
        (try! NSRegularExpression(pattern: #"^(?:what(?:['’]s| is) (?:(?:this )?(?:song|track)(?: playing| on)?|playing)(?: right now| now)?|what (?:song|track) is (?:this|playing))$"#,
                                  options: .caseInsensitive),
         Command(label: "", script: """
         with timeout of 5 seconds
             tell application "Spotify"
                 if player state is stopped then return "Nothing is playing in Spotify."
                 return (name of current track) & " by " & (artist of current track)
             end tell
         end timeout
         """)),
    ]

    static func match(_ request: String, highlight: Highlight = .empty) -> Command? {
        let cleaned = request.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let range = NSRange(location: 0, length: (cleaned as NSString).length)
        return rules.first { $0.0.firstMatch(in: cleaned, range: range) != nil }?.1
    }

    // Only complete, standalone requests may survive a destination switch.
    // A negative selection match alone does not rule out an app action.
    static func independent(_ request: String) -> Bool {
        if match(request) != nil { return true }
        let words = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return words.range(of: #"^(?:what(?:['’]s| is) (?:the )?(?:weather|forecast|temperature)(?: (?:today|tomorrow|tonight|right now))?|what time is it|what(?:['’]s| is) (?:the time|today['’]s date)|tell me a joke)(?: please)?$"#,
                           options: .regularExpression) != nil
    }

    /// Runs the command's AppleScript. Returns the text to show, or throws with Spotify's error.
    static func run(_ command: Command) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                let result = NSAppleScript(source: command.script)?.executeAndReturnError(&error)
                if let error {
                    let msg = error[NSAppleScript.errorMessage] as? String ?? "AppleScript failed"
                    cont.resume(throwing: Ten4Error.claude("Spotify: \(msg)"))
                } else {
                    let text = result?.stringValue
                    cont.resume(returning: (text?.isEmpty == false ? text! : command.label))
                }
            }
        }
    }
}
