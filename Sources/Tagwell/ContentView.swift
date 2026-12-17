import ID3Kit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var library: Library

    var body: some View {
        NavigationSplitView {
            ArtistSidebar(library: library)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } content: {
            FileList(library: library)
                .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        } detail: {
            detail
        }
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        // Saving one file is quick and shows in the subtitle; several files get a progress window.
        .sheet(isPresented: Binding(
            get: { (library.saveProgress?.total ?? 0) > 1 },
            set: { _ in }
        )) {
            SaveProgressView(library: library)
                .interactiveDismissDisabled()
        }
        .fileImporter(
            isPresented: $library.isImporting,
            allowedContentTypes: [.mp3, .folder],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): library.add(urls)
            case .failure(let error): library.errorMessage = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            library.add(urls)
            return true
        }
    }

    /// Every action is its own glass button: icon buttons, and Save, the main action, as the one
    /// tinted button with its title. A label style is set per button, never on the whole split
    /// view: there it also reaches the sidebar, where it takes the system tint off the row icons
    /// and widens the system's sidebar toggle until it lands in the overflow menu.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem { openButton }
        ToolbarSpacer(.fixed)
        ToolbarItem { revertButton }
        ToolbarSpacer(.fixed)
        ToolbarItem { saveAllButton }
        ToolbarSpacer(.fixed)
        ToolbarItem { saveButton }
    }

    private var openButton: some View {
        Button("Open", systemImage: "plus") { library.isImporting = true }
            .labelStyle(.iconOnly)
            .help("Open MP3 files or folders (⌘O)")
    }

    private var revertButton: some View {
        Button("Revert", systemImage: "arrow.uturn.backward") { library.revertSelected() }
            .labelStyle(.iconOnly)
            .disabled(library.isSaving || !library.selectionHasUnsavedChanges)
            .help("Undo the unsaved changes in the selected files")
    }

    private var saveAllButton: some View {
        Button("Save all", systemImage: "square.and.arrow.down.on.square") { library.saveAll() }
            .labelStyle(.iconOnly)
            .disabled(library.isSaving || !library.hasUnsavedChanges)
            .help("Write the changes in every edited file to disk (⌥⌘S)")
    }

    private var saveButton: some View {
        Button("Save", systemImage: "square.and.arrow.down") { library.saveSelected() }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.glassProminent)
            .disabled(library.isSaving || !library.selectionHasUnsavedChanges)
            .help("Write the changes in the selected files to disk (⌘S)")
    }

    private var subtitle: String {
        if let progress = library.saveProgress {
            return progress.total == 1 ? "Saving \(progress.currentName)…" : "Saving \(progress.completed + 1) of \(progress.total)…"
        }
        return library.unsavedCount == 0 ? "" : "\(library.unsavedCount) unsaved"
    }

    /// The editor, with the one bar every problem is reported in above it.
    private var detail: some View {
        editor
            .safeAreaInset(edge: .top, spacing: 0) {
                if let message = library.errorMessage {
                    NoticeBar(message: message) { library.errorMessage = nil }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
            }
    }

    @ViewBuilder
    private var editor: some View {
        let selected = library.selectedFiles
        switch selected.count {
        case 0:
            ContentUnavailableView(
                "No file selected",
                systemImage: "music.note",
                description: Text("Open MP3 files, or drop files or folders here. Select several files to edit them together.")
            )
        case 1:
            TagEditorView(file: selected[0], library: library)
                .id(selected[0].id)
        default:
            BulkEditorView(files: selected, library: library)
                .id(Set(selected.map(\.id)))
        }
    }
}

// MARK: - Artist folders

struct ArtistSidebar: View {
    @Bindable var library: Library
    @State private var newArtist = ""

    var body: some View {
        List(selection: Binding(get: { library.artistFilter }, set: { if let filter = $0 { library.artistFilter = filter } })) {
            Section {
                folder("All files", systemImage: "music.note.list", filter: .all)
                    .tag(ArtistFilter.all)
                folder("No artist", systemImage: "questionmark.folder", filter: .noArtist)
                    .dropDestination(for: FileDrag.self) { drags, _ in
                        drags.forEach { library.assignArtist("", to: $0) }
                        return true
                    }
                    .help("Files without an artist. Drop files here to clear their artist.")
                    .tag(ArtistFilter.noArtist)
            }
            Section("Artists") {
                ForEach(library.artistNames, id: \.self) { name in
                    folder(name, systemImage: "folder", filter: .artist(name))
                        .dropDestination(for: FileDrag.self) { drags, _ in
                            drags.forEach { library.assignArtist(name, to: $0) }
                            return true
                        }
                        .help("Drop files here to set their artist to \(name)")
                        .contextMenu {
                            if library.artistMemory.contains(name) {
                                Button("Forget artist") { library.forgetArtist(name) }
                            } else {
                                Button("Remember artist") { library.artistMemory.remember(name) }
                            }
                        }
                        .tag(ArtistFilter.artist(name))
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            // A plain row pinned to the bottom, lined up with the folder rows above it.
            Button { library.isAddingArtist = true } label: {
                Label("Add artist", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Create an artist folder you can drop files on")
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .onChange(of: library.isAddingArtist) { _, isShown in
            if isShown { newArtist = "" }
        }
        .alert("Add artist", isPresented: $library.isAddingArtist) {
            TextField("Name", text: $newArtist)
            Button("Add") { library.artistMemory.remember(newArtist) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The artist is remembered, so it shows up as a folder and as a suggestion in the Artist field.")
        }
    }

    /// A folder row. The caller adds the tag as the last modifier: a modifier after the tag
    /// hides it from the list's selection.
    private func folder(_ title: String, systemImage: String, filter: ArtistFilter) -> some View {
        Label(title, systemImage: systemImage)
            .badge(library.fileCount(for: filter))
    }
}

// MARK: - File list

struct FileList: View {
    @Bindable var library: Library
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        List(selection: $library.selection) {
            ForEach(library.visibleFiles) { file in
                FileRow(file: file)
                    .listRowSeparator(.hidden)
                    .draggable(FileDrag(ids: library.targets(for: file).map(\.id)))
                    .contextMenu {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(library.targets(for: file).map(\.url))
                        }
                        Button("Remove from list") { library.remove(library.targets(for: file)) }
                    }
            }
        }
        .listStyle(.plain)
        .alternatingRowBackgrounds()
        // The stripes under the last file are as tall as a file's row.
        .environment(\.defaultMinListRowHeight, CoverThumbnail.side + 8)
        .searchable(text: $library.searchText, prompt: "Title, artist, album or file")
        .searchFocused($isSearchFocused)
        .onChange(of: library.searchFocusRequests) { isSearchFocused = true }
        .overlay {
            if library.files.isEmpty {
                Text("Drop MP3 files here")
                    .foregroundStyle(.secondary)
            } else if library.visibleFiles.isEmpty {
                ContentUnavailableView.search
            }
        }
    }
}

struct FileRow: View {
    let file: EditableFile
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 10) {
            CoverTile(image: file.coverThumbnail, side: CoverThumbnail.side)
                // Runs again when the cover art changes; a picture that is there already is kept.
                .task(id: file.fields.artwork) { await file.makeCoverThumbnail(scale: displayScale) }
            VStack(alignment: .leading, spacing: 2) {
                Text(file.fields.title.isEmpty ? file.name : file.fields.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(file.fields.artist.isEmpty ? file.name : "\(file.fields.artist) · \(file.name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if file.hasPendingRename {
                    Text("→ \(file.plannedName ?? "needs a name")")
                        .font(.caption)
                        .foregroundStyle(file.plannedName == nil ? .red : .orange)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help("The file is renamed when you save")
                }
            }
            Spacer()
            if file.isDirty {
                Circle()
                    .fill(.orange)
                    .frame(width: 7, height: 7)
                    .help("Unsaved changes")
            }
        }
    }
}

/// A cover picture with rounded corners, or a note on the accent colour when there is none.
struct CoverTile: View {
    let image: CGImage?
    let side: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                shape.fill(.tint.opacity(0.14))
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.42, weight: .medium))
                    .foregroundStyle(.tint)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// One tag field: its name in a fixed column and the value right beside it, so the two read as a pair.
struct FieldRow<Content: View>: View {
    let title: String
    /// Nil lets the name take its own width, for a second field on the same line.
    var titleWidth: CGFloat? = 92
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: titleWidth, alignment: .leading)
            content
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.leading)
        }
    }
}

extension FieldRow where Content == TextField<Text> {
    init(_ title: String, text: Binding<String>, prompt: Text? = nil, titleWidth: CGFloat? = 92) {
        self.title = title
        self.titleWidth = titleWidth
        self.content = TextField(title, text: text, prompt: prompt)
    }
}

/// The fields beside the cover art, with a hairline between them.
struct FieldStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(subviews.indices, id: \.self) { index in
                    if index > 0 { Divider() }
                    subviews[index]
                        .padding(.vertical, 9)
                }
            }
        }
    }
}

// MARK: - Single file editor

struct TagEditorView: View {
    @Bindable var file: EditableFile
    let library: Library

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 24) {
                    ArtworkWell(
                        artwork: $file.fields.artwork,
                        library: library,
                        suggestedVideoID: YouTube.videoID(in: file.name, comment: file.fields.comment),
                        suggestedSearch: file.tagBasedName ?? YouTube.removingVideoID(from: file.baseName)
                    )
                    FieldStack {
                        FieldRow("Title", text: $file.fields.title)
                        FieldRow(title: "Artist") { ArtistField(text: $file.fields.artist, library: library) }
                        FieldRow("Album", text: $file.fields.album)
                        FieldRow("Album artist", text: $file.fields.albumArtist)
                    }
                }
            }
            Section {
                FieldRow("Composer", text: $file.fields.composer)
                FieldRow("Genre", text: $file.fields.genre)
                HStack(spacing: 20) {
                    FieldRow("Year", text: $file.fields.year, prompt: Text("2024"))
                    FieldRow("Track", text: $file.fields.track, prompt: Text("3/12"), titleWidth: nil)
                    FieldRow("Disc", text: $file.fields.disc, prompt: Text("1/2"), titleWidth: nil)
                }
            }
            Section("Comment") {
                TextField("Comment", text: $file.fields.comment, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...8)
            }
            Section("File") {
                Toggle("Rename the file when saving", isOn: renamesFile)
                    .help("Give the file a new name when you save")
                if file.rename != .keep {
                    Picker("New name", selection: renameMode) {
                        Text("Artist - Title").tag(RenameMode.fromTags)
                        Text("Custom").tag(RenameMode.custom)
                    }
                    .pickerStyle(.segmented)
                    if case .custom = file.rename {
                        TextField("File name", text: customName, prompt: Text(file.baseName))
                    }
                    LabeledContent("Saved as") {
                        if let plannedName = file.plannedName {
                            Text(plannedName)
                                .textSelection(.enabled)
                        } else {
                            Text(file.rename == .fromTags ? "Needs a title" : "Needs a name")
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(file.name)
    }

    private enum RenameMode: Hashable {
        case fromTags, custom
    }

    private var renamesFile: Binding<Bool> {
        Binding {
            file.rename != .keep
        } set: { isOn in
            file.rename = isOn ? .fromTags : .keep
        }
    }

    private var renameMode: Binding<RenameMode> {
        Binding {
            file.rename == .fromTags ? .fromTags : .custom
        } set: { mode in
            // Switching to Custom starts from the name Artist - Title would give, so it only needs a tweak.
            file.rename = mode == .fromTags ? .fromTags : .custom(file.plannedBaseName ?? file.baseName)
        }
    }

    private var customName: Binding<String> {
        Binding {
            if case .custom(let name) = file.rename { name } else { "" }
        } set: { name in
            file.rename = .custom(name)
        }
    }
}

/// The Artist field, with the remembered artists as suggestions.
struct ArtistField: View {
    @Binding var text: String
    var prompt: Text?
    let library: Library

    var body: some View {
        TextField("Artist", text: $text, prompt: prompt)
            .textInputSuggestions {
                ForEach(library.artistSuggestions(for: text), id: \.self) { name in
                    Text(name)
                        .textInputCompletion(name)
                }
            }
    }
}

struct ArtworkWell: View {
    @Binding var artwork: Artwork?
    /// Where a picture that can't be used is reported.
    let library: Library
    /// The selected files have different cover art.
    var isMixed = false
    /// Video ID found in the file name or comment, to fill in the YouTube link.
    var suggestedVideoID: String?
    /// What to search YouTube for, usually "Artist - Title".
    var suggestedSearch = ""
    @State private var isImporting = false
    @State private var isPickingYouTube = false

    /// The side of the cover art, in points.
    private static let side: CGFloat = 200

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(spacing: 12) {
            ZStack {
                shape.fill(.tint.opacity(0.14))
                if let artwork, let image = NSImage(data: artwork.data) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else if isMixed {
                    Text("Mixed")
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 64, weight: .medium))
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                load(url)
                return true
            }
            .help("Drop an image here to use it as cover art")

            HStack {
                Button("Choose…") { isImporting = true }
                    .help("Pick an image file to use as cover art")
                Button("YouTube…") { isPickingYouTube = true }
                    .help("Use a YouTube video's thumbnail as cover art")
                Button("Remove", systemImage: "trash") { artwork = nil }
                    .labelStyle(.iconOnly)
                    .disabled(artwork == nil && !isMixed)
                    .help("Remove the cover art")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .frame(width: Self.side)
        }
        .sheet(isPresented: $isPickingYouTube) {
            YouTubeThumbnailSheet(
                artwork: $artwork,
                suggestedLink: suggestedVideoID.map(YouTube.watchURL) ?? "",
                suggestedSearch: suggestedSearch
            )
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): load(url)
            case .failure(let error): report(error)
            }
        }
    }

    private func load(_ url: URL) {
        do {
            artwork = try Artwork(imageFileAt: url)
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        library.errorMessage = "This image can't be used: \(error.localizedDescription)"
    }
}
