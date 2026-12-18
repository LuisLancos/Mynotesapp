import Foundation
import Security

/// Whether AI agents on this Mac may read the notes, and how they reach them.
/// Kept in the notes folder as agent-access.json, readable by you alone. The app writes it;
/// the helper agents talk to (mynotes-mcp) only reads it.
public struct AgentAccess: Codable, Equatable {
    public var enabled: Bool
    /// Whether agents may also add notes, add text to notes, and add and change tasks.
    public var canWrite: Bool
    /// The port on 127.0.0.1 where the helper answers agents that connect over HTTP, such as CortexOS.
    public var port: Int
    /// The key an HTTP agent must send as "Authorization: Bearer <key>".
    public var token: String

    public static let fileName = "agent-access.json"
    public static let defaultPort = 47823

    public init(enabled: Bool, canWrite: Bool = false, port: Int = AgentAccess.defaultPort, token: String = AgentAccess.newToken()) {
        self.enabled = enabled
        self.canWrite = canWrite
        self.port = port
        self.token = token
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        canWrite = try c.decodeIfPresent(Bool.self, forKey: .canWrite) ?? false
        port = try c.decode(Int.self, forKey: .port)
        token = try c.decode(String.self, forKey: .token)
    }

    /// Where the app listens for changes agents ask for. Only you can connect to it.
    public static func socketURL(in directory: URL) -> URL {
        directory.appendingPathComponent("agent.sock")
    }

    /// 32 random bytes, written with letters, digits, - and _.
    public static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func load(from directory: URL) -> AgentAccess? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(AgentAccess.self, from: data)
    }

    /// Writes the file so that only you can read it.
    public func save(to directory: URL) throws {
        let url = directory.appendingPathComponent(Self.fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
