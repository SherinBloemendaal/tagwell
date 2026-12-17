import AppKit
import ID3Kit
import Observation

/// What happens to the file name when the file is saved.
enum FileRename: Equatable {
    case keep
    /// A name typed by the user, without the extension.
    case custom(String)
    /// "Artist - Title", or just the title when there is no artist.
    case fromTags
}

enum RenameError: LocalizedError, Equatable {
    case emptyName
    case needsTitle
    case alreadyExists(String)

    var errorDescription: String? {
        switch self {
        case .emptyName: "The new file name is empty."
        case .needsTitle: "Naming the file after its tags needs a title."
        case .alreadyExists(let name): "A file named \"\(name)\" already exists in that folder."
        }
    }
}

@Observable
final class EditableFile: Identifiable {
    let id = UUID()
    private(set) var url: URL
    private(set) var saved: TagFields
    var fields: TagFields
    var rename = FileRename.keep
    /// The small cover picture of the file list, with the cover art it was made from (CoverThumbnail).
    var madeThumbnail: (artwork: Artwork, image: CGImage)?

    var isDirty: Bool { fields != saved || hasPendingRename }
    var name: String { url.lastPathComponent }
    var baseName: String { url.deletingPathExtension().lastPathComponent }

    /// The name (without extension) the file gets when saved. Nil when the rename has no usable name.
    var plannedBaseName: String? {
        switch rename {
        case .keep: baseName
        case .custom(let name): Self.safeFileName(name)
        case .fromTags: tagBasedName.flatMap(Self.safeFileName)
        }
    }

    var plannedName: String? {
        plannedBaseName.map { url.pathExtension.isEmpty ? $0 : "\($0).\(url.pathExtension)" }
    }

    /// A rename that changes the name, or one that cannot be done (which saving then reports).
    var hasPendingRename: Bool {
        plannedBaseName != baseName
    }

    var tagBasedName: String? {
        let artist = fields.artist.trimmingCharacters(in: .whitespaces)
        let title = fields.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return artist.isEmpty ? title : "\(artist) - \(title)"
    }

    init(url: URL) throws {
        self.url = url
        let fields = try ID3.readFields(from: url)
        saved = fields
        self.fields = fields
    }

    /// Writes the tags, then renames the file. The disk work runs off the main thread, because a long
    /// DJ set is read and written in full. When the rename fails the tags are already saved and the
    /// rename stays pending, so the user can fix the name and save again.
    func save() async throws {
        if fields != saved {
            let written = fields
            let reread = try await Self.writeTags(written, to: url)
            // Show what is really in the file now, not what we meant to write. Edits made while
            // the file was being written are kept, so they stay unsaved instead of being lost.
            saved = reread
            if fields == written {
                fields = reread
            }
        }
        if hasPendingRename {
            guard let plannedName else {
                throw rename == .fromTags ? RenameError.needsTitle : RenameError.emptyName
            }
            url = try await Self.move(url, toName: plannedName)
        }
        rename = .keep
    }

    func revert() {
        fields = saved
        rename = .keep
    }

    @concurrent
    private nonisolated static func writeTags(_ fields: TagFields, to url: URL) async throws -> TagFields {
        try ID3.write(fields, to: url)
        return try ID3.readFields(from: url)
    }

    @concurrent
    private nonisolated static func move(_ url: URL, toName name: String) async throws -> URL {
        let target = url.deletingLastPathComponent().appending(path: name)
        // A change in letter case only points at the same file on a case-insensitive disk.
        if FileManager.default.fileExists(atPath: target.path), !isSameFile(url, target) {
            throw RenameError.alreadyExists(name)
        }
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

    /// Replaces characters macOS does not allow in a file name, and trims what Finder would hide or reject.
    static func safeFileName(_ name: String) -> String? {
        var name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        // File names are limited to 255 bytes; leave room for the extension.
        while name.utf8.count > 240 {
            name.removeLast()
        }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    private nonisolated static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        let key = URLResourceKey.fileResourceIdentifierKey
        guard let a = try? first.resourceValues(forKeys: [key]).fileResourceIdentifier,
              let b = try? second.resourceValues(forKeys: [key]).fileResourceIdentifier else { return false }
        return a.isEqual(b)
    }

    /// Every word of the search has to appear somewhere in the file name or the tags, in any order,
    /// ignoring case and accents: "tomorrowland hardwell" finds Hardwell's Tomorrowland sets.
    func matches(_ search: String) -> Bool {
        let haystack = [
            name, fields.title, fields.artist, fields.album, fields.albumArtist,
            fields.composer, fields.genre, fields.year, fields.comment,
        ]
        return search.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            haystack.contains { $0.localizedStandardContains(word) }
        }
    }
}

/// Which files the file list shows: everything, files without an artist, or one artist's folder.
enum ArtistFilter: Hashable {
    case all
    case noArtist
    case artist(String)
}

/// What a save did, file by file.
struct SaveReport {
    var saved: [EditableFile.ID] = []
    var failures: [(id: EditableFile.ID, name: String, message: String)] = []
    /// Stop was clicked before these were written.
    var skipped: [EditableFile.ID] = []
    /// Another save was running, so nothing was saved.
    var wasBusy = false

    var succeeded: Bool { failures.isEmpty && skipped.isEmpty && !wasBusy }
}

/// How far a save of several files has come.
struct SaveProgress: Equatable {
    let total: Int
    var completed = 0
    var currentName: String
    /// Stop was clicked: the file being written is finished, the rest is left unsaved.
    var isStopping = false

    var fraction: Double { total == 0 ? 1 : Double(completed) / Double(total) }
}

@Observable
final class Library {
    private(set) var files: [EditableFile] = []
    var selection: Set<EditableFile.ID> = []
    var artistFilter = ArtistFilter.all
    var searchText = ""
    var isImporting = false
    /// The "Add artist" box is showing. Lives here so the menu bar can open it too.
    var isAddingArtist = false
    /// Goes up by one each time the menu bar asks for the search field; the file list focuses it.
    private(set) var searchFocusRequests = 0
    /// Crop YouTube thumbnails to a square when they are set on several files at once.
    var cropsThumbnails = true
    /// Set while thumbnails are being downloaded for several files; one download runs at a time.
    private(set) var isFetchingThumbnails = false
    var errorMessage: String?
    /// Set while files are being saved; one save runs at a time.
    private(set) var saveProgress: SaveProgress?
    let artistMemory: ArtistMemory

    var isSaving: Bool { saveProgress != nil }

    init(artistMemory: ArtistMemory = ArtistMemory()) {
        self.artistMemory = artistMemory
    }

    // MARK: Visible files and selection

    /// Files in the current artist folder that match the search, in the order they were added.
    var visibleFiles: [EditableFile] {
        let search = searchText.trimmingCharacters(in: .whitespaces)
        return files.filter { file in
            let inFolder = switch artistFilter {
            case .all: true
            case .noArtist: file.fields.artist.isEmpty
            case .artist(let name): file.fields.artist == name
            }
            return inFolder && (search.isEmpty || file.matches(search))
        }
    }

    /// Selected files that are visible. Files hidden by the folder or search are never edited by accident.
    var selectedFiles: [EditableFile] {
        visibleFiles.filter { selection.contains($0.id) }
    }

    var selectionHasUnsavedChanges: Bool {
        selectedFiles.contains { $0.isDirty }
    }

    var hasUnsavedChanges: Bool {
        files.contains { $0.isDirty }
    }

    var unsavedCount: Int {
        files.count { $0.isDirty }
    }

    /// The files a context menu or drag acts on: the whole selection when the file is part of it, otherwise just that file.
    func targets(for file: EditableFile) -> [EditableFile] {
        selection.contains(file.id) ? selectedFiles : [file]
    }

    // MARK: Artists

    /// Remembered artists plus the artists of every open file.
    var artistNames: [String] {
        let names = Set(artistMemory.names).union(files.map(\.fields.artist).filter { !$0.isEmpty })
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func fileCount(for filter: ArtistFilter) -> Int {
        switch filter {
        case .all: files.count
        case .noArtist: files.count { $0.fields.artist.isEmpty }
        case .artist(let name): files.count { $0.fields.artist == name }
        }
    }

    func artistSuggestions(for text: String) -> [String] {
        let text = text.trimmingCharacters(in: .whitespaces)
        return Array(
            artistNames
                .filter { $0 != text && (text.isEmpty || $0.localizedCaseInsensitiveContains(text)) }
                .prefix(10)
        )
    }

    /// The artist whose folder is open, when one is.
    var openArtist: String? {
        if case .artist(let name) = artistFilter { name } else { nil }
    }

    /// Sets the artist of the dragged files. An empty name clears it (dropping on "No artist").
    func assignArtist(_ name: String, to drag: FileDrag) {
        let ids = Set(drag.ids)
        for file in files where ids.contains(file.id) {
            file.fields.artist = name
        }
    }

    func forgetArtist(_ name: String) {
        artistMemory.forget(name)
        if artistFilter == .artist(name), !files.contains(where: { $0.fields.artist == name }) {
            artistFilter = .all
        }
    }

    // MARK: Bulk tools

    /// Numbers the files 1/N, 2/N… in list order.
    func numberTracks(_ files: [EditableFile]) {
        for (index, file) in files.enumerated() {
            file.fields.track = "\(index + 1)/\(files.count)"
        }
    }

    /// Uses each file name, without ".mp3", as the title.
    func useFileNamesAsTitles(_ files: [EditableFile]) {
        for file in files {
            file.fields.title = file.baseName
        }
    }

    func removeArtwork(from files: [EditableFile]) {
        for file in files {
            file.fields.artwork = nil
        }
    }

    /// Names the files "Artist - Title" when they are saved, or keeps their names.
    func renameFromTags(_ isOn: Bool, files: [EditableFile]) {
        for file in files {
            file.rename = isOn ? .fromTags : .keep
        }
    }

    /// Downloads a thumbnail for each file, cropped as `cropsThumbnails` says. A second request
    /// while one runs is ignored.
    func fetchYouTubeThumbnails(for files: [EditableFile]) async {
        guard !isFetchingThumbnails else { return }
        isFetchingThumbnails = true
        defer { isFetchingThumbnails = false }
        await useYouTubeThumbnails(files, cropToSquare: cropsThumbnails)
    }

    /// Gives each file its own YouTube thumbnail as cover art, using the video ID in its file name
    /// ("Title [ID].mp3", as yt-dlp names them) or a YouTube link in its comment.
    /// Files without an ID, or whose download fails, are listed in the error message.
    func useYouTubeThumbnails(_ files: [EditableFile], cropToSquare: Bool) async {
        var failures: [String] = []
        for file in files {
            guard let videoID = YouTube.videoID(in: file.name, comment: file.fields.comment) else {
                failures.append("\(file.name): no YouTube video ID in the file name or comment")
                continue
            }
            do {
                file.fields.artwork = try await Artwork.youTubeThumbnail(videoID: videoID, cropToSquare: cropToSquare)
            } catch {
                failures.append("\(file.name): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            errorMessage = "Some thumbnails were not set:\n" + failures.joined(separator: "\n")
        }
    }

    // MARK: Opening, saving, removing

    /// Adds MP3 files, and the MP3 files inside any folders, and selects them.
    /// Files already in the list are selected instead of added twice. Returns the files that could not
    /// be read, which are also shown in the window.
    @discardableResult
    func add(_ urls: [URL]) -> [(name: String, message: String)] {
        add(mp3s: urls.flatMap(mp3Files))
    }

    /// Adds these MP3 files, already found (``MP3Scan`` finds them off the main actor), and selects them.
    @discardableResult
    func add(mp3s: [URL]) -> [(name: String, message: String)] {
        var failures: [(name: String, message: String)] = []
        var added: Set<EditableFile.ID> = []
        for url in mp3s {
            if let existing = files.first(where: { $0.url == url }) {
                added.insert(existing.id)
                continue
            }
            do {
                let file = try EditableFile(url: url)
                files.append(file)
                added.insert(file.id)
            } catch {
                failures.append((url.lastPathComponent, error.localizedDescription))
            }
        }
        if !added.isEmpty {
            // Show the new files, even when a folder or search would hide them.
            artistFilter = .all
            searchText = ""
            selection = added
        }
        if !failures.isEmpty {
            errorMessage = failures.map { "\($0.name): \($0.message)" }.joined(separator: "\n")
        }
        return failures
    }

    func remove(_ filesToRemove: [EditableFile]) {
        let unsaved = filesToRemove.filter(\.isDirty)
        if !unsaved.isEmpty {
            let alert = NSAlert()
            alert.messageText = unsaved.count == 1
                ? "Remove \"\(unsaved[0].name)\" without saving?"
                : "Remove \(unsaved.count) files without saving?"
            alert.informativeText = "Your unsaved changes will be lost."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        discard(filesToRemove)
    }

    /// Takes files off the list without asking. Their unsaved changes are lost; the files on disk stay.
    func discard(_ filesToRemove: [EditableFile]) {
        let ids = Set(filesToRemove.map(\.id))
        files.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    /// Shows these files in the window: all files, no search, and these selected.
    func show(_ filesToShow: [EditableFile]) {
        artistFilter = .all
        searchText = ""
        selection = Set(filesToShow.map(\.id))
    }

    func removeSelected() {
        remove(selectedFiles)
    }

    func showSelectedInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting(selectedFiles.map(\.url))
    }

    func focusSearch() {
        searchFocusRequests += 1
    }

    func revertSelected() {
        selectedFiles.forEach { $0.revert() }
    }

    func saveSelected() {
        let files = selectedFiles
        Task { await save(files) }
    }

    func saveAll() {
        let files = files
        Task { await save(files) }
    }

    /// Finishes the file being written, then stops; the files after it stay unsaved.
    func stopSaving() {
        saveProgress?.isStopping = true
    }

    /// Saves the changed files among `files`, one at a time, and remembers their artists.
    /// Returns true only when every changed file was saved.
    @discardableResult
    func save(_ files: [EditableFile]) async -> Bool {
        await saveReporting(files).succeeded
    }

    /// Saves like ``save(_:)`` and says per file what happened. Problems are also shown in the window.
    func saveReporting(_ files: [EditableFile]) async -> SaveReport {
        let changed = files.filter(\.isDirty)
        guard !changed.isEmpty else { return SaveReport() }
        // The Save buttons are disabled while saving; this also covers ⌘S pressed twice quickly.
        guard saveProgress == nil else { return SaveReport(wasBusy: true) }

        saveProgress = SaveProgress(total: changed.count, currentName: changed[0].name)
        defer { saveProgress = nil }

        var report = SaveReport()
        for file in changed {
            if saveProgress?.isStopping == true {
                report.skipped.append(file.id)
                continue
            }
            saveProgress?.currentName = file.name
            do {
                try await file.save()
                artistMemory.remember(file.saved.artist)
                report.saved.append(file.id)
            } catch {
                report.failures.append((file.id, file.name, error.localizedDescription))
            }
            saveProgress?.completed += 1
        }

        var messages: [String] = []
        if !report.failures.isEmpty {
            messages.append("Some files were not saved:\n" + report.failures.map { "\($0.name): \($0.message)" }.joined(separator: "\n"))
        }
        let skipped = report.skipped.count
        if skipped > 0 {
            messages.append("Saving was stopped. \(skipped) \(skipped == 1 ? "file was" : "files were") not saved and still \(skipped == 1 ? "has" : "have") unsaved changes.")
        }
        if !messages.isEmpty {
            errorMessage = messages.joined(separator: "\n\n")
        }
        return report
    }

    func mp3Files(at url: URL) -> [URL] {
        let url = url.standardizedFileURL
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            return url.pathExtension.lowercased() == "mp3" ? [url] : []
        }
        let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        let found = (enumerator?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension.lowercased() == "mp3" }
            .map(\.standardizedFileURL)
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
