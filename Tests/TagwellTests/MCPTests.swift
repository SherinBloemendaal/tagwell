import Foundation
import ID3Kit
import Network
@testable import Tagwell
import Testing

/// A JSON-RPC body.
private func rpc(_ message: MCPJSON) -> Data { message.data }

extension MCPJSON {
    subscript(index: Int) -> MCPJSON? {
        guard let array, array.indices.contains(index) else { return nil }
        return array[index]
    }
}

private let audio: [UInt8] = [0xFF, 0xFB, 0x90, 0x64] + Array(repeating: 0, count: 2000)

/// A running server on a free port, with its own data folder, defaults and file list.
@MainActor
private final class Fixture {
    let directory: URL
    let library: Library
    let server: MCPServer
    let session: URLSession

    init(allowChanges: Bool = true) async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "TagwellMCPTests-\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: "TagwellMCPTests-\(UUID().uuidString)")!
        defaults.set(true, forKey: MCPServer.Keys.enabled)
        defaults.set(allowChanges, forKey: MCPServer.Keys.allowChanges)
        library = Library(artistMemory: ArtistMemory(defaults: defaults))
        server = MCPServer(defaults: defaults, dataDirectory: directory.appending(path: "data"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration)
        server.setPort(0)
        server.attach(library)
        try await waitUntil { self.server.url != nil }
    }

    var url: URL { URL(string: server.url!)! }

    var token: String { (try? MCPFiles.readToken(in: server.dataDirectory)) ?? nil ?? "" }

    /// MP3 files named "Set 01.mp3"… with these artists (empty = no tag), in a new folder.
    func makeFiles(_ artists: [String]) throws -> URL {
        let folder = directory.appending(path: "music-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, artist) in artists.enumerated() {
            let url = folder.appending(path: String(format: "Set %02d.mp3", index + 1))
            try Data(audio).write(to: url)
            if !artist.isEmpty {
                var fields = TagFields()
                fields.artist = artist
                try ID3.write(fields, to: url)
            }
        }
        return folder
    }

    /// POSTs a JSON-RPC body; returns the status and the decoded answer.
    func post(_ body: MCPJSON, token: String? = nil, headers: [String: String] = [:]) async throws -> (Int, MCPJSON?) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body.data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token ?? self.token)", forHTTPHeaderField: "Authorization")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        return ((response as! HTTPURLResponse).statusCode, MCPJSON.decode(data))
    }

    /// Calls a tool over HTTP and returns its result.
    func call(_ tool: String, _ arguments: MCPJSON = [:]) async throws -> MCPJSON {
        let (status, reply) = try await post(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                              "params": ["name": .string(tool), "arguments": arguments]])
        #expect(status == 200)
        return try #require(reply?["result"])
    }

    /// A tool's structured answer; fails the test when the tool reported an error.
    func ok(_ tool: String, _ arguments: MCPJSON = [:]) async throws -> MCPJSON {
        let result = try await call(tool, arguments)
        #expect(result["isError"] != true, "\(tool) failed: \(text(result))")
        return result["structuredContent"] ?? .null
    }

    /// The error text of a tool that must fail.
    func fails(_ tool: String, _ arguments: MCPJSON = [:]) async throws -> String {
        let result = try await call(tool, arguments)
        #expect(result["isError"] == true, "\(tool) should have failed")
        return text(result)
    }

    func text(_ result: MCPJSON) -> String {
        result["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? ""
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct TimedOut: Error {}

/// Waits up to five seconds for `condition`, then fails the test.
@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<500 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw TimedOut()
}

/// A port nothing listens on right now.
private func freePort() -> Int {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    defer { close(socket) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(socket, $0, length)
            return getsockname(socket, $0, &length)
        }
    }
    return Int(UInt16(bigEndian: address.sin_port))
}

@MainActor
struct MCPToolTests {
    @Test func `every tool is listed with its hints`() async throws {
        let fixture = try await Fixture()
        let (status, reply) = try await fixture.post(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        #expect(status == 200)
        let tools = try #require(reply?["result"]?["tools"]?.array)
        let byName = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"]!.string!, $0) })
        #expect(Set(byName.keys) == [
            "get_library", "get_file", "get_artwork", "search_youtube", "open", "select_files", "remove_from_list",
            "update_tags", "number_tracks", "titles_from_file_names", "set_artwork", "remove_artwork", "set_rename",
            "revert", "save", "remember_artist", "forget_artist",
        ])
        for name in ["get_library", "get_file", "get_artwork", "search_youtube"] {
            #expect(byName[name]?["annotations"]?["readOnlyHint"] == true, "\(name)")
            #expect(byName[name]?["annotations"]?["destructiveHint"] == false, "\(name)")
        }
        for name in ["save", "revert"] {
            #expect(byName[name]?["annotations"]?["destructiveHint"] == true, "\(name)")
            #expect(byName[name]?["annotations"]?["readOnlyHint"] == false, "\(name)")
        }
        #expect(byName["search_youtube"]?["annotations"]?["openWorldHint"] == true)
        #expect(byName["update_tags"]?["annotations"]?["idempotentHint"] == true)
        for tool in tools {
            #expect(tool["inputSchema"]?["additionalProperties"] == false)
            let description = tool["description"]?.string ?? ""
            #expect(description.count > 20, "\(tool["name"]?.string ?? "?") has no description")
        }
    }

    @Test func `tags change in the window and only save writes them`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(["", "Hardwell"])
        let opened = try await fixture.ok("open", ["paths": [.string(folder.path)]])
        let paths = try #require(opened["files"]?.array).compactMap { $0["path"]?.string }
        #expect(paths.count == 2)
        #expect(fixture.library.files.count == 2)

        let updated = try await fixture.ok("update_tags", [
            "files": .array(paths.map(MCPJSON.string)),
            "changes": ["artist": "Maddix", "album": "Tomorrowland 2024", "comment": nil],
        ])
        #expect(updated["files"]?.array?.allSatisfy { $0["unsaved"] == true } == true)
        // The window's list has the edits; the files on disk do not yet.
        #expect(fixture.library.files.allSatisfy { $0.fields.artist == "Maddix" && $0.isDirty })
        #expect(try ID3.readFields(from: URL(filePath: paths[0])).artist == "")

        let numbered = try await fixture.ok("number_tracks", ["files": .array(paths.reversed().map(MCPJSON.string))])
        #expect(numbered["files"]?.array?.map { $0["tags"]?["track"]?.string } == ["1/2", "2/2"])

        let detail = try await fixture.ok("get_file", ["file": .string(paths[1])])
        #expect(detail["savedTags"]?["artist"] == "Hardwell")
        #expect(detail["changedFields"] == ["artist", "album", "track"])

        let saved = try await fixture.ok("save")
        #expect(saved["saved"]?.array?.count == 2)
        #expect(saved["failed"] == [])
        let onDisk = try ID3.readFields(from: URL(filePath: paths[1]))
        #expect(onDisk.artist == "Maddix")
        #expect(onDisk.album == "Tomorrowland 2024")
        #expect(onDisk.track == "1/2")
        #expect(!fixture.library.hasUnsavedChanges)
        // A save remembers the artist, as ⌘S does.
        #expect(fixture.library.artistMemory.contains("Maddix"))

        let library = try await fixture.ok("get_library", ["artist": "Maddix"])
        #expect(library["matchingFiles"] == 2)
        #expect(library["unsavedFiles"] == 0)
    }

    @Test func `a planned rename happens on save and the answer gives the new path`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(["Armin van Buuren"])
        let path = try #require(try await fixture.ok("open", ["paths": [.string(folder.path)]])["files"]?[0]?["path"]?.string)
        _ = try await fixture.ok("update_tags", ["files": [.string(path)], "changes": ["title": "Live: A State of Trance"]])
        let planned = try await fixture.ok("set_rename", ["files": [.string(path)], "mode": "fromTags"])
        #expect(planned["files"]?[0]?["rename"]?["plannedName"] == "Armin van Buuren - Live- A State of Trance.mp3")

        let saved = try await fixture.ok("save", ["files": [.string(path)]])
        let newPath = try #require(saved["saved"]?[0]?["path"]?.string)
        #expect(newPath.hasSuffix("/Armin van Buuren - Live- A State of Trance.mp3"))
        #expect(FileManager.default.fileExists(atPath: newPath))
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func `changes are refused until the user allows them`() async throws {
        let fixture = try await Fixture(allowChanges: false)
        let folder = try fixture.makeFiles(["Hardwell"])
        // Without "Allow changes" a client reads what the user opened, and opens nothing itself.
        #expect(try await fixture.fails("open", ["paths": [.string(folder.path)]]).contains("Allow changes"))
        #expect(fixture.library.files.isEmpty)
        fixture.library.add([folder])
        let path = try #require(fixture.library.files.first?.url.path)
        _ = try await fixture.ok("get_file", ["file": .string(path)])
        _ = try await fixture.ok("select_files", ["files": [.string(path)]])

        let refusal = try await fixture.fails("update_tags", ["files": [.string(path)], "changes": ["artist": "Maddix"]])
        #expect(refusal.contains("Allow changes"))
        #expect(try await fixture.fails("save").contains("Allow changes"))
        #expect(fixture.library.files[0].fields.artist == "Hardwell")

        // The switch applies to the next call.
        fixture.server.allowsChanges = true
        _ = try await fixture.ok("update_tags", ["files": [.string(path)], "changes": ["artist": "Maddix"]])
        #expect(fixture.library.files[0].fields.artist == "Maddix")
    }

    @Test func `bad input is refused with a reason`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(["Hardwell", "Maddix"])
        let files = try #require(try await fixture.ok("open", ["paths": [.string(folder.path)]])["files"]?.array)
        let ids = files.compactMap { $0["id"] }

        #expect(try await fixture.fails("get_library", ["serach": "x"]).contains("Unknown argument 'serach'"))
        #expect(try await fixture.fails("update_tags", ["files": .array(ids), "changes": ["artits": "x"]])
            .contains("Unknown field 'artits'"))
        #expect(try await fixture.fails("update_tags", ["files": .array(ids), "changes": ["artist": true]])
            .contains("must be a string"))
        #expect(try await fixture.fails("get_file", ["file": "/nowhere/else.mp3"]).contains("Not in Tagwell's list"))
        #expect(try await fixture.fails("set_artwork", ["files": .array(ids), "youTube": "abc", "fromFileNames": true])
            .contains("exactly one"))
        #expect(try await fixture.fails("set_rename", ["files": .array(ids), "mode": "custom", "name": "Same"])
            .contains("one file at a time"))
        #expect(try await fixture.fails("open", ["paths": ["/nowhere/at/all"]]).contains("Not found"))
        #expect(try await fixture.fails("get_artwork", ["file": ids[0]]).contains("no cover art"))
        // Nothing was changed by any of it.
        #expect(!fixture.library.hasUnsavedChanges)
    }

    @Test func `open finds files off the main actor and within bounds`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(["Hardwell", "Maddix", "Tiësto"])
        let nested = folder.appending(path: "more")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(audio).write(to: nested.appending(path: "Deep.MP3"))
        try Data("notes".utf8).write(to: nested.appending(path: "notes.txt"))

        // A folder and a file inside it: each file once, the folder's files sorted by path.
        let found = try await MP3Scan.files(at: [folder, folder.appending(path: "Set 02.mp3")])
        #expect(found.map(\.lastPathComponent) == ["Deep.MP3", "Set 01.mp3", "Set 02.mp3", "Set 03.mp3"])

        await #expect(throws: MP3Scan.TooMuch.self) { try await MP3Scan.files(at: [folder], maxFiles: 3) }
        await #expect(throws: MP3Scan.TooMuch.self) { try await MP3Scan.files(at: [folder], maxEntries: 2) }
        #expect(try await MP3Scan.files(at: [folder], maxFiles: 4, maxEntries: 6).count == 4)

        let opened = try await fixture.ok("open", ["paths": [.string(folder.path)]])
        #expect(opened["files"]?.array?.count == 4)
        #expect(fixture.library.selection.count == 4)
    }

    @Test func `a rename is not planned while a save runs`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(Array(repeating: "Hardwell", count: 20))
        let paths = try #require(try await fixture.ok("open", ["paths": [.string(folder.path)]])["files"]?.array)
            .compactMap { $0["path"]?.string }.map(MCPJSON.string)
        _ = try await fixture.ok("update_tags", ["files": .array(paths), "changes": ["genre": "Trance"]])

        let library = fixture.library
        let rename = try #require(fixture.server.tools.first { $0.name == "set_rename" })
        let saving = Task { await library.saveReporting(library.files) }
        for _ in 0..<1000 where !library.isSaving { await Task.yield() }
        try #require(library.isSaving)
        await #expect(throws: MCPToolError.self) {
            _ = try await rename.run(MCPArguments(["files": .array(paths), "mode": "fromTags"]))
        }
        #expect(await saving.value.saved.count == 20)
        #expect(library.files.allSatisfy { $0.rename == .keep })
    }

    @Test func `an image path must be a file of a sane size`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(["Hardwell"])
        let path = try #require(try await fixture.ok("open", ["paths": [.string(folder.path)]])["files"]?[0]?["path"]?.string)
        #expect(try await fixture.fails("set_artwork", ["files": [.string(path)], "imagePath": .string(folder.path)])
            .contains("not a file"))
        let huge = folder.appending(path: "huge.png")
        #expect(FileManager.default.createFile(atPath: huge.path, contents: nil))
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(Artwork.maxImageFileSize) + 1)
        try handle.close()
        #expect(try await fixture.fails("set_artwork", ["files": [.string(path)], "imagePath": .string(huge.path)])
            .contains("larger than"))
        #expect(!fixture.library.hasUnsavedChanges)
    }

    @Test func `calls in a batch show under the last requests`() async throws {
        let fixture = try await Fixture()
        let (status, reply) = try await fixture.post([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "get_library", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 2, "method": "ping"],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "get_file", "arguments": ["file": "/nowhere.mp3"]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "nope"]],
        ])
        #expect(status == 200)
        #expect(reply?.array?.count == 4)
        // Newest first.
        #expect(fixture.server.recentCalls.map(\.tool) == ["nope", "get_file", "get_library"])
        #expect(fixture.server.recentCalls.map(\.failed) == [true, true, false])
    }

    @Test func `remove from list leaves unsaved files and the disk alone`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(["Hardwell", "Maddix"])
        let paths = try #require(try await fixture.ok("open", ["paths": [.string(folder.path)]])["files"]?.array)
            .compactMap { $0["path"]?.string }
        _ = try await fixture.ok("update_tags", ["files": [.string(paths[0])], "changes": ["genre": "Trance"]])

        #expect(try await fixture.fails("remove_from_list", ["files": .array(paths.map(MCPJSON.string))])
            .contains("unsaved changes"))
        #expect(fixture.library.files.count == 2)

        _ = try await fixture.ok("remove_from_list", ["files": [.string(paths[1])]])
        #expect(fixture.library.files.map(\.url.path) == [paths[0]])
        #expect(FileManager.default.fileExists(atPath: paths[1]))

        _ = try await fixture.ok("revert", ["files": [.string(paths[0])]])
        #expect(!fixture.library.hasUnsavedChanges)
    }

    @Test func `cover art from an image file comes back as an image`() async throws {
        let fixture = try await Fixture()
        let folder = try fixture.makeFiles(["Hardwell"])
        let path = try #require(try await fixture.ok("open", ["paths": [.string(folder.path)]])["files"]?[0]?["path"]?.string)
        let image = folder.appending(path: "cover.png")
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYPj/HwADAgH/aGgxXAAAAABJRU5ErkJggg==")!.write(to: image)

        let set = try await fixture.ok("set_artwork", ["files": [.string(path)], "imagePath": .string(image.path)])
        #expect(set["files"]?[0]?["artwork"]?["mimeType"] == "image/png")

        let result = try await fixture.call("get_artwork", ["file": .string(path)])
        #expect(result["content"]?[0]?["type"] == "image")
        #expect(result["content"]?[0]?["mimeType"] == "image/png")

        _ = try await fixture.ok("remove_artwork", ["files": [.string(path)]])
        #expect(fixture.library.files[0].fields.artwork == nil)
    }

    @Test func `artists are remembered and forgotten`() async throws {
        let fixture = try await Fixture()
        let remembered = try await fixture.ok("remember_artist", ["name": "  Charlotte de Witte "])
        #expect(remembered["artists"] == ["Charlotte de Witte"])
        #expect(fixture.library.artistMemory.contains("Charlotte de Witte"))
        let forgotten = try await fixture.ok("forget_artist", ["name": "Charlotte de Witte"])
        #expect(forgotten["artists"] == [])
    }
}

@MainActor
struct MCPServerTests {
    @Test func `only the token holder without a browser origin gets in`() async throws {
        let fixture = try await Fixture()
        let list: MCPJSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]
        #expect(try await fixture.post(list, token: "wrong").0 == 401)
        #expect(try await fixture.post(list, headers: ["Origin": "http://localhost:3000"]).0 == 403)
        #expect(try await fixture.post(list).0 == 200)

        let port = try #require(fixture.server.listeningPort)
        func respond(_ path: String = "/mcp", headers: [String: String]) async -> Int {
            await fixture.server.respond(to: MCPHTTPRequest(method: "POST", path: path, headers: headers, body: list.data)).status
        }
        let token = "Bearer \(fixture.token)"
        // DNS rebinding: a page on another name that resolves to 127.0.0.1.
        #expect(await respond(headers: ["host": "evil.example:\(port)", "authorization": token]) == 403)
        #expect(await respond(headers: ["host": "localhost:\(port)", "authorization": token]) == 200)
        #expect(await respond(headers: ["host": "127.0.0.1:\(port)", "authorization": token, "origin": "null"]) == 403)
        #expect(await respond("/other", headers: ["host": "127.0.0.1:\(port)", "authorization": token]) == 404)
        #expect(await respond(headers: ["host": "127.0.0.1:\(port)"]) == 401)
    }

    @Test func `the server proves it holds the token without receiving it`() async throws {
        let fixture = try await Fixture()
        let nonce = String(repeating: "ab", count: 16)
        var components = URLComponents(url: fixture.url, resolvingAgainstBaseURL: false)!
        components.path = MCPFiles.identityPath
        components.query = "nonce=\(nonce)"
        let (data, response) = try await fixture.session.data(from: components.url!)
        #expect((response as! HTTPURLResponse).statusCode == 200)
        let port = try #require(fixture.server.listeningPort)
        let expected = MCPFiles.identityProof(token: fixture.token, nonce: nonce, authority: "127.0.0.1:\(port)")
        #expect(String(decoding: data, as: UTF8.self) == expected)
        // The address is part of the proof, so a relay on another port cannot pass it on.
        #expect(expected != MCPFiles.identityProof(token: fixture.token, nonce: nonce, authority: "127.0.0.1:1"))

        components.query = "nonce=short"
        #expect((try await fixture.session.data(from: components.url!).1 as! HTTPURLResponse).statusCode == 400)
    }

    @Test func `the controller starts moves renews and stops`() async throws {
        let fixture = try await Fixture()
        let data = fixture.server.dataDirectory
        let firstURL = try #require(fixture.server.url)
        #expect(MCPFiles.readEndpoint(in: data) == firstURL)
        let attributes = try FileManager.default.attributesOfItem(atPath: data.appending(path: MCPFiles.tokenFile).path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        // A new token applies to the next request.
        let oldToken = fixture.token
        try fixture.server.renewToken()
        #expect(fixture.token != oldToken)
        #expect(try await fixture.post(["jsonrpc": "2.0", "id": 1, "method": "ping"], token: oldToken).0 == 401)
        #expect(try await fixture.post(["jsonrpc": "2.0", "id": 1, "method": "ping"]).0 == 200)

        // Moving to another port moves the endpoint file with it.
        let newPort = freePort()
        fixture.server.setPort(newPort)
        try await waitUntil { fixture.server.listeningPort == newPort }
        #expect(MCPFiles.readEndpoint(in: data) == "http://127.0.0.1:\(newPort)/mcp")
        #expect(try await fixture.post(["jsonrpc": "2.0", "id": 1, "method": "ping"]).0 == 200)

        // Off removes the endpoint file; on again keeps the token.
        let token = fixture.token
        fixture.server.isEnabled = false
        #expect(fixture.server.url == nil)
        #expect(MCPFiles.readEndpoint(in: data) == nil)
        fixture.server.isEnabled = true
        try await waitUntil { fixture.server.url != nil }
        #expect(fixture.token == token)
        #expect(MCPFiles.readEndpoint(in: data) == fixture.server.url)

        fixture.server.stop()
        #expect(MCPFiles.readEndpoint(in: data) == nil)
    }

    @Test func `a second Tagwell on a taken port leaves the first one's endpoint alone`() async throws {
        let first = try await Fixture()
        let port = try #require(first.server.listeningPort)
        let defaults = UserDefaults(suiteName: "TagwellMCPTests-\(UUID().uuidString)")!
        defaults.set(true, forKey: MCPServer.Keys.enabled)
        defaults.set(port, forKey: MCPServer.Keys.port)
        let second = MCPServer(defaults: defaults, dataDirectory: first.server.dataDirectory)
        second.attach(Library(artistMemory: ArtistMemory(defaults: defaults)))
        try await waitUntil { if case .failed = second.state { true } else { false } }
        second.stop()
        #expect(MCPFiles.readEndpoint(in: first.server.dataDirectory) == first.server.url)
    }

    @Test func `idle connections are closed and the connection limit holds`() async throws {
        #expect(MCPHTTPListener.defaultRequestTimeout == .seconds(30))
        #expect(MCPHTTPListener.defaultMaxConnections == 64)
        let listener = MCPHTTPListener(requestTimeout: .milliseconds(300), maxConnections: 2) { _ in .text(200, "ok") }
        listener.start(port: 0)
        defer { listener.stop() }
        try await waitUntil { if case .running = listener.state { true } else { false } }
        guard case .running(let port) = listener.state else { return }

        // Three clients that connect and send nothing.
        let clients = (0..<3).map { _ in
            NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        }
        clients.forEach { $0.start(queue: .main) }
        defer { clients.forEach { $0.cancel() } }
        try await waitUntil { listener.connectionCount == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(listener.connectionCount == 2) // the third was closed at once
        // After the timeout the silent ones are gone too.
        try await waitUntil { listener.connectionCount == 0 }
    }

    @Test func `a copy on the disk image or a translocated one counts as temporary`() {
        #expect(MCPServer.isTemporaryPlace("/Volumes/Tagwell/Tagwell.app"))
        #expect(MCPServer.isTemporaryPlace("/private/var/folders/ab/T/AppTranslocation/1234/d/Tagwell.app"))
        #expect(!MCPServer.isTemporaryPlace("/Applications/Tagwell.app"))
        #expect(!MCPServer.isTemporaryPlace("/Users/me/Applications/Tagwell.app"))
    }

    @Test func `connect commands quote paths for the shell`() {
        #expect(MCPServer.shellQuote("/Applications/Tagwell.app/Contents/MacOS/Tagwell") == "/Applications/Tagwell.app/Contents/MacOS/Tagwell")
        #expect(MCPServer.shellQuote("/Users/me/Library/Application Support/Tagwell/mcp-token") == "'/Users/me/Library/Application Support/Tagwell/mcp-token'")
        #expect(MCPServer.shellQuote("it's") == "'it'\\''s'")
    }
}

@MainActor
struct MCPBridgeTests {
    private func lines(_ data: Data?) -> MCPJSON? { data.flatMap(MCPJSON.decode) }

    @Test func `the stdio bridge forwards to the running app`() async throws {
        let fixture = try await Fixture()
        let bridge = MCPBridge(dataDirectory: fixture.server.dataDirectory)
        let initialize = lines(await bridge.handle(rpc(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                                            "params": ["protocolVersion": "2025-06-18"]])))
        #expect(initialize?["result"]?["serverInfo"]?["name"] == "tagwell")
        #expect(initialize?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(await bridge.handle(rpc(["jsonrpc": "2.0", "method": "notifications/initialized"])) == nil)

        let tools = lines(await bridge.handle(rpc(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])))
        #expect(tools?["result"]?["tools"]?.array?.count == fixture.server.tools.count)

        let folder = try fixture.makeFiles(["Hardwell"])
        let opened = lines(await bridge.handle(rpc(["jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                                        "params": ["name": "open", "arguments": ["paths": [.string(folder.path)]]]])))
        #expect(opened?["result"]?["isError"] == nil)
        #expect(fixture.library.files.count == 1)
    }

    @Test func `a call right after a new token still runs once`() async throws {
        let fixture = try await Fixture()
        let bridge = MCPBridge(dataDirectory: fixture.server.dataDirectory)
        _ = await bridge.handle(rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/list"]))
        try fixture.server.renewToken()
        _ = try await fixture.ok("remember_artist", ["name": "A"]) // the fixture reads the new token itself
        let reply = lines(await bridge.handle(rpc(["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                                       "params": ["name": "remember_artist", "arguments": ["name": "B"]]])))
        #expect(reply?["result"]?["isError"] == nil)
        #expect(fixture.library.artistMemory.names == ["A", "B"])
    }

    @Test func `the bridge says Tagwell is not running`() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TagwellMCPTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let bridge = MCPBridge(dataDirectory: directory)
        let reply = lines(await bridge.handle(rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])))
        #expect(reply?["error"]?["message"]?.string == MCPBridge.notRunning)
    }

    @Test func `the bridge never sends the token to a program that took the port`() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TagwellMCPTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        // Another program on the port: it answers everything, without the proof.
        var sawToken = false
        let impostor = MCPHTTPListener { request in
            if request.headers["authorization"] != nil { sawToken = true }
            return .text(200, "not a proof")
        }
        impostor.start(port: 0)
        defer { impostor.stop() }
        try await waitUntil { if case .running = impostor.state { true } else { false } }
        guard case .running(let port) = impostor.state else { return }
        _ = try MCPFiles.writeNewToken(in: directory)
        try MCPFiles.writeEndpoint("http://127.0.0.1:\(port)/mcp", in: directory)

        let bridge = MCPBridge(dataDirectory: directory)
        let reply = lines(await bridge.handle(rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                       "params": ["name": "save", "arguments": [:]]])))
        #expect(reply?["error"]?["message"]?.string?.contains("not Tagwell") == true)
        #expect(!sawToken)
    }

    @Test func `the bridge refuses a relay in front of Tagwell`() async throws {
        let fixture = try await Fixture()
        let directory = FileManager.default.temporaryDirectory.appending(path: "TagwellMCPTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        // A proxy on another port that passes the identity check on to the real Tagwell.
        let real = fixture.url
        let session = fixture.session
        var sawToken = false
        let relay = MCPHTTPListener { request in
            if request.headers["authorization"] != nil { sawToken = true }
            var components = URLComponents(url: real, resolvingAgainstBaseURL: false)!
            components.path = request.path
            components.query = request.query.isEmpty ? nil : request.query
            guard let (data, _) = try? await session.data(from: components.url!) else { return .text(502, "") }
            return MCPHTTPResponse(status: 200, body: data)
        }
        relay.start(port: 0)
        defer { relay.stop() }
        try await waitUntil { if case .running = relay.state { true } else { false } }
        guard case .running(let port) = relay.state else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.server.tokenFile, to: directory.appending(path: MCPFiles.tokenFile))
        try MCPFiles.writeEndpoint("http://127.0.0.1:\(port)/mcp", in: directory)

        let bridge = MCPBridge(dataDirectory: directory)
        let reply = lines(await bridge.handle(rpc(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])))
        #expect(reply?["error"]?["message"]?.string?.contains("not Tagwell") == true)
        #expect(!sawToken)
    }
}

struct MCPProtocolTests {
    @Test func `requests are parsed only when the body is in`() {
        let head = "POST /mcp/identity?nonce=ab&x=1 HTTP/1.1\r\nHost: 127.0.0.1:7466\r\nContent-Length: 7\r\n\r\n"
        #expect(MCPHTTPRequest.parse(Data((head + "{\"a\"").utf8)) == .incomplete)
        guard case .request(let request) = MCPHTTPRequest.parse(Data((head + "{\"a\":1}").utf8)) else {
            Issue.record("Not parsed")
            return
        }
        #expect(request.path == "/mcp/identity")
        #expect(request.queryValue("nonce") == "ab")
        #expect(request.headers["host"] == "127.0.0.1:7466")
        #expect(MCPHTTPRequest.parse(Data("NONSENSE\r\n\r\n".utf8)) == .invalid(status: 400))
        #expect(MCPHTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n".utf8)) == .invalid(status: 413))
        #expect(MCPHTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) == .invalid(status: 411))
        // A length that is not one whole number is refused, not read as "no body".
        for length in ["abc", "-1", "", "7, 7", "+7", "7.0"] {
            #expect(MCPHTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: \(length)\r\n\r\n1234567".utf8)) == .invalid(status: 400), "\(length)")
        }
        #expect(MCPHTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 7\r\nContent-Length: 7\r\n\r\n1234567".utf8)) == .invalid(status: 400))
    }

    @Test func `only loopback names pass the host check`() {
        #expect(MCPHTTPGuard.isLoopbackHost("127.0.0.1:7466"))
        #expect(MCPHTTPGuard.isLoopbackHost("LOCALHOST"))
        #expect(!MCPHTTPGuard.isLoopbackHost("evil.example:7466"))
        #expect(!MCPHTTPGuard.isLoopbackHost("127.0.0.1.evil.example"))
        #expect(!MCPHTTPGuard.isLoopbackHost(nil))
    }

    @MainActor
    @Test func `notifications get no answer and batches get one each`() async {
        let dispatcher = MCPDispatcher(tools: [], serverVersion: "1", instructions: "")
        #expect(await dispatcher.handle(rpc(["jsonrpc": "2.0", "method": "notifications/initialized"])) == .accepted)
        guard case .json(let data) = await dispatcher.handle(rpc([
            ["jsonrpc": "2.0", "id": 1, "method": "ping"],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "nope"],
        ])) else {
            Issue.record("No answer")
            return
        }
        let replies = MCPJSON.decode(data)?.array
        #expect(replies?.count == 2)
        #expect(replies?[1]["error"]?["code"] == -32601)
    }
}
