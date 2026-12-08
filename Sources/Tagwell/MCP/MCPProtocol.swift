import Foundation

/// One tool of the local MCP server: its name, what it does, its input schema and the work.
struct MCPTool {
    /// What a tool may touch, which decides whether "Allow changes" must be on.
    enum Access: Equatable {
        /// Reads the list, tags or artwork; changes nothing.
        case read
        /// Changes what the window shows (selects files or takes them off the list), never a tag or a file.
        case list
        /// Changes tags, artwork, renames or artists, writes files, or opens files the user did not open
        /// (which lets a client read them): needs "Allow changes".
        case change
    }

    let name: String
    let title: String
    let description: String
    let inputSchema: MCPJSON
    let access: Access
    /// Writes files or throws away edits: `destructiveHint` for the client.
    let destructive: Bool
    /// Calling it twice with the same arguments does what calling it once does.
    let idempotent: Bool
    /// Reaches outside this Mac (YouTube).
    let openWorld: Bool
    let run: (MCPArguments) async throws -> MCPToolOutput

    init(_ name: String, title: String, _ description: String, input: MCPJSON = MCPSchema.object(), access: Access,
         destructive: Bool = false, idempotent: Bool = false, openWorld: Bool = false,
         run: @escaping (MCPArguments) async throws -> MCPToolOutput) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = input
        self.access = access
        self.destructive = destructive
        self.idempotent = idempotent || access == .read
        self.openWorld = openWorld
        self.run = run
    }

    var readOnly: Bool { access == .read }

    var listing: MCPJSON {
        [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": [
                "title": .string(title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "idempotentHint": .bool(idempotent),
                "openWorldHint": .bool(openWorld),
            ],
        ]
    }

    /// The argument names the schema knows.
    var knownArguments: [String] {
        (inputSchema["properties"]?.object?.keys).map { $0.sorted() } ?? []
    }
}

/// What a tool answers: JSON (as text and as structured content), plain text, or an image.
enum MCPToolOutput {
    case json(MCPJSON)
    case text(String)
    case image(Data, mimeType: String, note: MCPJSON)

    var result: MCPJSON {
        switch self {
        case .json(let value):
            var result: [String: MCPJSON] = ["content": [["type": "text", "text": .string(value.jsonText(pretty: true))]]]
            if case .object = value { result["structuredContent"] = value }
            return .object(result)
        case .text(let text):
            return ["content": [["type": "text", "text": .string(text)]]]
        case .image(let data, let mimeType, let note):
            return ["content": [["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType)],
                                ["type": "text", "text": .string(note.jsonText(pretty: true))]]]
        }
    }
}

/// A tool refused or failed: the client sees the message as the tool's answer, with `isError`.
struct MCPToolError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A tool's arguments, with readers that say what is wrong.
struct MCPArguments {
    let values: [String: MCPJSON]

    init(_ values: [String: MCPJSON] = [:]) { self.values = values }

    /// The value, or nil when it is missing or null.
    subscript(key: String) -> MCPJSON? {
        guard let value = values[key], !value.isNull else { return nil }
        return value
    }

    func has(_ key: String) -> Bool { self[key] != nil }

    func string(_ key: String) throws -> String {
        guard let value = self[key] else { throw MCPToolError("'\(key)' is required.") }
        guard let string = value.string else { throw MCPToolError("'\(key)' must be a string.") }
        return string
    }

    func optionalString(_ key: String) throws -> String? { has(key) ? try string(key) : nil }

    func int(_ key: String, default value: Int, range: ClosedRange<Int>) throws -> Int {
        guard let json = self[key] else { return value }
        guard let int = json.int else { throw MCPToolError("'\(key)' must be a whole number.") }
        return min(max(int, range.lowerBound), range.upperBound)
    }

    func bool(_ key: String, default value: Bool) throws -> Bool {
        guard let json = self[key] else { return value }
        guard let bool = json.bool else { throw MCPToolError("'\(key)' must be true or false.") }
        return bool
    }

    /// A list of strings; a single string counts as a list of one.
    func strings(_ key: String) throws -> [String]? {
        guard let value = self[key] else { return nil }
        if let single = value.string { return [single] }
        guard let array = value.array else { throw MCPToolError("'\(key)' must be a list of strings.") }
        return try array.map {
            guard let string = $0.string else { throw MCPToolError("'\(key)' must be a list of strings.") }
            return string
        }
    }

    func object(_ key: String) throws -> [String: MCPJSON] {
        guard let value = self[key] else { throw MCPToolError("'\(key)' is required.") }
        guard let object = value.object else { throw MCPToolError("'\(key)' must be an object.") }
        return object
    }
}

/// Builders for the tools' JSON Schemas.
enum MCPSchema {
    static func object(_ properties: [String: MCPJSON] = [:], required: [String] = []) -> MCPJSON {
        var schema: [String: MCPJSON] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        if !required.isEmpty { schema["required"] = .array(required.map(MCPJSON.string)) }
        return .object(schema)
    }

    static func string(_ description: String, oneOf values: [String]? = nil) -> MCPJSON {
        var schema: [String: MCPJSON] = ["type": "string", "description": .string(description)]
        if let values { schema["enum"] = .array(values.map(MCPJSON.string)) }
        return .object(schema)
    }

    static func integer(_ description: String) -> MCPJSON { ["type": "integer", "description": .string(description)] }
    static func boolean(_ description: String) -> MCPJSON { ["type": "boolean", "description": .string(description)] }
    static func strings(_ description: String) -> MCPJSON {
        ["type": "array", "items": ["type": "string"], "description": .string(description)]
    }
    static func nullableObject(_ properties: [String: MCPJSON], _ description: String) -> MCPJSON {
        ["type": "object", "properties": .object(properties), "additionalProperties": false, "description": .string(description)]
    }
    static func nullableString(_ description: String) -> MCPJSON {
        ["type": ["string", "null"], "description": .string(description)]
    }
}

/// JSON-RPC 2.0 for MCP over Streamable HTTP, answered with plain JSON (no SSE): initialize, ping,
/// tools/list and tools/call. Knows nothing of HTTP; the server and the stdio bridge feed it bodies.
struct MCPDispatcher {
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    let tools: [MCPTool]
    let serverVersion: String
    let instructions: String
    /// Whether "Allow changes" is on, asked at each call so the switch applies at once.
    var allowsChanges: () -> Bool = { true }
    /// Told of every `tools/call` and whether it failed, also the calls inside a batch.
    var onToolCall: (_ tool: String, _ failed: Bool) -> Void = { _, _ in }

    enum Reply: Equatable {
        /// A response body to send with 200.
        case json(Data)
        /// Only notifications or responses came in: 202 without a body.
        case accepted
    }

    func handle(_ body: Data) async -> Reply {
        guard let message = MCPJSON.decode(body) else {
            return .json(Self.error(id: .null, code: -32700, message: "Parse error").data)
        }
        if let batch = message.array {
            var replies: [MCPJSON] = []
            for item in batch { if let reply = await handle(message: item) { replies.append(reply) } }
            return replies.isEmpty ? .accepted : .json(MCPJSON.array(replies).data)
        }
        guard let reply = await handle(message: message) else { return .accepted }
        return .json(reply.data)
    }

    static func serverInfo(version: String) -> MCPJSON {
        ["name": "tagwell", "title": "Tagwell", "version": .string(version),
         "websiteUrl": "https://sherin.dev/tagwell/"]
    }

    static func initializeResult(asked: String?, version: String, instructions: String) -> MCPJSON {
        let asked = asked ?? ""
        return [
            "protocolVersion": .string(protocolVersions.contains(asked) ? asked : protocolVersions[0]),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": serverInfo(version: version),
            "instructions": .string(instructions),
        ]
    }

    private func handle(message: MCPJSON) async -> MCPJSON? {
        guard let method = message["method"]?.string else {
            // A response from the client (the server sends no requests), or nonsense with an id.
            if let id = message["id"], message["result"] == nil, message["error"] == nil {
                return Self.error(id: id, code: -32600, message: "Invalid Request")
            }
            return nil
        }
        guard let id = message["id"] else { return nil } // a notification
        let params = message["params"]?.object ?? [:]
        switch method {
        case "initialize":
            return Self.result(id: id, Self.initializeResult(asked: params["protocolVersion"]?.string,
                                                             version: serverVersion, instructions: instructions))
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": .array(tools.map(\.listing))])
        case "tools/call":
            guard let name = params["name"]?.string else { return Self.error(id: id, code: -32602, message: "Missing tool name") }
            guard let tool = tools.first(where: { $0.name == name }) else {
                onToolCall(name, true)
                return Self.error(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            let result = await call(tool, arguments: params["arguments"]?.object ?? [:])
            onToolCall(name, result["isError"]?.bool == true)
            return Self.result(id: id, result)
        case "resources/list":
            return Self.result(id: id, ["resources": []])
        case "prompts/list":
            return Self.result(id: id, ["prompts": []])
        default:
            return Self.error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func call(_ tool: MCPTool, arguments: [String: MCPJSON]) async -> MCPJSON {
        let unknown = arguments.keys.filter { !tool.knownArguments.contains($0) }.sorted()
        if !unknown.isEmpty {
            let known = tool.knownArguments.isEmpty ? "none" : tool.knownArguments.joined(separator: ", ")
            return Self.failure("Unknown argument \(unknown.map { "'\($0)'" }.joined(separator: ", ")) for \(tool.name). Known: \(known).")
        }
        if tool.access == .change, !allowsChanges() {
            return Self.failure("Changes are off. \(tool.name) opens files or changes tags or files, so the user has to turn on \"Allow changes\" in Tagwell, Settings > Local MCP server. Ask them first; the read tools work without it.")
        }
        do {
            return try await tool.run(MCPArguments(arguments)).result
        } catch {
            return Self.failure((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }

    static func failure(_ message: String) -> MCPJSON {
        ["content": [["type": "text", "text": .string(message)]], "isError": true]
    }

    static func result(id: MCPJSON, _ result: MCPJSON) -> MCPJSON {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: MCPJSON, code: Int, message: String) -> MCPJSON {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
}
