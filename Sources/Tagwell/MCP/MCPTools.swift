import Foundation
import ID3Kit

/// The MCP tools. Each one calls the same `Library` and `EditableFile` code as the window's buttons and
/// menus, so the window shows every change at once, edits wait as unsaved changes (the orange dot), and
/// only `save` writes files, through the same safe save as ⌘S.
enum MCPTools {
    static let instructions = """
        Tagwell is a small Mac app for editing MP3 tags. These tools work on the files open in its window: \
        read their tags and cover art, open more files or folders, change tags, number tracks, set cover art \
        (from an image file or a YouTube thumbnail), plan renames, and save. Start with get_library. \
        Changes wait as unsaved edits in the window, exactly like edits the user types, until save writes them; \
        the user sees every change at once and can revert it. A save only rewrites the changed fields: the audio \
        and the rest of the tag stay as they were, and an existing file is never overwritten by a rename. \
        Files are named by their id or their absolute path; ids last until Tagwell quits, and a rename changes \
        the path, so use the path each answer gives. Tools that open files or change tags or files need "Allow changes" \
        in Tagwell, Settings > Local MCP server; when it is off they say so, and only the user can turn it on. \
        Ask the user before you save many files or throw away their unsaved edits with revert.
        """

    static let tagFieldNames = ["title", "artist", "album", "albumArtist", "composer", "genre", "year", "track", "disc", "comment"]

    static func all(library: @escaping () -> Library?) -> [MCPTool] {
        let context = Context(library: library)
        return readTools(context) + listTools(context) + tagTools(context) + artworkTools(context)
            + renameAndSaveTools(context) + artistTools(context)
    }

    /// What the tools reach: the window's file list.
    struct Context {
        let library: () -> Library?

        func open() throws -> Library {
            guard let library = library() else { throw MCPToolError("Tagwell's window is not open yet.") }
            return library
        }

        /// The files named by id or path, in the order given. Every name must match a file in the list.
        func files(_ arguments: MCPArguments, key: String = "files") throws -> [EditableFile] {
            let library = try open()
            guard let names = try arguments.strings(key), !names.isEmpty else {
                throw MCPToolError("'\(key)' is required: file ids or absolute paths from get_library.")
            }
            var found: [EditableFile] = []
            var unknown: [String] = []
            for name in names {
                if let file = Self.find(name, in: library.files) {
                    if !found.contains(where: { $0 === file }) { found.append(file) }
                } else {
                    unknown.append(name)
                }
            }
            guard unknown.isEmpty else {
                throw MCPToolError("Not in Tagwell's list: \(unknown.joined(separator: ", ")). Use ids or paths from get_library, or open the files first.")
            }
            return found
        }

        func file(_ arguments: MCPArguments) throws -> EditableFile {
            let library = try open()
            let name = try arguments.string("file")
            guard let file = Self.find(name, in: library.files) else {
                throw MCPToolError("Not in Tagwell's list: \(name). Use an id or path from get_library, or open the file first.")
            }
            return file
        }

        static func find(_ name: String, in files: [EditableFile]) -> EditableFile? {
            if let id = UUID(uuidString: name), let file = files.first(where: { $0.id == id }) { return file }
            let path = MCPTools.expand(name).path
            return files.first { $0.url.path == path }
        }
    }

    /// An absolute path, with `~` expanded, as a standardized file URL.
    static func expand(_ path: String) -> URL {
        URL(filePath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    // MARK: JSON

    static func tags(_ fields: TagFields) -> MCPJSON {
        [
            "title": .string(fields.title), "artist": .string(fields.artist), "album": .string(fields.album),
            "albumArtist": .string(fields.albumArtist), "composer": .string(fields.composer), "genre": .string(fields.genre),
            "year": .string(fields.year), "track": .string(fields.track), "disc": .string(fields.disc),
            "comment": .string(fields.comment),
        ]
    }

    static func artwork(_ artwork: Artwork?) -> MCPJSON {
        guard let artwork else { return .null }
        return ["mimeType": .string(artwork.mimeType), "bytes": MCPJSON(artwork.data.count)]
    }

    static func rename(_ file: EditableFile) -> MCPJSON {
        var json: [String: MCPJSON] = ["plannedName": MCPJSON(file.plannedName)]
        switch file.rename {
        case .keep: json["mode"] = "keep"
        case .fromTags: json["mode"] = "fromTags"
        case .custom(let name):
            json["mode"] = "custom"
            json["name"] = .string(name)
        }
        return .object(json)
    }

    /// One file as the tools show it. `detail` adds the saved tags and which fields differ.
    static func json(_ file: EditableFile, library: Library, detail: Bool = false) -> MCPJSON {
        var json: [String: MCPJSON] = [
            "id": .string(file.id.uuidString),
            "path": .string(file.url.path),
            "name": .string(file.name),
            "unsaved": .bool(file.isDirty),
            "selected": .bool(library.selection.contains(file.id)),
            "tags": tags(file.fields),
            "artwork": artwork(file.fields.artwork),
            "rename": rename(file),
        ]
        if detail {
            json["savedTags"] = tags(file.saved)
            json["savedArtwork"] = artwork(file.saved.artwork)
            json["changedFields"] = .array(changedFields(file).map(MCPJSON.string))
        }
        return .object(json)
    }

    static func changedFields(_ file: EditableFile) -> [String] {
        let now = tags(file.fields), saved = tags(file.saved)
        var changed = tagFieldNames.filter { now[$0] != saved[$0] }
        if file.fields.artwork != file.saved.artwork { changed.append("artwork") }
        return changed
    }

    static func files(_ files: [EditableFile], library: Library) -> MCPJSON {
        ["files": .array(files.map { json($0, library: library) })]
    }

    // MARK: Reading

    static func readTools(_ context: Context) -> [MCPTool] {
        [
            MCPTool("get_library", title: "Get library",
                    "The files open in Tagwell with their tags (artwork as type and size only), the artist folders of the sidebar and what is unsaved. Filter with search (words in the file name or tags, any order), artist (an artist folder; empty string for files without an artist) or unsavedOnly. Lists at most limit files from offset.",
                    input: MCPSchema.object([
                        "search": MCPSchema.string("Words that must all appear in the file name or tags."),
                        "artist": MCPSchema.string("Only this artist's files; an empty string for files without an artist."),
                        "unsavedOnly": MCPSchema.boolean("Only files with unsaved changes."),
                        "offset": MCPSchema.integer("Files to skip (default 0)."),
                        "limit": MCPSchema.integer("Files to list, 1 to 500 (default 200)."),
                    ]),
                    access: .read) { arguments in
                let library = try context.open()
                var files = library.files
                if let search = try arguments.optionalString("search")?.trimmingCharacters(in: .whitespaces), !search.isEmpty {
                    files = files.filter { $0.matches(search) }
                }
                if let artist = try arguments.optionalString("artist") {
                    files = files.filter { $0.fields.artist == artist }
                }
                if try arguments.bool("unsavedOnly", default: false) {
                    files = files.filter(\.isDirty)
                }
                let offset = try arguments.int("offset", default: 0, range: 0...Int.max)
                let limit = try arguments.int("limit", default: 200, range: 1...500)
                let page = Array(files.dropFirst(offset).prefix(limit))
                let artists: [MCPJSON] = library.artistNames.map { name in
                    ["name": .string(name), "files": MCPJSON(library.fileCount(for: .artist(name))),
                     "remembered": .bool(library.artistMemory.contains(name))]
                }
                return .json([
                    "totalFiles": MCPJSON(library.files.count),
                    "matchingFiles": MCPJSON(files.count),
                    "offset": MCPJSON(offset),
                    "files": .array(page.map { json($0, library: library) }),
                    "unsavedFiles": MCPJSON(library.unsavedCount),
                    "filesWithoutArtist": MCPJSON(library.fileCount(for: .noArtist)),
                    "artists": .array(artists),
                    "saving": .bool(library.isSaving),
                ])
            },

            MCPTool("get_file", title: "Get file",
                    "One file: its tags as edited now, the tags saved in the file, which fields differ, its cover art (type and size) and the name it gets when saved.",
                    input: MCPSchema.object(["file": MCPSchema.string("File id or absolute path.")], required: ["file"]),
                    access: .read) { arguments in
                let library = try context.open()
                return .json(json(try context.file(arguments), library: library, detail: true))
            },

            MCPTool("get_artwork", title: "Get cover art",
                    "A file's cover art as an image, as edited now (saved: true for the art saved in the file).",
                    input: MCPSchema.object([
                        "file": MCPSchema.string("File id or absolute path."),
                        "saved": MCPSchema.boolean("The art saved in the file instead of the edited one."),
                    ], required: ["file"]),
                    access: .read) { arguments in
                let file = try context.file(arguments)
                let saved = try arguments.bool("saved", default: false)
                guard let artwork = saved ? file.saved.artwork : file.fields.artwork else {
                    throw MCPToolError("\(file.name) has no \(saved ? "saved " : "")cover art.")
                }
                return .image(artwork.data, mimeType: artwork.mimeType,
                              note: ["file": .string(file.url.path), "bytes": MCPJSON(artwork.data.count)])
            },

            MCPTool("search_youtube", title: "Search YouTube",
                    "Searches YouTube for videos, for example the track's artist and title, to use a video's thumbnail as cover art with set_artwork. Needs yt-dlp (brew install yt-dlp).",
                    input: MCPSchema.object([
                        "query": MCPSchema.string("What to search for."),
                        "count": MCPSchema.integer("Results, 1 to 30 (default 10)."),
                    ], required: ["query"]),
                    access: .read, openWorld: true) { arguments in
                let query = try arguments.string("query").trimmingCharacters(in: .whitespaces)
                guard !query.isEmpty else { throw MCPToolError("'query' is empty.") }
                let count = try arguments.int("count", default: YouTubeSearch.pageSize, range: 1...YouTubeSearch.batchSize)
                let videos = try await YouTubeSearch.search(query, count: count)
                return .json(["videos": .array(videos.map { video in
                    ["id": .string(video.id), "title": .string(video.title), "channel": MCPJSON(video.channel),
                     "duration": MCPJSON(video.formattedDuration), "url": .string(YouTube.watchURL(for: video.id))]
                })])
            },
        ]
    }

    // MARK: The list

    static func listTools(_ context: Context) -> [MCPTool] {
        [
            MCPTool("open", title: "Open files",
                    "Adds MP3 files, and the MP3 files inside folders (with subfolders), to Tagwell's list and selects them, as ⌘O does. Files already open are selected, not added twice. Nothing is changed on disk. At most \(MP3Scan.maxFiles) files a call: open one album or artist folder, not a whole disk. Needs \"Allow changes\", because it lets tools read files the user did not open.",
                    input: MCPSchema.object(["paths": MCPSchema.strings("Absolute paths of MP3 files or folders (~ works).")], required: ["paths"]),
                    access: .change) { arguments in
                let library = try context.open()
                guard let paths = try arguments.strings("paths"), !paths.isEmpty else { throw MCPToolError("'paths' is required.") }
                let urls = paths.map(expand)
                let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
                guard missing.isEmpty else { throw MCPToolError("Not found: \(missing.joined(separator: ", ")).") }
                let mp3s = try await MP3Scan.files(at: urls)
                guard !mp3s.isEmpty else { throw MCPToolError("There are no MP3 files at those paths.") }
                let wanted = Set(mp3s.map(\.path))
                let failures = library.add(mp3s: mp3s)
                let opened = library.files.filter { wanted.contains($0.url.path) }
                return .json([
                    "files": .array(opened.map { json($0, library: library) }),
                    "notOpened": .array(failures.map { ["name": .string($0.name), "reason": .string($0.message)] }),
                ])
            },

            MCPTool("select_files", title: "Show files",
                    "Shows these files in Tagwell's window: All Files, no search, and these files selected, so the user sees them in the editor.",
                    input: MCPSchema.object(["files": MCPSchema.strings("File ids or absolute paths.")], required: ["files"]),
                    access: .list, idempotent: true) { arguments in
                let library = try context.open()
                let files = try context.files(arguments)
                library.show(files)
                return .json(["selected": MCPJSON(files.count)])
            },

            MCPTool("remove_from_list", title: "Remove from list",
                    "Takes files off Tagwell's list. The files on disk are not touched. Files with unsaved changes are refused: save or revert them first.",
                    input: MCPSchema.object(["files": MCPSchema.strings("File ids or absolute paths.")], required: ["files"]),
                    access: .list) { arguments in
                let library = try context.open()
                let files = try context.files(arguments)
                let unsaved = files.filter(\.isDirty)
                guard unsaved.isEmpty else {
                    throw MCPToolError("These files have unsaved changes, so they stay: \(unsaved.map(\.url.path).joined(separator: ", ")). Save or revert them first.")
                }
                guard !library.isSaving else { throw MCPToolError("Tagwell is saving; try again when it is done.") }
                library.discard(files)
                return .json(["removed": MCPJSON(files.count)])
            },
        ]
    }

    // MARK: Tags

    /// Applies `changes` (field: string, or null / "" to clear) to every file, after checking all of it.
    static func apply(_ changes: [String: MCPJSON], to files: [EditableFile]) throws {
        guard !changes.isEmpty else { throw MCPToolError("'changes' is empty. Fields: \(tagFieldNames.joined(separator: ", ")).") }
        var values: [WritableKeyPath<TagFields, String>: String] = [:]
        for (name, value) in changes {
            guard let keyPath = fieldKeyPath(name) else {
                throw MCPToolError("Unknown field '\(name)'. Fields: \(tagFieldNames.joined(separator: ", ")). Cover art goes through set_artwork.")
            }
            switch value {
            case .null: values[keyPath] = ""
            case .string(let text): values[keyPath] = text
            case .number where value.int != nil: values[keyPath] = String(value.int!)
            default: throw MCPToolError("'\(name)' must be a string, or null to clear it.")
            }
        }
        for file in files {
            for (keyPath, value) in values { file.fields[keyPath: keyPath] = value }
        }
    }

    static func fieldKeyPath(_ name: String) -> WritableKeyPath<TagFields, String>? {
        switch name {
        case "title": \.title
        case "artist": \.artist
        case "album": \.album
        case "albumArtist": \.albumArtist
        case "composer": \.composer
        case "genre": \.genre
        case "year": \.year
        case "track": \.track
        case "disc": \.disc
        case "comment": \.comment
        default: nil
        }
    }

    static func tagTools(_ context: Context) -> [MCPTool] {
        let filesOnly = MCPSchema.object(["files": MCPSchema.strings("File ids or absolute paths.")], required: ["files"])
        return [
            MCPTool("update_tags", title: "Update tags",
                    "Changes tag fields of one or more files, merged into what they have now: each field in changes is set on every file, null or an empty string clears it, and fields left out stay. The changes wait as unsaved edits until save. Year is a year like 2024 (ID3v2.4 files also take 2024-05-31); track and disc are a number or number/total, like 3/12. Setting artist puts files in that artist's folder.",
                    input: MCPSchema.object([
                        "files": MCPSchema.strings("File ids or absolute paths."),
                        "changes": MCPSchema.nullableObject(
                            Dictionary(uniqueKeysWithValues: tagFieldNames.map { ($0, MCPSchema.nullableString("New \($0); null or empty to clear.")) }),
                            "The fields to change."),
                    ], required: ["files", "changes"]),
                    access: .change, idempotent: true) { arguments in
                let library = try context.open()
                let files = try context.files(arguments)
                try apply(try arguments.object("changes"), to: files)
                return .json(MCPTools.files(files, library: library))
            },

            MCPTool("number_tracks", title: "Number tracks",
                    "Numbers the files 1/N, 2/N… in the order given, as Tags > Number Tracks does.",
                    input: filesOnly, access: .change, idempotent: true) { arguments in
                let library = try context.open()
                let files = try context.files(arguments)
                library.numberTracks(files)
                return .json(MCPTools.files(files, library: library))
            },

            MCPTool("titles_from_file_names", title: "Use file names as titles",
                    "Sets each file's title to its file name without .mp3, as Tags > Use File Names as Titles does.",
                    input: filesOnly, access: .change, idempotent: true) { arguments in
                let library = try context.open()
                let files = try context.files(arguments)
                library.useFileNamesAsTitles(files)
                return .json(MCPTools.files(files, library: library))
            },
        ]
    }

    // MARK: Cover art

    static func artworkTools(_ context: Context) -> [MCPTool] {
        [
            MCPTool("set_artwork", title: "Set cover art",
                    "Sets cover art on files from exactly one source: imagePath (an image file; HEIC, TIFF and WebP become JPEG), youTube (a YouTube link or video ID, for example from search_youtube: every file gets that thumbnail) or fromFileNames (each file gets its own video's thumbnail, using the video ID in its file name, as yt-dlp names downloads, or a YouTube link in its comment). Thumbnails are cropped to a square unless cropToSquare is false. Waits as an unsaved edit until save.",
                    input: MCPSchema.object([
                        "files": MCPSchema.strings("File ids or absolute paths."),
                        "imagePath": MCPSchema.string("Absolute path of an image file, at most \(Artwork.maxImageFileSize / 1024 / 1024) MB."),
                        "youTube": MCPSchema.string("A YouTube link or video ID."),
                        "fromFileNames": MCPSchema.boolean("Use each file's own video, found in its file name or comment."),
                        "cropToSquare": MCPSchema.boolean("Crop to a square (default true). Images from imagePath are cropped only when this is true."),
                    ], required: ["files"]),
                    access: .change, openWorld: true) { arguments in
                let library = try context.open()
                let files = try context.files(arguments)
                let sources = ["imagePath", "youTube"].filter(arguments.has) + (try arguments.bool("fromFileNames", default: false) ? ["fromFileNames"] : [])
                guard sources.count == 1 else { throw MCPToolError("Give exactly one of imagePath, youTube or fromFileNames: true.") }
                let crop = try arguments.bool("cropToSquare", default: true)
                var failures: [MCPJSON] = []
                if let path = try arguments.optionalString("imagePath") {
                    let url = expand(path)
                    let artwork: Artwork
                    do {
                        artwork = try await Artwork.load(imageFileAt: url, cropToSquare: arguments.has("cropToSquare") && crop)
                    } catch {
                        throw MCPToolError("Cannot use \(url.path): \(error.localizedDescription)")
                    }
                    files.forEach { $0.fields.artwork = artwork }
                } else if let link = try arguments.optionalString("youTube") {
                    guard let videoID = YouTube.videoID(from: link) else { throw ArtworkError.notAYouTubeLink }
                    let artwork = try await Artwork.youTubeThumbnail(videoID: videoID, cropToSquare: crop)
                    files.forEach { $0.fields.artwork = artwork }
                } else {
                    for file in files {
                        guard let videoID = YouTube.videoID(in: file.name, comment: file.fields.comment) else {
                            failures.append(["file": .string(file.url.path), "reason": "No YouTube video ID in the file name or comment."])
                            continue
                        }
                        do {
                            file.fields.artwork = try await Artwork.youTubeThumbnail(videoID: videoID, cropToSquare: crop)
                        } catch {
                            failures.append(["file": .string(file.url.path), "reason": .string(error.localizedDescription)])
                        }
                    }
                }
                return .json(["files": MCPTools.files(files, library: library)["files"]!, "notSet": .array(failures)])
            },

            MCPTool("remove_artwork", title: "Remove cover art",
                    "Removes the cover art of the files, as Tags > Remove Cover Art does. Waits as an unsaved edit until save.",
                    input: MCPSchema.object(["files": MCPSchema.strings("File ids or absolute paths.")], required: ["files"]),
                    access: .change, idempotent: true) { arguments in
                let library = try context.open()
                let files = try context.files(arguments)
                library.removeArtwork(from: files)
                return .json(MCPTools.files(files, library: library))
            },
        ]
    }

    // MARK: Renaming, reverting, saving

    static func renameAndSaveTools(_ context: Context) -> [MCPTool] {
        [
            MCPTool("set_rename", title: "Plan a rename",
                    "What happens to the file name on save: keep it, fromTags (Artist - Title, or the title alone without an artist) or custom (name, without .mp3, for one file). Characters macOS does not allow are replaced, and a rename never overwrites an existing file. plannedName in the answer is the name the file gets.",
                    input: MCPSchema.object([
                        "files": MCPSchema.strings("File ids or absolute paths."),
                        "mode": MCPSchema.string("keep, fromTags or custom.", oneOf: ["keep", "fromTags", "custom"]),
                        "name": MCPSchema.string("For custom: the new name without the extension."),
                    ], required: ["files", "mode"]),
                    access: .change, idempotent: true) { arguments in
                let library = try context.open()
                // A save clears each file's planned rename when it is done, so a plan made now could be lost.
                guard !library.isSaving else { throw MCPToolError("Tagwell is saving; try again when it is done.") }
                let files = try context.files(arguments)
                let mode = try arguments.string("mode")
                if arguments.has("name"), mode != "custom" { throw MCPToolError("'name' is only for mode custom.") }
                switch mode {
                case "keep": files.forEach { $0.rename = .keep }
                case "fromTags": library.renameFromTags(true, files: files)
                case "custom":
                    guard files.count == 1 else { throw MCPToolError("A custom name is for one file at a time; use fromTags for several.") }
                    let name = try arguments.string("name")
                    guard EditableFile.safeFileName(name) != nil else { throw RenameError.emptyName }
                    files[0].rename = .custom(name)
                default: throw MCPToolError("'mode' must be keep, fromTags or custom.")
                }
                return .json(MCPTools.files(files, library: library))
            },

            MCPTool("revert", title: "Revert",
                    "Throws away the unsaved changes of the files (tags, cover art and planned rename), as File > Revert does. The edits are lost, including ones the user typed: ask first.",
                    input: MCPSchema.object(["files": MCPSchema.strings("File ids or absolute paths.")], required: ["files"]),
                    access: .change, destructive: true, idempotent: true) { arguments in
                let library = try context.open()
                guard !library.isSaving else { throw MCPToolError("Tagwell is saving; try again when it is done.") }
                let files = try context.files(arguments)
                files.forEach { $0.revert() }
                return .json(MCPTools.files(files, library: library))
            },

            MCPTool("save", title: "Save",
                    "Writes the unsaved changes of the files (leave files out for every file with unsaved changes), one at a time with Tagwell's progress window, as ⌘S does. Only changed fields are rewritten; the audio and the rest of the tag stay. Planned renames happen after the tags are written. Says per file what happened; a file that fails keeps its unsaved changes.",
                    input: MCPSchema.object(["files": MCPSchema.strings("File ids or absolute paths; leave out for all unsaved files.")]),
                    access: .change, destructive: true) { arguments in
                let library = try context.open()
                let files = arguments.has("files") ? try context.files(arguments) : library.files.filter(\.isDirty)
                let changed = files.filter(\.isDirty)
                guard !changed.isEmpty else { return .json(["saved": [], "failed": [], "message": "Nothing to save: no unsaved changes."]) }
                let report = await library.saveReporting(changed)
                if report.wasBusy { throw MCPToolError("Tagwell is already saving; try again when it is done.") }
                let byID = Dictionary(uniqueKeysWithValues: changed.map { ($0.id, $0) })
                return .json([
                    "saved": .array(report.saved.compactMap { byID[$0] }.map { json($0, library: library) }),
                    "failed": .array(report.failures.map { failure in
                        ["file": MCPJSON(byID[failure.id]?.url.path), "reason": .string(failure.message)]
                    }),
                    "notSaved": .array(report.skipped.compactMap { byID[$0]?.url.path }.map(MCPJSON.string)),
                ])
            },
        ]
    }

    // MARK: Artists

    static func artistTools(_ context: Context) -> [MCPTool] {
        let name = MCPSchema.object(["name": MCPSchema.string("Artist name.")], required: ["name"])
        return [
            MCPTool("remember_artist", title: "Remember artist",
                    "Keeps an artist folder in the sidebar and as a suggestion in the Artist field, also without open files, as Artists > Add Artist does. Assign files to it with update_tags.",
                    input: name, access: .change, idempotent: true) { arguments in
                let library = try context.open()
                let artist = try arguments.string("name").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !artist.isEmpty else { throw MCPToolError("'name' is empty.") }
                library.artistMemory.remember(artist)
                return .json(["artists": .array(library.artistNames.map(MCPJSON.string))])
            },

            MCPTool("forget_artist", title: "Forget artist",
                    "Stops remembering an artist. The folder stays while open files still have that artist; their tags are not changed.",
                    input: name, access: .change, idempotent: true) { arguments in
                let library = try context.open()
                library.forgetArtist(try arguments.string("name"))
                return .json(["artists": .array(library.artistNames.map(MCPJSON.string))])
            },
        ]
    }
}
