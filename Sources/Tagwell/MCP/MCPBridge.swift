import Foundation

/// `Tagwell mcp`: the tools of the running app over stdio, for MCP clients that start a command.
///
/// The bridge holds no files or tags itself. It answers `initialize` and `ping`, and forwards everything
/// else to the app's local server, so every change still goes through the window (``MCPServer`` says why).
/// It reads the token and the server URL from Tagwell's data folder on the first request, and again after
/// the app restarted.
///
/// The URL may be stale: when Tagwell was killed, the endpoint file stays, and another program (another
/// user's, on a shared Mac) may listen on the port by now. So before it sends the token, the bridge asks
/// the server to prove it holds it (``MCPFiles/identityPath``). It ignores proxies and follows no redirects.
final class MCPBridge {
    static let notRunning = "Tagwell is not running, or its local MCP server is off. Open Tagwell, turn on Settings > Local MCP server, and try again."

    private let dataDirectory: URL
    private let session: URLSession
    /// The server that proved itself, until a request to it fails.
    private var remote: (url: URL, token: String)?

    init(dataDirectory: URL = MCPFiles.dataDirectory()) {
        self.dataDirectory = dataDirectory
        let configuration = URLSessionConfiguration.ephemeral
        // Straight to 127.0.0.1: a proxy would see the token.
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15 * 60 // a save of many long sets takes a while
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// Entry point of `Tagwell mcp`: newline-delimited JSON-RPC on stdin and stdout, logs on stderr.
    static func main() async -> Int32 {
        let bridge = MCPBridge()
        do {
            for try await line in FileHandle.standardInput.bytes.lines {
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                if let reply = await bridge.handle(Data(line.utf8)) {
                    FileHandle.standardOutput.write(reply + Data("\n".utf8))
                }
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("tagwell mcp: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    /// The reply to one message from the client; nil for notifications.
    func handle(_ body: Data) async -> Data? {
        guard let message = MCPJSON.decode(body) else {
            return MCPDispatcher.error(id: .null, code: -32700, message: "Parse error").data
        }
        if message.array != nil {
            // Batches go to the server as they are; none of them is retried.
            return await forward(body, id: .null, retry: .never)
        }
        guard let method = message["method"]?.string, let id = message["id"] else { return nil }
        switch method {
        case "initialize":
            let asked = message["params"]?["protocolVersion"]?.string
            return MCPDispatcher.result(id: id, MCPDispatcher.initializeResult(
                asked: asked, version: MCPServer.appVersion, instructions: MCPTools.instructions)).data
        case "ping":
            return MCPDispatcher.result(id: id, [:]).data
        case "tools/call":
            // A call may change tags or write files: send it again only when it never ran.
            return await forward(body, id: id, retry: .whenNeverRan)
        default:
            return await forward(body, id: id, retry: .always)
        }
    }

    enum Retry { case never, whenNeverRan, always }

    private enum Failure: Error {
        /// Nothing answered, or the server refused the token: the request did not run.
        case neverRan(String)
        /// The connection broke after the request was sent: it may have run.
        case broken(String)
        /// Another program answers at the URL: the token was not sent.
        case impostor(String)
    }

    private func forward(_ body: Data, id: MCPJSON, retry: Retry) async -> Data? {
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await send(body)
            } catch let failure as Failure {
                remote = nil
                switch failure {
                case .impostor(let message):
                    return MCPDispatcher.error(id: id, code: -32603, message: message).data
                case .neverRan(let message):
                    if retry != .never, attempt < 2 { continue }
                    return MCPDispatcher.error(id: id, code: -32603, message: message).data
                case .broken(let reason):
                    if retry == .always, attempt < 2 { continue }
                    return MCPDispatcher.error(id: id, code: -32603, message: "Lost the connection to Tagwell during the call (\(reason)): Tagwell is not running any more, or it restarted. The call may or may not have been carried out; check with get_library or get_file before you try again.").data
                }
            } catch {
                return MCPDispatcher.error(id: id, code: -32603, message: error.localizedDescription).data
            }
        }
    }

    private func send(_ body: Data) async throws -> Data? {
        let remote = try await connect()
        var request = URLRequest(url: remote.url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(remote.token)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where Self.neverConnected(error) {
            throw Failure.neverRan(Self.notRunning)
        } catch {
            throw Failure.broken(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: return data
        case 202: return nil
        // The token was replaced ("New token…"): read it again and send once more.
        case 401: throw Failure.neverRan("Tagwell refused the token in \(MCPFiles.tokenFile). " + Self.notRunning)
        default: throw Failure.neverRan("Tagwell answered \(status): \(String(decoding: data, as: UTF8.self))")
        }
    }

    /// The server named in the endpoint file, once it proved it holds the token.
    private func connect() async throws -> (url: URL, token: String) {
        if let remote { return remote }
        guard let endpoint = MCPFiles.readEndpoint(in: dataDirectory), let url = URL(string: endpoint),
              url.scheme == "http", url.host() == "127.0.0.1",
              let token = try? MCPFiles.readToken(in: dataDirectory) else {
            throw Failure.neverRan(Self.notRunning)
        }
        try await verifyIdentity(url: url, token: token)
        remote = (url, token)
        return (url, token)
    }

    /// Checks that the server at `url` holds `token`, without sending it.
    private func verifyIdentity(url: URL, token: String) async throws {
        guard let nonce = try? MCPFiles.randomHex(bytes: 32), let port = url.port,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw Failure.neverRan(Self.notRunning)
        }
        components.path = MCPFiles.identityPath
        components.query = "nonce=\(nonce)"
        guard let identityURL = components.url else { throw Failure.neverRan(Self.notRunning) }
        var request = URLRequest(url: identityURL, timeoutInterval: 5)
        request.httpMethod = "GET"
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Failure.neverRan(Self.notRunning)
        }
        let proof = (response as? HTTPURLResponse)?.statusCode == 200
            ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let expected = MCPFiles.identityProof(token: token, nonce: nonce, authority: "127.0.0.1:\(port)")
        guard MCPHTTPGuard.constantTimeEqual(proof, expected) else {
            throw Failure.impostor("Another program answers at \(url.absoluteString), not Tagwell (it does not know the token), so the token was not sent. Open Tagwell, or pick another port in Settings > Local MCP server.")
        }
    }

    private static func neverConnected(_ error: URLError) -> Bool {
        [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet].contains(error.code)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }
}
