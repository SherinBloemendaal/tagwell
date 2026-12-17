import ID3Kit
import SwiftUI

/// Edits several files at once. A field shows its value when all files agree and "Mixed" when they don't;
/// typing in a field sets that value on every selected file.
struct BulkEditorView: View {
    let files: [EditableFile]
    @Bindable var library: Library

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 24) {
                    ArtworkWell(artwork: artworkBinding, library: library, isMixed: !allEqual(\.artwork))
                    FieldStack {
                        FieldRow(title: "Artist") {
                            ArtistField(text: binding(\.artist), prompt: prompt(\.artist), library: library)
                        }
                        FieldRow("Album", text: binding(\.album), prompt: prompt(\.album))
                        FieldRow("Album artist", text: binding(\.albumArtist), prompt: prompt(\.albumArtist))
                        FieldRow("Genre", text: binding(\.genre), prompt: prompt(\.genre))
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    Text("\(files.count) files selected")
                    HelpButton(
                        title: "editing several files",
                        text: "Changes apply to every selected file. Nothing is written until you save."
                    )
                }
            }
            Section {
                FieldRow("Composer", text: binding(\.composer), prompt: prompt(\.composer))
                HStack(spacing: 20) {
                    FieldRow("Year", text: binding(\.year), prompt: prompt(\.year))
                    FieldRow("Disc", text: binding(\.disc), prompt: prompt(\.disc), titleWidth: nil)
                }
                FieldRow("Comment", text: binding(\.comment), prompt: prompt(\.comment))
            }
            Section("Tools") {
                LabeledContent("Track numbers") {
                    Button("Number tracks") { library.numberTracks(files) }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .help("Set the track numbers to 1/\(files.count), 2/\(files.count)… in list order")
                }
                LabeledContent("Titles") {
                    Button("Use file names") { library.useFileNamesAsTitles(files) }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .help("Set each title to its file name, without .mp3")
                }
                LabeledContent("Cover art") {
                    HStack {
                        if library.isFetchingThumbnails {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Toggle("Square", isOn: $library.cropsThumbnails)
                            .help("Crop each 16:9 thumbnail to a square, keeping the middle")
                        Button("YouTube thumbnails") {
                            Task { await library.fetchYouTubeThumbnails(for: files) }
                        }
                        .disabled(library.isFetchingThumbnails)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .help("Give each file its own video's thumbnail, using the [video ID] in its file name or a YouTube link in its comment")
                    }
                }
            }
            Section("File names") {
                Toggle("Rename the files to Artist - Title when saving", isOn: renamesFromTags)
                    .help("Each file is named after its own artist and title when you save")
                if files.contains(where: { $0.rename == .fromTags }) {
                    let missing = files.count { $0.rename == .fromTags && $0.plannedName == nil }
                    if missing > 0 {
                        Text("\(missing) of these files have no title yet, so they can't be renamed.")
                            .foregroundStyle(.red)
                    } else if let example = files.first?.plannedName {
                        LabeledContent("For example", value: example)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("\(files.count) Files")
    }

    private var renamesFromTags: Binding<Bool> {
        Binding {
            files.allSatisfy { $0.rename == .fromTags }
        } set: { isOn in
            library.renameFromTags(isOn, files: files)
        }
    }

    private func allEqual<Value: Equatable>(_ keyPath: KeyPath<TagFields, Value>) -> Bool {
        guard let first = files.first?.fields[keyPath: keyPath] else { return true }
        return files.allSatisfy { $0.fields[keyPath: keyPath] == first }
    }

    private func binding(_ keyPath: WritableKeyPath<TagFields, String>) -> Binding<String> {
        Binding {
            Self.shown(keyPath, of: files)
        } set: { value in
            Self.set(keyPath, to: value, on: files)
        }
    }

    /// What a field shows for several files: their value when they all have the same one, else nothing
    /// (the field then says "Mixed").
    static func shown(_ keyPath: KeyPath<TagFields, String>, of files: [EditableFile]) -> String {
        guard let first = files.first?.fields[keyPath: keyPath],
              files.allSatisfy({ $0.fields[keyPath: keyPath] == first }) else { return "" }
        return first
    }

    /// Sets a field on every file, unless `value` is what the field already shows. A text field can write
    /// its text back without the user typing (the Artist field with suggestions does when it appears), and
    /// for files with different values that text is empty: taking it as an edit would clear them all.
    static func set(_ keyPath: WritableKeyPath<TagFields, String>, to value: String, on files: [EditableFile]) {
        guard value != shown(keyPath, of: files) else { return }
        for file in files {
            file.fields[keyPath: keyPath] = value
        }
    }

    private func prompt(_ keyPath: KeyPath<TagFields, String>) -> Text? {
        allEqual(keyPath) ? nil : Text("Mixed")
    }

    private var artworkBinding: Binding<Artwork?> {
        Binding {
            allEqual(\.artwork) ? files.first?.fields.artwork : nil
        } set: { artwork in
            for file in files {
                file.fields.artwork = artwork
            }
        }
    }
}
