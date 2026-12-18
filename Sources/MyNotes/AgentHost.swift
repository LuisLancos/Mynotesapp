import AppKit
import MyNotesCore

/// Sharing notes with AI agents on this Mac. While it is on, the app runs the helper
/// (mynotes-mcp --http) on 127.0.0.1 for agents that connect to an address, such as CortexOS.
/// Agents that start the helper themselves (Claude Desktop, Claude Code) need it on too.
final class AgentHost: ObservableObject {
    @Published private(set) var access: AgentAccess?
    /// What stopped the helper, if something did.
    @Published private(set) var problem: String?

    let directory: URL
    /// Takes the changes agents ask for, while sharing is on.
    var bridge: AgentBridge?
    private var process: Process?
    private var stopping = false
    private var restarts = 0

    init(directory: URL) {
        self.directory = directory
        access = AgentAccess.load(from: directory)
    }

    var isOn: Bool { access?.enabled == true }
    var canWrite: Bool { access?.canWrite == true }

    func setCanWrite(_ on: Bool) {
        guard var next = access else { return }
        next.canWrite = on
        save(next)
    }

    /// The helper, next to the app's own program.
    var helperURL: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("mynotes-mcp")
    }

    var address: String { "http://127.0.0.1:\(access?.port ?? AgentAccess.defaultPort)/mcp" }

    func setOn(_ on: Bool) {
        var next = access ?? AgentAccess(enabled: on)
        next.enabled = on
        save(next)
        if on { start() } else { stop() }
    }

    /// A new key: agents that connect over HTTP need it given to them again.
    func newKey() {
        guard var next = access else { return }
        next.token = AgentAccess.newToken()
        save(next)
        stop()
        if next.enabled { start() }
    }

    private func save(_ next: AgentAccess) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try next.save(to: directory)
            access = next
            problem = nil
        } catch {
            problem = "Could not save the setting: \(error.localizedDescription)"
        }
    }

    func start() {
        guard isOn else { return }
        bridge?.start()
        guard process == nil else { return }
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            problem = "The helper for agents is missing from MyNotes.app."
            return
        }
        let task = Process()
        task.executableURL = helperURL
        task.arguments = ["--http", "--from-app"]
        var environment = ProcessInfo.processInfo.environment
        environment["MYNOTES_DATA_DIR"] = directory.path
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async { self?.ended(ended) }
        }
        do {
            try task.run()
            process = task
            stopping = false
        } catch {
            problem = "Could not start the helper for agents: \(error.localizedDescription)"
        }
    }

    func stop() {
        bridge?.stop()
        guard let process else { return }
        stopping = true
        process.terminate()
        self.process = nil
    }

    private func ended(_ task: Process) {
        guard task === process || process == nil else { return }
        process = nil
        if stopping { stopping = false; return }
        if task.terminationStatus == 3 {
            problem = "Port \(access?.port ?? AgentAccess.defaultPort) on this Mac is taken by another program, so agents that connect by address cannot reach MyNotes."
            return
        }
        // It stopped by itself, for example after the setting changed: start again while sharing is on.
        guard isOn, restarts < 5 else { return }
        restarts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.start() }
    }

    // MARK: Setup for each agent

    var claudeCodeSetup: String {
        "claude mcp add --scope user mynotes -- \"\(helperURL.path)\""
    }

    var claudeDesktopSetup: String {
        """
        "mynotes": {
          "command": "\(helperURL.path)"
        }
        """
    }

    var cortexSetup: String {
        """
        {
          "name": "mynotes",
          "url": "\(address)",
          "transport": "http",
          "auth": { "type": "bearer", "token_env": "MYNOTES_ACCESS_KEY" },
          "timeout_s": 60
        }
        """
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
