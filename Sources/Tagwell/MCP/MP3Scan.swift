import Foundation

/// Finds the MP3 files a client asks to open, off the main actor and within bounds, so a path such as
/// `/` or `~` neither freezes the window nor opens a whole disk.
nonisolated enum MP3Scan {
    /// Most MP3 files one `open` call adds. Each file's tags are read on the main actor.
    static let maxFiles = 500
    /// Most files and folders one `open` call looks at before it gives up.
    static let maxEntries = 50_000

    struct TooMuch: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The MP3 files at `urls`, and inside the folders among them (with subfolders), each once, in the
    /// order given and sorted by path inside a folder.
    @concurrent
    static func files(at urls: [URL], maxFiles: Int = maxFiles, maxEntries: Int = maxEntries) async throws -> [URL] {
        var found: [URL] = []
        var seen: Set<String> = []
        var entries = 0
        for url in urls.map(\.standardizedFileURL) {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                if isMP3(url), seen.insert(url.path).inserted { found.append(url) }
                try check(found.count, maxFiles: maxFiles)
                continue
            }
            guard let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            var inFolder: [URL] = []
            while let entry = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                entries += 1
                guard entries <= maxEntries else {
                    throw TooMuch(message: "\(url.path) holds more than \(maxEntries) files and folders. Open a smaller folder.")
                }
                let file = entry.standardizedFileURL
                guard isMP3(file), seen.insert(file.path).inserted else { continue }
                inFolder.append(file)
                try check(found.count + inFolder.count, maxFiles: maxFiles)
            }
            found += inFolder.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return found
    }

    private static func isMP3(_ url: URL) -> Bool { url.pathExtension.lowercased() == "mp3" }

    private static func check(_ count: Int, maxFiles: Int) throws {
        guard count <= maxFiles else {
            throw TooMuch(message: "There are more than \(maxFiles) MP3 files at those paths. Open at most \(maxFiles) at a time, for example one album folder.")
        }
    }
}
