import Foundation
import Observation
import os

/// The local MCP server: MCP clients such as Claude Code read and change the files open in Tagwell's
/// window. It lives in the app, not beside it, because an edit is more than bytes in a file: it waits as
/// an unsaved change the user sees and can revert, and a save goes through the same safe save, progress
/// window and artist memory as ⌘S. Every tool calls that same code (``MCPTools``).
///
/// It serves Streamable HTTP on 127.0.0.1 only, off by default (Settings > Local MCP server). Every request
/// to `/mcp` needs the bearer token in ``MCPFiles/tokenFile``, readable only by the user, and a request with
/// an `Origin` header (any browser page) is refused. `Tagwell mcp` (``MCPBridge``) offers the same tools over
/// stdio to clients that start a command; it reads the token and ``MCPFiles/endpointFile`` and needs the
/// app to run.
@Observable
final class MCPServer {
    static let shared = MCPServer()
    static let defaultPort = 7466
    /// The server name clients know it by.
    static let clientName = "tagwell"

    enum Keys {
        static let enabled = "mcp.enabled"
        static let port = "mcp.port"
        static let allowChanges = "mcp.allowChanges"
    }

    /// One tool call, for the settings page.
    struct Call: Identifiable, Equatable {
        let id = UUID()
        let date: Date
        let tool: String
        let failed: Bool
    }

    /// "Serve MCP on this computer". Off by default.
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Keys.enabled)
            restart()
        }
    }

    /// "Allow changes": tools may open more files, change tags, cover art and artists, plan renames and save.
    /// Off by default, so a client can only read the files the user opened, search YouTube, and select files
    /// or take them off the list until the user decides otherwise; the switch applies to the next call.
    var allowsChanges: Bool {
        didSet { defaults.set(allowsChanges, forKey: Keys.allowChanges) }
    }

    private(set) var port: Int
    private(set) var state = MCPHTTPListener.State.stopped
    /// Why the server is not running although it is on (the token file cannot be written).
    private(set) var problem: String?
    /// The last tool calls, newest first.
    private(set) var recentCalls: [Call] = []

    @ObservationIgnored let dataDirectory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var listener: MCPHTTPListener?
    @ObservationIgnored private var token = ""
    /// The URL written to the endpoint file, to remove it again when the server stops.
    @ObservationIgnored private var publishedURL: String?
    @ObservationIgnored private lazy var dispatcher: MCPDispatcher = {
        var dispatcher = MCPDispatcher(tools: MCPTools.all { [weak self] in self?.library },
                                       serverVersion: Self.appVersion, instructions: MCPTools.instructions)
        dispatcher.allowsChanges = { [weak self] in self?.allowsChanges ?? false }
        dispatcher.onToolCall = { [weak self] tool, failed in self?.note(tool, failed: failed) }
        return dispatcher
    }()
    private static let log = Logger(subsystem: "io.github.sherinbloemendaal.tagwell", category: "mcp")

    init(defaults: UserDefaults = .standard, dataDirectory: URL = MCPFiles.dataDirectory()) {
        self.defaults = defaults
        self.dataDirectory = dataDirectory
        isEnabled = defaults.bool(forKey: Keys.enabled)
        allowsChanges = defaults.bool(forKey: Keys.allowChanges)
        let stored = defaults.integer(forKey: Keys.port)
        port = (1024...65535).contains(stored) ? stored : Self.defaultPort
    }

    /// Called when the app has started: from here on the server may run.
    func attach(_ library: Library) {
        self.library = library
        restart()
    }

    var tools: [MCPTool] { dispatcher.tools }

    /// The port the server listens on while it runs (the stored one, or a free one when it is 0 in tests).
    var listeningPort: Int? {
        if case .running(let port) = state { port } else { nil }
    }

    /// The URL clients connect to while the server runs.
    var url: String? { listeningPort.map { "http://127.0.0.1:\($0)/mcp" } }

    var tokenFile: URL { dataDirectory.appending(path: MCPFiles.tokenFile) }

    /// Moves the server to another port, 1024 to 65535 (0 only for tests: a free port).
    func setPort(_ new: Int) {
        guard new == 0 || (1024...65535).contains(new), new != port else { return }
        port = new
        if new != 0 { defaults.set(new, forKey: Keys.port) }
        restart()
    }

    /// A new token: clients with the old one are refused from their next request on.
    func renewToken() throws {
        token = try MCPFiles.writeNewToken(in: dataDirectory)
    }

    /// Stops the server and removes its endpoint file; called when Tagwell quits.
    func stop() {
        listener?.stop()
        listener = nil
        unpublish()
        state = .stopped
    }

    func restart() {
        stop()
        problem = nil
        guard isEnabled, library != nil else { return }
        do {
            token = try MCPFiles.loadOrCreateToken(in: dataDirectory)
        } catch {
            problem = "The token file cannot be written: \(error.localizedDescription)"
            Self.log.error("MCP token: \(error.localizedDescription, privacy: .public)")
            return
        }
        let listener = MCPHTTPListener { [weak self] request in
            guard let self else { return .text(503, "Unavailable") }
            return await self.respond(to: request)
        }
        listener.onStateChange = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            self.state = state
            switch state {
            case .running(let port): self.publish("http://127.0.0.1:\(port)/mcp")
            case .failed(let reason): Self.log.error("MCP server failed: \(reason, privacy: .public)")
            default: break
            }
        }
        self.listener = listener
        listener.start(port: port)
    }

    private func publish(_ url: String) {
        do {
            try MCPFiles.writeEndpoint(url, in: dataDirectory)
            publishedURL = url
        } catch {
            problem = "The endpoint file cannot be written, so `Tagwell mcp` cannot find the server: \(error.localizedDescription)"
        }
    }

    private func unpublish() {
        if let publishedURL { MCPFiles.removeEndpoint(publishedURL, in: dataDirectory) }
        publishedURL = nil
    }

    // MARK: Requests

    func respond(to request: MCPHTTPRequest) async -> MCPHTTPResponse {
        if let refusal = MCPHTTPGuard.refuseOrigin(request) {
            Self.log.notice("MCP request refused: \(String(decoding: refusal.body, as: UTF8.self), privacy: .public)")
            return refusal
        }
        if request.path == MCPFiles.identityPath { return identity(request) }
        guard request.path == "/mcp" || request.path == "/mcp/" else { return .text(404, "Not found. The MCP endpoint is /mcp.") }
        guard MCPHTTPGuard.hasToken(request, token: token) else {
            return .text(401, "Send the token from Tagwell's \(MCPFiles.tokenFile) file as `Authorization: Bearer <token>`.")
        }
        guard request.method == "POST" else {
            var response = MCPHTTPResponse.text(405, "Use POST. This server sends no event stream.")
            response.headers.append(("Allow", "POST"))
            return response
        }
        switch await dispatcher.handle(request.body) {
        case .accepted: return MCPHTTPResponse(status: 202)
        case .json(let data): return .json(data)
        }
    }

    /// `GET /mcp/identity?nonce=<hex>`: the proof that this server, at its address, holds the token.
    private func identity(_ request: MCPHTTPRequest) -> MCPHTTPResponse {
        guard request.method == "GET" else { return .text(405, "Use GET.") }
        guard let nonce = request.queryValue("nonce"), MCPFiles.isValidNonce(nonce) else {
            return .text(400, "Send ?nonce= with 32 to 128 hex digits.")
        }
        guard !token.isEmpty, let port = listeningPort else { return .text(503, "No token yet.") }
        return .text(200, MCPFiles.identityProof(token: token, nonce: nonce, authority: "127.0.0.1:\(port)"))
    }

    private func note(_ tool: String, failed: Bool) {
        recentCalls.insert(Call(date: .now, tool: tool, failed: failed), at: 0)
        if recentCalls.count > 20 { recentCalls.removeLast(recentCalls.count - 20) }
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: Connecting

    /// The command that starts the stdio bridge: this executable and `mcp`. Empty when the path is unknown.
    var bridgeCommand: [String] {
        guard let path = Bundle.main.executablePath else { return [] }
        return [path, "mcp"]
    }

    /// Whether this copy of Tagwell runs from a place that goes away: its disk image, or the read-only copy
    /// macOS makes of an app opened straight from a download. The stdio command names this executable.
    var runsFromTemporaryPlace: Bool { Self.isTemporaryPlace(Bundle.main.bundlePath) }

    nonisolated static func isTemporaryPlace(_ path: String) -> Bool {
        path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    /// `claude mcp add` for the stdio bridge, or nil when the executable is unknown.
    var claudeStdioCommand: String? {
        guard !bridgeCommand.isEmpty else { return nil }
        return "claude mcp add --scope user \(Self.clientName) -- " + bridgeCommand.map(Self.shellQuote).joined(separator: " ")
    }

    /// `claude mcp add` for Streamable HTTP, reading the token from its file; nil while the server is off.
    var claudeHTTPCommand: String? {
        guard let url else { return nil }
        return "claude mcp add --scope user --transport http \(Self.clientName) \(url) --header \"Authorization: Bearer $(cat \(Self.shellQuote(tokenFile.path)))\""
    }

    /// Quotes one argument for a POSIX shell.
    static func shellQuote(_ value: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        if !value.isEmpty, value.unicodeScalars.allSatisfy(plain.contains) { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
