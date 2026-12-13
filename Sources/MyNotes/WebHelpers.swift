import AppKit
import MyNotesCore

/// Fetches a web page's title so a new web reference gets a readable name.
enum LinkMetadata {
    static func fetchTitle(for url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Mozilla/5.0 (Macintosh) MyNotes", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true
        else { return nil }
        let html = String(decoding: data.prefix(400_000), as: UTF8.self)
        guard let re = try? NSRegularExpression(pattern: "<title[^>]*>(.*?)</title>", options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html)
        else { return nil }
        let title = HTMLEntities.decode(String(html[range]))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return title.isEmpty ? nil : String(title.prefix(200))
    }
}

/// Reads the address and title of the tab in front in a running browser.
enum BrowserTab {
    struct Tab {
        var url: String
        var title: String
        var browser: String
    }

    struct Failure: Error {
        var message: String
    }

    private static let chromium: [String: String] = [
        "com.google.Chrome": "Google Chrome",
        "com.brave.Browser": "Brave",
        "com.microsoft.edgemac": "Microsoft Edge",
        "company.thebrowser.Browser": "Arc",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "com.google.Chrome.canary": "Chrome Canary",
    ]
    private static let safari = "com.apple.Safari"

    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return bundleID == safari || chromium[bundleID] != nil
    }

    /// Running browsers, with `preferred` (the app used just before MyNotes) first. Call on the main thread.
    static func runningBrowsers(preferred: String?) -> [String] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var ids = ([safari] + chromium.keys.sorted()).filter(running.contains)
        if let preferred, let i = ids.firstIndex(of: preferred) {
            ids.remove(at: i)
            ids.insert(preferred, at: 0)
        }
        return ids
    }

    /// Asks each browser in turn. Blocks while the browser answers, so call it off the main thread.
    static func frontTab(in bundleIDs: [String]) -> Result<Tab, Failure> {
        guard !bundleIDs.isEmpty else {
            return .failure(Failure(message: "No supported browser is open. Safari, Chrome, Brave, Edge, Arc and Vivaldi are supported."))
        }
        var lastMessage = "The browser has no open tab."
        for id in bundleIDs {
            let name = id == safari ? "Safari" : (chromium[id] ?? id)
            let source = id == safari
                ? """
                  tell application id "\(id)"
                      if (count of documents) is 0 then return ""
                      return (URL of front document) & linefeed & (name of front document)
                  end tell
                  """
                : """
                  tell application id "\(id)"
                      if (count of windows) is 0 then return ""
                      set t to active tab of front window
                      return (URL of t) & linefeed & (title of t)
                  end tell
                  """
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error {
                let code = error[NSAppleScript.errorNumber] as? Int ?? 0
                if code == -1743 {
                    lastMessage = "MyNotes is not allowed to read tabs from \(name). Allow it in System Settings → Privacy & Security → Automation → MyNotes."
                } else {
                    lastMessage = "\(name) did not answer (\(error[NSAppleScript.errorMessage] as? String ?? "error \(code)"))."
                }
                continue
            }
            let lines = (result?.stringValue ?? "").split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = lines.first, !first.isEmpty else { continue }
            return .success(Tab(url: String(first), title: lines.count > 1 ? String(lines[1]) : "", browser: name))
        }
        return .failure(Failure(message: lastMessage))
    }
}

/// Reads which emails are selected in Mail, to add them to a note as cards.
enum MailSelection {
    struct Email {
        var id: String
        var subject: String
        var sender: String

        /// "Subject — Sender's name"
        var title: String {
            // "Ada Lovelace <ada@example.com>" is shown as the name alone.
            let name = sender.components(separatedBy: "<").first?
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))) ?? ""
            let from = name.isEmpty ? sender.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) : name
            let subject = self.subject.isEmpty ? "(no subject)" : self.subject
            return from.isEmpty ? subject : "\(subject) — \(from)"
        }
    }

    private static let mail = "com.apple.mail"

    static var isMailRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == mail }
    }

    static let script = """
        tell application id "com.apple.mail"
            set picked to selection
            if picked is missing value then return ""
            set out to ""
            set n to 0
            repeat with m in picked
                set out to out & (message id of m) & tab & (subject of m) & tab & (sender of m) & linefeed
                set n to n + 1
                if n ≥ 20 then exit repeat
            end repeat
            return out
        end tell
        """

    /// The lines the script returns, one email each: id, subject and sender with tabs between.
    static func parse(_ text: String) -> [Email] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard let id = parts.first, !id.isEmpty else { return nil }
            return Email(id: id, subject: parts.count > 1 ? parts[1] : "", sender: parts.count > 2 ? parts[2] : "")
        }
    }

    /// Blocks while Mail answers, so call it off the main thread.
    static func read() -> Result<[Email], BrowserTab.Failure> {
        var error: NSDictionary?
        let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 {
                return .failure(.init(message: "MyNotes is not allowed to ask Mail which email is selected. Allow it in System Settings → Privacy & Security → Automation → MyNotes. You can also drag the email from Mail into the note."))
            }
            return .failure(.init(message: "Mail did not answer (\(error[NSAppleScript.errorMessage] as? String ?? "error \(code)"))."))
        }
        let emails = parse(result?.stringValue ?? "")
        if emails.isEmpty {
            return .failure(.init(message: "No email is selected in Mail. Select one in Mail’s message list, then choose this again."))
        }
        return .success(emails)
    }
}
