import SwiftUI

/// Corrects an imported song: in the file if it's a FLAC, otherwise only in Peebuz.
struct EditView: View {
    @Environment(Library.self) private var library
    @Environment(Soulseek.self) private var soulseek
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @State private var edit: Edit
    @State private var number: String
    @State private var disc: String
    @State private var cover: Data?
    @State private var matches: [MusicBrainz.Match]?
    @State private var chosen: String?
    @State private var isBusy = false
    @State private var isLoading = false
    @State private var search: Task<Void, Never>?
    /// The file's ids gave an answer, so the button now looks for others.
    @State private var isExact = false
    @FocusState private var isTyping: Bool
    @State private var problem: String?
    @State private var asksToRestore = false

    init(track: Track) {
        self.track = track
        _edit = State(initialValue: Edit(track))
        _number = State(initialValue: track.number > 0 ? "\(track.number)" : "")
        _disc = State(initialValue: "\(track.disc)")
    }

    private var hasChanges: Bool {
        var typed = edit
        (typed.number, typed.disc) = (Int(number) ?? 0, Int(disc) ?? 1)
        return typed != Edit(track) || cover != nil
    }

    var body: some View {
        Sheet(hasChanges: hasChanges) {
            Form {
                Section {
                    HStack {
                        Spacer()
                        Group {
                            if let cover, let image = UIImage(data: cover) { Image(uiImage: image).resizable().scaledToFill() }
                            else { Cover(id: edit.coverID, points: 140) }
                        }
                        .frame(width: 140, height: 140).clipShape(.rect(cornerRadius: 12))
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section { CoverPicker(picture: $cover, isLoading: $isLoading) }.listRowBackground(Color.white.opacity(0.08))
                Section {
                    field("Title", $edit.title)
                    field("Artist", $edit.artist)
                    field("Album", $edit.album)
                    field("Album artist", $edit.albumArtist)
                    field("Track", $number).keyboardType(.numberPad)
                    field("Disc", $disc).keyboardType(.numberPad)
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Button(isBusy ? "Looking…" : isExact ? "Look for other matches" : "Find on MusicBrainz") { search = Task { await find() } }
                        .disabled(isBusy || edit.title.isEmpty).tint(.blue)
                    if let problem { Text(problem).font(.mono(.footnote)).foregroundStyle(.red) }
                    if let matches, matches.isEmpty { Text("No matches. Correct the title or artist and try again.").font(.mono(.footnote)).foregroundStyle(.secondary) }
                    ForEach((matches ?? []).prefix(15)) { match in
                        Button { Task { await use(match) } } label: {
                            MatchRow(title: match.title, details: [match.artist, match.album, match.year], isChosen: match.id == chosen)
                        }
                    }
                } footer: {
                    Text("Sends these details, the length and any MusicBrainz ids in the file to MusicBrainz. It's often busy, so this can take up to a minute. " + (track.format == "FLAC"
                        ? "Changes are saved in the file, and you can undo them here." : "Changes stay in Peebuz, and the file keeps its own tags."))
                }
                .listRowBackground(Color.white.opacity(0.08))
                if library.isEdited(track) {
                    Section {
                        Button("Go back to the original details", role: .destructive) { asksToRestore = true }
                            .confirmationDialog("Go back to the original details?", isPresented: $asksToRestore, titleVisibility: .visible) {
                                Button("Go back", role: .destructive) {
                                    apply(nil)
                                    dismiss()
                                }
                            } message: { Text("Your corrections to this song are lost.") }
                    }
                    .listRowBackground(Color.white.opacity(0.08))
                }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .onDisappear { search?.cancel() }
            .navigationTitle("Edit details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).tint(.blue).disabled(edit.title.isBlank || edit.artist.isBlank || isBusy || isLoading) }
            }
        }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        DetailField(name: name, text: text).focused($isTyping)
    }

    private func find() async {
        isTyping = false
        isBusy = true
        defer { isBusy = false }
        problem = nil
        let song = MusicBrainz.Song(
            title: edit.title, artist: edit.artist, album: edit.album, disc: Int(disc) ?? 1, number: Int(number) ?? 0, duration: track.duration,
            tags: library.importedFile(track).flatMap(FLACFile.init(url:))?.tags ?? [:]
        )
        do {
            let exact = isExact ? nil : try await MusicBrainz.exact(song)
            matches = if let exact { [exact] } else { try await MusicBrainz.find(song) }
            isExact = exact != nil
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func use(_ match: MusicBrainz.Match) async {
        chosen = match.id
        (edit.title, edit.artist, edit.album, edit.albumArtist) = (match.title, match.artist, match.album, match.albumArtist)
        number = match.number > 0 ? "\(match.number)" : ""
        disc = "\(match.disc)"
        isBusy = true
        defer { isBusy = false }
        if let found = await MusicBrainz.cover(match.release), UIImage(data: found) != nil { cover = found }
    }

    private func save() {
        edit.number = Int(number) ?? 0
        edit.disc = Int(disc) ?? 1
        apply(edit)
        dismiss()
    }

    private func apply(_ edit: Edit?) {
        Task {
            await library.edit(track, edit, cover: cover)
            // The file may have a new size.
            await soulseek.updateShares()
        }
    }
}

private struct MatchRow: View {
    let title: String
    let details: [String]
    let isChosen: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(details.filter { !$0.isEmpty }.joined(separator: " · ")).font(.mono(.footnote)).foregroundStyle(.secondary)
            }
            .lineLimit(2)
            Spacer(minLength: 8)
            if isChosen { Image(systemName: "checkmark").foregroundStyle(Style.accent) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Changes what an album's imported songs have in common.
struct AlbumEditView: View {
    @Environment(Library.self) private var library
    @Environment(Soulseek.self) private var soulseek
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var cover: Data?
    @State private var matches: [MusicBrainz.Match]?
    @State private var chosen: String?
    @State private var isBusy = false
    @State private var isLoading = false
    @State private var search: Task<Void, Never>?
    /// The file's ids gave an answer, so the button now looks for others.
    @State private var isExact = false
    @State private var problem: String?
    let album: Album

    init(album: Album) {
        self.album = album
        _title = State(initialValue: album.title)
        _artist = State(initialValue: album.artist)
    }

    var body: some View {
        Sheet(hasChanges: title != album.title || artist != album.artist || cover != nil) {
            Form {
                Section {
                    Group {
                        if let cover, let image = UIImage(data: cover) { Image(uiImage: image).resizable().scaledToFill() }
                        else { Cover(id: album.coverTrack.coverID, points: 140) }
                    }
                    .frame(width: 140, height: 140).clipShape(.rect(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section { CoverPicker(picture: $cover, isLoading: $isLoading) }.listRowBackground(Color.white.opacity(0.08))
                Section {
                    DetailField(name: "Album", text: $title)
                    DetailField(name: "Artist", text: $artist)
                } footer: { Text(scope) }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Button(isBusy ? "Looking…" : isExact ? "Look for other matches" : "Find on MusicBrainz") { search = Task { await find() } }.disabled(isBusy).tint(.blue)
                    if let problem { Text(problem).font(.mono(.footnote)).foregroundStyle(.red) }
                    if let matches, matches.isEmpty { Text("No matches.").font(.mono(.footnote)).foregroundStyle(.secondary) }
                    ForEach((matches ?? []).prefix(15)) { match in
                        Button { Task { await use(match) } } label: {
                            MatchRow(title: match.album, details: [match.albumArtist, match.year], isChosen: match.id == chosen)
                        }
                    }
                } footer: { Text("Sends the details of the first song to MusicBrainz. It's often busy, so this can take up to a minute.") }
                .listRowBackground(Color.white.opacity(0.08))
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .onDisappear { search?.cancel() }
            .navigationTitle("Edit details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await library.edit(album, title: title, artist: artist, cover: cover)
                            await soulseek.updateShares()
                        }
                        dismiss()
                    }
                    .tint(.blue).disabled(title.isBlank || artist.isBlank || isBusy || isLoading)
                }
            }
        }
    }

    private var scope: String {
        let imported = album.tracks.filter { $0.importedPath != nil }
        let count = imported.count, inFiles = imported.count { $0.format == "FLAC" }
        let songs = "Changes \(count) \(count == 1 ? "song" : "songs"). " + (inFiles == count ? "The changes are saved in the files."
            : inFiles == 0 ? "The files keep their own tags." : "The changes are saved in the FLAC files. The others keep their own tags.")
        return count == album.tracks.count ? songs : songs + " Songs from your server stay as they are."
    }

    private func find() async {
        isBusy = true
        defer { isBusy = false }
        problem = nil
        let first = album.tracks.first { $0.importedPath != nil } ?? album.tracks[0]
        let song = MusicBrainz.Song(
            // The album's artist can be "Various Artists", so the song's own is used unless you changed it.
            title: first.title, artist: artist == album.artist ? first.artist : artist, album: title, disc: first.disc, number: first.number, duration: first.duration,
            tags: library.importedFile(first).flatMap(FLACFile.init(url:))?.tags ?? [:]
        )
        do {
            let exact = isExact ? nil : try await MusicBrainz.exact(song)
            if let exact { matches = [exact] } else {
                var seen: Set<String> = []
                matches = try await MusicBrainz.find(song).filter { seen.insert($0.release).inserted }
            }
            isExact = exact != nil
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func use(_ match: MusicBrainz.Match) async {
        chosen = match.id
        (title, artist) = (match.album, match.albumArtist)
        isBusy = true
        defer { isBusy = false }
        if let found = await MusicBrainz.cover(match.release), UIImage(data: found) != nil { cover = found }
    }
}
