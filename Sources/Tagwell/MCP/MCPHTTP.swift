import Foundation
import Network

/// One HTTP/1.1 request as the MCP server reads it.
nonisolated struct MCPHTTPRequest: Equatable, Sendable {
    var method: String
    var path: String
    var query: String
    /// Header names in lower case.
    var headers: [String: String]
    var body: Data

    /// Largest body accepted (a long list of file paths fits easily).
    static let maxBodySize = 4 * 1024 * 1024
    static let maxHeaderSize = 32 * 1024

    init(method: String, path: String, query: String = "", headers: [String: String], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    enum Parse: Equatable {
        case incomplete
        case invalid(status: Int)
        case request(MCPHTTPRequest)
    }

    /// Reads a request from what arrived so far: incomplete until the headers and `Content-Length` bytes are in.
    static func parse(_ data: Data) -> Parse {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maxHeaderSize ? .invalid(status: 431) : .incomplete
        }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return .invalid(status: 400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(status: 400) }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        if headers["transfer-encoding"] != nil { return .invalid(status: 411) }
        // A length that is not one whole number (also two of them, joined above) leaves the body's end unknown.
        var length = 0
        if let value = headers["content-length"] {
            guard value.allSatisfy(\.isASCII), value.allSatisfy(\.isNumber), let parsed = Int(value) else { return .invalid(status: 400) }
            length = parsed
        }
        guard length <= maxBodySize else { return .invalid(status: 413) }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<(bodyStart + length)]
        let target = start[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        return .request(MCPHTTPRequest(method: String(start[0]).uppercased(), path: String(target[0]),
                                       query: target.count > 1 ? String(target[1]) : "",
                                       headers: headers, body: Data(body)))
    }

    /// The value of `name` in the query string.
    func queryValue(_ name: String) -> String? {
        query.split(separator: "&").lazy.compactMap { pair -> String? in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count == 2 && parts[0] == name ? String(parts[1]) : nil
        }.first
    }
}

/// What the server refuses before a request reaches the tools.
nonisolated enum MCPHTTPGuard {
    /// Whether the `Host` header names `localhost` or `127.0.0.1`, with or without a port. A web page that
    /// points its own name at 127.0.0.1 (DNS rebinding) still sends its own name.
    static func isLoopbackHost(_ host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        var name = Substring(host)
        if let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isNumber) {
            name = host[..<colon]
        }
        return name.lowercased() == "localhost" || name == "127.0.0.1"
    }

    /// A refusal for every path: a host other than this computer, or a browser (any `Origin` header;
    /// MCP clients send none).
    static func refuseOrigin(_ request: MCPHTTPRequest) -> MCPHTTPResponse? {
        guard isLoopbackHost(request.headers["host"]) else { return .text(403, "Only localhost and 127.0.0.1 are served.") }
        if request.headers["origin"] != nil { return .text(403, "Browsers are not allowed here.") }
        return nil
    }

    /// The bearer token in the request, if it is `token`.
    static func hasToken(_ request: MCPHTTPRequest, token: String) -> Bool {
        guard !token.isEmpty, let header = request.headers["authorization"] else { return false }
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        return constantTimeEqual(parts[1].trimmingCharacters(in: .whitespaces), token)
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        var difference = UInt8(a.count == b.count ? 0 : 1)
        for index in 0..<max(a.count, b.count) {
            difference |= (index < a.count ? a[index] : 0) ^ (index < b.count ? b[index] : 0)
        }
        return difference == 0
    }
}

/// An HTTP response.
nonisolated struct MCPHTTPResponse: Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    static func json(_ data: Data) -> MCPHTTPResponse {
        MCPHTTPResponse(status: 200, headers: [("Content-Type", "application/json")], body: data)
    }

    static func text(_ status: Int, _ message: String) -> MCPHTTPResponse {
        var response = MCPHTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: Data(message.utf8))
        if status == 401 { response.headers.append(("WWW-Authenticate", "Bearer realm=\"tagwell\"")) }
        return response
    }

    var data: Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        return Data(head.utf8) + body
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 408: "Request Timeout"
        case 411: "Length Required"
        case 413: "Payload Too Large"
        case 431: "Request Header Fields Too Large"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}

/// A small HTTP/1.1 server on 127.0.0.1: one request per connection, everything on the main queue
/// (requests are few, and the tools work on the file list, which lives there).
final class MCPHTTPListener {
    enum State: Equatable {
        case stopped, starting
        /// Listening on this port.
        case running(Int)
        case failed(String)
    }

    /// How long a client may take to send its request. A connection that sends nothing is closed after
    /// it, so it cannot hold a file descriptor for ever.
    static let defaultRequestTimeout: Duration = .seconds(30)
    /// Connections served at once; one more is closed as soon as it is accepted.
    static let defaultMaxConnections = 64

    let requestTimeout: Duration
    let maxConnections: Int

    private(set) var state = State.stopped
    var onStateChange: ((State) -> Void)?
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    /// Connections whose request is being answered; the timeout leaves those alone.
    private var pending: Set<ObjectIdentifier> = []
    private let handle: (MCPHTTPRequest) async -> MCPHTTPResponse

    init(requestTimeout: Duration = defaultRequestTimeout, maxConnections: Int = defaultMaxConnections,
         handle: @escaping (MCPHTTPRequest) async -> MCPHTTPResponse) {
        self.requestTimeout = requestTimeout
        self.maxConnections = maxConnections
        self.handle = handle
    }

    var connectionCount: Int { connections.count }

    /// Listens on 127.0.0.1:`port`; port 0 picks a free one.
    func start(port: Int) {
        stop()
        guard (0...65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            setState(.failed("Port \(port) cannot be used."))
            return
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            self.listener = listener
            setState(.starting)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    guard let self, self.listener === listener else { return }
                    switch state {
                    case .ready: self.setState(.running(Int(listener.port?.rawValue ?? UInt16(port))))
                    case .failed(let error):
                        self.setState(.failed(Self.describe(error, port: port)))
                        listener.cancel()
                    case .cancelled:
                        if case .failed = self.state {} else { self.setState(.stopped) }
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
        } catch {
            setState(.failed(Self.describe(error, port: port)))
        }
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections = [:]
        setState(.stopped)
    }

    private func setState(_ state: State) {
        guard state != self.state else { return }
        self.state = state
        onStateChange?(state)
    }

    private static func describe(_ error: any Error, port: Int) -> String {
        if case NWError.posix(let code) = error, code == .EADDRINUSE {
            return "Port \(port) is already in use, perhaps by another Tagwell. Pick another port."
        }
        return error.localizedDescription
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < maxConnections else {
            connection.cancel()
            return
        }
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.connections[key] = nil
                default: break
                }
            }
        }
        connection.start(queue: .main)
        let timeout = requestTimeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            // Still here: the request never came in full.
            if self?.connections[key] != nil, self?.pending.contains(key) != true { connection.cancel() }
        }
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] content, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                var buffer = buffer
                if let content { buffer.append(content) }
                switch MCPHTTPRequest.parse(buffer) {
                case .request(let request):
                    let key = ObjectIdentifier(connection)
                    self.pending.insert(key)
                    Task { @MainActor in
                        let response = await self.handle(request)
                        self.pending.remove(key)
                        self.send(response, on: connection)
                    }
                case .invalid(let status):
                    self.send(.text(status, MCPHTTPResponse.reason(status)), on: connection)
                case .incomplete:
                    if isComplete || error != nil { connection.cancel() } else { self.receive(on: connection, buffer: buffer) }
                }
            }
        }
    }

    private func send(_ response: MCPHTTPResponse, on connection: NWConnection) {
        connection.send(content: response.data, completion: .contentProcessed { _ in connection.cancel() })
    }
}
