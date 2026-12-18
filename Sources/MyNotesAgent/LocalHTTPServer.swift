import Foundation
import Network

/// MCP over HTTP for agents that cannot start a program, such as CortexOS: POST /mcp with a JSON-RPC
/// message, answered with JSON ("Streamable HTTP" without streaming). It listens on 127.0.0.1 only,
/// so nothing outside this Mac can reach it, and every request must carry the access key.
public final class LocalHTTPServer {
    public let port: UInt16
    private let token: String
    private let server: MCPServer
    private let queue = DispatchQueue(label: "app.mynotes.agent-http")
    private var listener: NWListener?

    public init(port: UInt16, token: String, server: MCPServer) {
        self.port = port
        self.token = token
        self.server = server
    }

    /// Starts listening. `ready` is called once with nil when it listens, or with what went wrong.
    public func start(ready: @escaping (String?) -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        var reported = false
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if !reported { reported = true; ready(nil) }
            case .failed(let error):
                if !reported { reported = true; ready("Could not listen on 127.0.0.1:\(self.port): \(error)") }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        // Only this Mac: anything that is not a loopback address is turned away.
        if case .hostPort(let host, _) = connection.endpoint {
            let local: Bool
            switch host {
            case .ipv4(let address): local = address.isLoopback
            case .ipv6(let address): local = address.isLoopback || address == .loopback
            default: local = false
            }
            if !local { connection.cancel(); return }
        }
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    // MARK: HTTP

    struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    /// Splits off one whole request from the front of `data`, if it has arrived.
    static func parse(_ data: Data) -> (request: Request, rest: Data)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard data.distance(from: bodyStart, to: data.endIndex) >= length else { return nil }
        let bodyEnd = data.index(bodyStart, offsetBy: length)
        return (Request(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(data[bodyStart..<bodyEnd])),
                Data(data[bodyEnd...]))
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] chunk, _, done, error in
            guard let self else { return }
            var data = buffer
            if let chunk { data.append(chunk) }
            if data.count > 8 << 20 { connection.cancel(); return }
            if let (request, rest) = Self.parse(data) {
                Task {
                    let (status, headers, body) = await self.respond(to: request)
                    self.send(status, headers, body, on: connection) {
                        if done || error != nil { connection.cancel() } else { self.read(connection, buffer: rest) }
                    }
                }
            } else if done || error != nil {
                connection.cancel()
            } else {
                self.read(connection, buffer: data)
            }
        }
    }

    func respond(to request: Request) async -> (Int, [String: String], Data) {
        let path = request.path.split(separator: "?").first.map(String.init) ?? request.path
        guard path == "/mcp" || path == "/mcp/" else { return (404, [:], Data("Not found. Agents use /mcp.".utf8)) }
        // A web page in a browser on this Mac must not be able to read the notes either.
        if let origin = request.headers["origin"], !origin.isEmpty,
           !(origin.hasPrefix("http://127.0.0.1") || origin.hasPrefix("http://localhost")) {
            return (403, [:], Data("Requests from web pages are not accepted.".utf8))
        }
        let given = request.headers["authorization"] ?? ""
        guard Self.sameKey(given, "Bearer " + token) else {
            return (401, ["WWW-Authenticate": "Bearer"], Data("The MyNotes access key is missing or wrong.".utf8))
        }
        switch request.method {
        case "POST":
            let line = String(decoding: request.body, as: UTF8.self)
            guard let reply = await server.handle(line) else { return (202, [:], Data()) }
            return (200, ["Content-Type": "application/json"], Data(reply.utf8))
        case "DELETE":
            return (200, [:], Data())
        default:
            // No server-sent events: every answer comes back with its request.
            return (405, ["Allow": "POST"], Data())
        }
    }

    /// Compares keys in a time that does not depend on where they differ.
    static func sameKey(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var difference = x.count ^ y.count
        for i in 0..<max(x.count, y.count) {
            difference |= Int((i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0))
        }
        return difference == 0
    }

    private func send(_ status: Int, _ headers: [String: String], _ body: Data, on connection: NWConnection, then: @escaping () -> Void) {
        let reason = [200: "OK", 202: "Accepted", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: keep-alive\r\n"
        for (key, value) in headers { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { _ in then() })
    }
}
