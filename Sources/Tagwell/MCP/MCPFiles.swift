import CryptoKit
import Foundation

/// The files the local MCP server shares with `Tagwell mcp`, in Tagwell's data folder
/// (`~/Library/Application Support/Tagwell`, or `TAGWELL_DATA_DIR`).
nonisolated enum MCPFiles {
    /// The bearer token (64 hex characters). Created on first use with mode 0600; kept across restarts so
    /// configured clients keep working, replaced by "New token…".
    static let tokenFile = "mcp-token"
    /// The URL of the running server, for the stdio bridge. Written when the server starts, removed when it stops.
    static let endpointFile = "mcp-endpoint"
    /// Where the server proves it holds the token without the client sending it:
    /// `GET /mcp/identity?nonce=<hex>` answers ``identityProof(token:nonce:authority:)``.
    static let identityPath = "/mcp/identity"
    /// Points Tagwell at another data folder, for development and tests.
    static let dataDirectoryEnvironment = "TAGWELL_DATA_DIR"

    static func dataDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment[dataDirectoryEnvironment], !custom.isEmpty {
            return URL(filePath: custom, directoryHint: .isDirectory)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Tagwell", directoryHint: .isDirectory)
    }

    // MARK: Token

    /// The token in `directory`, created when it is missing or damaged.
    static func loadOrCreateToken(in directory: URL) throws -> String {
        if let token = try? readToken(in: directory) { return token }
        return try writeNewToken(in: directory)
    }

    /// The token in `directory`; nil when there is no valid one.
    static func readToken(in directory: URL) throws -> String? {
        let text = try String(contentsOf: directory.appending(path: tokenFile), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidToken(text) ? text : nil
    }

    static func isValidToken(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy(\.isHexDigit)
    }

    /// Writes a new random token to `directory` and returns it.
    static func writeNewToken(in directory: URL) throws -> String {
        let token = try randomHex(bytes: 32)
        try writePrivate(token + "\n", to: directory.appending(path: tokenFile))
        return token
    }

    // MARK: Endpoint

    static func writeEndpoint(_ url: String, in directory: URL) throws {
        try writePrivate(url + "\n", to: directory.appending(path: endpointFile))
    }

    static func readEndpoint(in directory: URL) -> String? {
        (try? String(contentsOf: directory.appending(path: endpointFile), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes the endpoint file when it names `url`. A file that names another server belongs to another
    /// Tagwell with the same data folder, which still runs.
    static func removeEndpoint(_ url: String, in directory: URL) {
        guard readEndpoint(in: directory) == url else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: endpointFile))
    }

    /// Writes through a temporary file, readable only by the user.
    private static func writePrivate(_ contents: String, to url: URL) throws {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        // Created with its final mode, so the token is never in a file others can read, not even briefly.
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        do {
            try FileHandle(fileDescriptor: descriptor, closeOnDealloc: true).write(contentsOf: Data(contents.utf8))
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        if rename(temporary.path, url.path) != 0 {
            try? fileManager.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    // MARK: Identity

    /// HMAC-SHA256 with the token as key over the address the server listens on (`127.0.0.1:7466`) and
    /// `nonce`, in hex. The address is part of it, so a relay on another port (a local proxy) cannot pass
    /// the real server's proof off as its own.
    static func identityProof(token: String, nonce: String, authority: String) -> String {
        let message = Data("tagwell-mcp-identity:\(authority):\(nonce)".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: Data(token.utf8)))
        return hex(Data(mac))
    }

    /// What the identity path accepts: 32 to 128 hex digits.
    static func isValidNonce(_ nonce: String) -> Bool {
        (32...128).contains(nonce.count) && nonce.allSatisfy(\.isHexDigit)
    }

    static func randomHex(bytes count: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw CocoaError(.featureUnsupported)
        }
        return hex(Data(bytes))
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
