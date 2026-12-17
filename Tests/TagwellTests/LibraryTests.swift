import AppKit
import Foundation
import ID3Kit
@testable import Tagwell
import Testing

private let audio: [UInt8] = [0xFF, 0xFB, 0x90, 0x64] + Array(repeating: 0, count: 2000)

/// A library with its own defaults, so tests never touch the real remembered artists.
private func makeLibrary() -> (Library, UserDefaults) {
    let defaults = UserDefaults(suiteName: "TagwellTests-\(UUID().uuidString)")!
    return (Library(artistMemory: ArtistMemory(defaults: defaults)), defaults)
}

/// Writes MP3 files with the given artists (empty = no tag) into a new folder.
private func makeFiles(_ artists: [String]) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "TagwellTests-\(UUID().uuidString)")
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

struct LibraryTests {
    @Test func `opening a folder adds and selects its MP3 files in name order`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["Hardwell", "", "Maddix"])])

        #expect(library.files.map(\.name) == ["Set 01.mp3", "Set 02.mp3", "Set 03.mp3"])
        #expect(library.selectedFiles.count == 3)
    }

    @Test func `artist folders filter the list and hidden files are not part of the selection`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["Hardwell", "", "Maddix", "Hardwell"])])

        library.artistFilter = .artist("Hardwell")
        #expect(library.visibleFiles.map(\.name) == ["Set 01.mp3", "Set 04.mp3"])
        #expect(library.selectedFiles.count == 2)

        library.artistFilter = .noArtist
        #expect(library.visibleFiles.map(\.name) == ["Set 02.mp3"])
        #expect(library.fileCount(for: .artist("Hardwell")) == 2)
    }

    @Test func `search matches title, artist, album and file name`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["Armin van Buuren", "Maddix"])])
        library.files[1].fields.album = "Tomorrowland 2024"

        library.searchText = "armin"
        #expect(library.visibleFiles.map(\.name) == ["Set 01.mp3"])
        library.searchText = "tomorrowland"
        #expect(library.visibleFiles.map(\.name) == ["Set 02.mp3"])
        library.searchText = "set 0"
        #expect(library.visibleFiles.count == 2)
    }

    @Test func `search needs every word, in any field and any order, ignoring case and accents`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["Hardwell", "Hardwell", "Armin van Buuren"])])
        library.files[0].fields.album = "Tomorrowland 2024"
        library.files[1].fields.album = "Ultra Miami 2024"
        library.files[2].fields.album = "Tomorrowland 2023"
        library.files[2].fields.genre = "Trancé"

        library.searchText = "Tomorrowland Hardwell"
        #expect(library.visibleFiles.map(\.name) == ["Set 01.mp3"])
        library.searchText = "  hardwell   TOMORROWLAND "
        #expect(library.visibleFiles.map(\.name) == ["Set 01.mp3"])
        library.searchText = "2024 hardwell"
        #expect(library.visibleFiles.map(\.name) == ["Set 01.mp3", "Set 02.mp3"])
        library.searchText = "tomorrowland trance"
        #expect(library.visibleFiles.map(\.name) == ["Set 03.mp3"])
        library.searchText = "hardwell maddix"
        #expect(library.visibleFiles.isEmpty)
        library.searchText = "set 03 armin"
        #expect(library.visibleFiles.map(\.name) == ["Set 03.mp3"])
    }

    @Test func `dropping files on an artist folder sets their artist, and on No Artist clears it`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["", "", "Maddix"])])
        let first = library.files[0], second = library.files[1]

        library.assignArtist("Hardwell", to: FileDrag(ids: [first.id, second.id]))
        #expect(first.fields.artist == "Hardwell")
        #expect(second.fields.artist == "Hardwell")
        #expect(first.isDirty)

        library.assignArtist("", to: FileDrag(ids: [first.id]))
        #expect(first.fields.artist.isEmpty)
        #expect(!first.isDirty)
    }

    @Test func `a field that writes back what it shows does not clear files with different values`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["Hardwell", "Maddix", "Maddix"])])
        let files = library.files

        // Different artists show as nothing; the field writing that back is not an edit.
        #expect(BulkEditorView.shown(\.artist, of: files) == "")
        BulkEditorView.set(\.artist, to: "", on: files)
        #expect(files.map(\.fields.artist) == ["Hardwell", "Maddix", "Maddix"])
        #expect(!library.hasUnsavedChanges)

        // Typing sets every file, and emptying the field after that clears them.
        BulkEditorView.set(\.artist, to: "Tiësto", on: files)
        #expect(files.allSatisfy { $0.fields.artist == "Tiësto" })
        BulkEditorView.set(\.artist, to: "", on: files)
        #expect(files.allSatisfy { $0.fields.artist == "" })

        // The same value on every file shows, and can be cleared.
        let same = Array(library.files.suffix(2))
        same.forEach { $0.revert() }
        #expect(BulkEditorView.shown(\.artist, of: same) == "Maddix")
        BulkEditorView.set(\.artist, to: "", on: same)
        #expect(same.allSatisfy { $0.fields.artist == "" })
    }

    @Test func `saving remembers the artist across launches`() async throws {
        let (library, defaults) = makeLibrary()
        library.add([try makeFiles([""])])
        library.files[0].fields.artist = "Armin van Buuren"

        #expect(await library.save(library.files))
        #expect(try ID3.readFields(from: library.files[0].url).artist == "Armin van Buuren")
        #expect(ArtistMemory(defaults: defaults).names == ["Armin van Buuren"])
    }

    @Test func `saving several files reports progress and clears it when done`() async throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["", "", ""])])
        library.files.forEach { $0.fields.album = "Ultra Europe 2024" }

        let save = Task { await library.save(library.files) }
        // The first file is written off the main thread, so the progress is visible meanwhile.
        while library.saveProgress == nil {
            await Task.yield()
        }
        #expect(library.saveProgress?.total == 3)
        #expect(library.isSaving)

        #expect(await save.value)
        #expect(library.saveProgress == nil)
        #expect(!library.hasUnsavedChanges)
    }

    @Test func `stop finishes the file being written and leaves the rest unsaved`() async throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["", "", "", "", ""])])
        library.files.forEach { $0.fields.album = "Parookaville 2024" }

        let save = Task { await library.save(library.files) }
        while library.saveProgress == nil {
            await Task.yield()
        }
        library.stopSaving()

        #expect(await save.value == false)
        #expect(library.saveProgress == nil)
        let saved = library.files.filter { !$0.isDirty }
        #expect(saved.count >= 1)
        #expect(saved.count < 5)
        // Every file is either fully saved or untouched on disk.
        for file in library.files {
            let onDisk = try ID3.readFields(from: file.url).album
            #expect(onDisk == (file.isDirty ? "" : "Parookaville 2024"))
        }
        #expect(library.errorMessage?.contains("Saving was stopped") == true)
    }

    @Test func `a second save while one runs is refused`() async throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["", ""])])
        library.files.forEach { $0.fields.genre = "Hardstyle" }

        let first = Task { await library.save(library.files) }
        while library.saveProgress == nil {
            await Task.yield()
        }
        #expect(await library.save(library.files) == false)
        #expect(await first.value)
    }

    @Test func `artist suggestions combine remembered and open artists`() throws {
        let (library, _) = makeLibrary()
        library.artistMemory.remember("Hardwell")
        library.add([try makeFiles(["Maddix"])])

        #expect(library.artistNames == ["Hardwell", "Maddix"])
        #expect(library.artistSuggestions(for: "har") == ["Hardwell"])
        #expect(library.artistSuggestions(for: "Hardwell").isEmpty)
    }

    @Test func `forgetting an artist leaves files alone and resets an empty folder`() throws {
        let (library, _) = makeLibrary()
        library.artistMemory.remember("Hardwell")
        library.artistFilter = .artist("Hardwell")

        library.forgetArtist("Hardwell")

        #expect(library.artistMemory.names.isEmpty)
        #expect(library.artistFilter == .all)
    }

    @Test func `bulk tools number tracks and copy file names into titles`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["", "", ""])])

        library.numberTracks(library.selectedFiles)
        library.useFileNamesAsTitles(library.selectedFiles)

        #expect(library.files.map(\.fields.track) == ["1/3", "2/3", "3/3"])
        #expect(library.files.map(\.fields.title) == ["Set 01", "Set 02", "Set 03"])
    }

    @Test func `the menu's cover art and rename items act on the selected files only`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["Hardwell", "Maddix", "Hardwell"])])
        for file in library.files {
            file.fields.artwork = Artwork(data: Data([1, 2, 3]), mimeType: "image/png")
        }
        library.artistFilter = .artist("Hardwell")

        library.removeArtwork(from: library.selectedFiles)
        library.renameFromTags(true, files: library.selectedFiles)

        #expect(library.files.map { $0.fields.artwork == nil } == [true, false, true])
        #expect(library.files.map(\.rename) == [.fromTags, .keep, .fromTags])

        library.renameFromTags(false, files: library.selectedFiles)
        #expect(library.files.allSatisfy { $0.rename == .keep })
    }

    @Test func `Remove from List in the menu takes the selected files out of the list`() throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["", "", ""])])
        library.selection = [library.files[1].id]

        library.removeSelected()

        #expect(library.files.map(\.name) == ["Set 01.mp3", "Set 03.mp3"])
        #expect(library.selection.isEmpty)
    }

    @Test func `the open artist folder is what the Artists menu remembers or forgets`() throws {
        let (library, _) = makeLibrary()
        #expect(library.openArtist == nil)

        library.artistFilter = .artist("Maddix")
        #expect(library.openArtist == "Maddix")

        library.artistFilter = .noArtist
        #expect(library.openArtist == nil)
    }

    @Test func `Find asks the file list for the search field each time`() {
        let (library, _) = makeLibrary()
        library.focusSearch()
        library.focusSearch()

        #expect(library.searchFocusRequests == 2)
    }
}

struct CoverThumbnailTests {
    /// A PNG of the given size, in pixels.
    private func png(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test func `a large cover is scaled down to the size the list shows, keeping its shape`() async throws {
        let image = try #require(await CoverThumbnail.make(from: try png(width: 1200, height: 600), maxPixelSize: 68))

        #expect(image.width == 68)
        #expect(image.height == 34)
    }

    @Test func `data that is not a picture gives no thumbnail`() async {
        #expect(await CoverThumbnail.make(from: Data("not a picture".utf8), maxPixelSize: 68) == nil)
    }

    @Test func `a file keeps its thumbnail until its cover art changes`() async throws {
        let (library, _) = makeLibrary()
        library.add([try makeFiles(["Hardwell"])])
        let file = try #require(library.files.first)
        #expect(file.coverThumbnail == nil)

        file.fields.artwork = Artwork(data: try png(width: 400, height: 400), mimeType: "image/png")
        await file.makeCoverThumbnail(scale: 2)
        let first = try #require(file.coverThumbnail)
        #expect(first.width == 68)

        file.fields.artwork = Artwork(data: try png(width: 300, height: 300), mimeType: "image/png")
        #expect(file.coverThumbnail == nil)
        await file.makeCoverThumbnail(scale: 1)
        #expect(file.coverThumbnail?.width == 34)
    }
}
