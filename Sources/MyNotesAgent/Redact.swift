import Foundation

/// Keeps private details out of what agents are told without asking: previews and file paths.
/// What an agent asks for itself (a note it reads, a line its search found) is given as written.
enum Redact {
    private static let email = try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    /// Long runs of letters and digits that look like keys, tokens or passwords.
    private static let secret = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])(?=[A-Za-z0-9_\-]*[0-9])(?=[A-Za-z0-9_\-]*[A-Za-z])[A-Za-z0-9_\-]{20,}(?![A-Za-z0-9])"#)
    private static let labelled = try! NSRegularExpression(pattern: #"(?i)\b(password|passwd|pwd|pin|passcode|token|secret|api[ _-]?key|login)\b\s*[:=]?\s*\S+"#)

    /// A note's opening line for a list of results: short, with addresses and secrets hidden.
    static func preview(_ text: String, limit: Int = 90) -> String {
        var out = text
        for (pattern, replacement) in [(labelled, "$1 [hidden]"), (email, "[email]"), (secret, "[hidden]")] {
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: replacement)
        }
        return out.count <= limit ? out : String(out.prefix(limit)) + "…"
    }

    /// A path with the home folder written as ~, so the Mac's user name is not passed on.
    static func path(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for prefix in [home, "/private" + home] where path == prefix || path.hasPrefix(prefix + "/") {
            return "~" + path.dropFirst(prefix.count)
        }
        return path
    }
}
