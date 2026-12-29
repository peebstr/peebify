import SwiftUI

struct PlaylistList: View {
    @Environment(Library.self) private var library
    @State private var isNaming = false

    var body: some View {
        List {
            Button { isNaming = true } label: {
                PictureRow(title: "New playlist") { Image(systemName: "plus").foregroundStyle(.blue) }.foregroundStyle(.blue)
            }
            .plainRow()
            NavigationLink(value: Shelf.favorites) {
                PictureRow(title: "Favorites", count: library.favoriteTracks.count) { Image(systemName: "heart.fill") }
            }
            .menu(.favorites)
            .plainRow()
            if !library.osu.isEmpty {
                NavigationLink(value: Genre(name: Osu.genre, count: library.osu.count)) {
                    PictureRow(title: Osu.genre, count: library.osu.count) { Cover(id: library.osu.first?.coverID, points: 60) }
                }
                .menu(.genre(Osu.genre))
                .plainRow()
            }
            ForEach(library.playlists.all) { playlist in
                PlaylistRow(playlist: playlist)
            }
            .plainRow()
        }
        .songList()
        .animation(.default, value: library.playlists.all.map(\.id))
        .newPlaylist(isPresented: $isNaming)
    }
}

extension View {
    func newPlaylist(isPresented: Binding<Bool>) -> some View { modifier(NewPlaylist(isPresented: isPresented)) }
}

private struct NewPlaylist: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @State private var name = ""
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.alert("New playlist", isPresented: $isPresented) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                var id: UUID?
                library.changePlaylists { id = $0.create(name) }
                if let id { router.open(id) }
            }.disabled(name.isBlank)
        }
        .onChange(of: isPresented) { if isPresented { name = "" } }
    }
}

struct PlaylistShelf: View {
    @Environment(Library.self) private var library
    @State private var isNaming = false

    var body: some View {
        let playlists = library.playlists.all
        SideScroller {
            NavigationLink(value: Shelf.favorites) {
                cell("Favorites", library.favoriteTracks.count) { Image(systemName: "heart.fill").font(.mono(.largeTitle)) }
            }
            .menu(.favorites)
            if !library.osu.isEmpty {
                NavigationLink(value: Genre(name: Osu.genre, count: library.osu.count)) {
                    cell(Osu.genre, library.osu.count) { Cover(id: library.osu.first?.coverID, points: 200) }
                }
                .menu(.genre(Osu.genre))
            }
            ForEach(playlists) { playlist in
                let entries = library.entries(playlist)
                NavigationLink(value: playlist.id) {
                    cell(playlist.name, entries.count) { Cover(id: playlist.shownCover ?? entries.first?.track.coverID, points: 200) }
                }
                .menu(.playlist(playlist.id))
            }
            if playlists.isEmpty {
                Button { isNaming = true } label: { cell("New playlist") { Image(systemName: "plus").font(.mono(.largeTitle)) } }
            }
        }
        .buttonStyle(.plain)
        .newPlaylist(isPresented: $isNaming)
    }

    private func cell(_ title: String, _ count: Int? = nil, @ViewBuilder picture: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            picture().frame(width: 150, height: 150).background(.white.opacity(0.08)).clipShape(.rect(cornerRadius: 10)).padding(.bottom, 6)
            Text(title).font(.mono(.subheadline, .medium))
            if let count { Text("\(count) \(count == 1 ? "song" : "songs")").font(.mono(.footnote)).foregroundStyle(.secondary) }
        }
        .nameLines()
        .frame(width: 150)
        .contentShape(.rect)
    }
}

struct PlaylistRow: View {
    @Environment(Library.self) private var library
    let playlist: Playlist

    var body: some View {
        let entries = library.entries(playlist)
        NavigationLink(value: playlist.id) {
            PictureRow(title: playlist.name, count: entries.count, isClashing: playlist.clash != nil) { Cover(id: playlist.shownCover ?? entries.first?.track.coverID, points: 60) }
        }
        .menu(.playlist(playlist.id))
    }
}

private struct ClashRow: View {
    @Environment(Library.self) private var library
    @State private var asks = false
    let playlist: Playlist
    let clash: Playlist.Clash

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Changed here and on your server", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Button { asks = true } label: { Text("Choose which to keep").frame(minHeight: 44).contentShape(.rect) }.buttonStyle(.plain).foregroundStyle(.blue)
        }
        .font(.mono(.footnote))
        .confirmationDialog("Which version do you want to keep?", isPresented: $asks, titleVisibility: .visible) {
            Button("Keep both") { settle(.both) }
            Button("This iPhone's") { settle(.phone) }
            Button("The server's") { settle(.server) }
        } message: {
            Text("This iPhone's: \(summary(playlist.content, playlist.songs.count)). The server's: \(summary(clash.theirs, clash.theirs.songs.count)). Neither changes until you choose.")
        }
    }

    private func summary(_ content: Playlist.Content, _ count: Int) -> String { "\"\(content.name)\" with \(count) \(count == 1 ? "song" : "songs")" }
    private func settle(_ choice: Playlist.Choice) { withAnimation { library.changePlaylists { $0.settle(playlist.id, choice) } } }
}

struct PictureRow<Picture: View>: View {
    let title: String
    var count: Int?
    var isClashing = false
    @ViewBuilder let picture: Picture

    var body: some View {
        HStack(spacing: 12) {
            picture.frame(width: 52, height: 52).background(.white.opacity(0.08)).clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).nameLines()
                if let count { Text("\(count) \(count == 1 ? "song" : "songs")").font(.mono(.footnote)).foregroundStyle(.secondary) }
            }
            Spacer()
            if isClashing { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityLabel("Changed here and on your server") }
        }
        .contentShape(.rect)
    }
}

struct FavoritesView: View {
    @Environment(Library.self) private var library
    @State private var selection = Selection()

    var body: some View {
        let shown = library.filtered(library.favoriteTracks)
        List {
            if library.filter.isOn { FilterLine().buttonStyle(.plain).plainRow() }
            if !shown.isEmpty { PlayButtons(tracks: shown, subject: .favorites).plainRow() }
            TrackRows(tracks: shown, subject: .favorites)
        }
        .songList()
        .animation(.default, value: library.favorites.count)
        .selecting(selection, from: shown)
        .overlay {
            if library.favoriteTracks.isEmpty {
                Blank("No favorites yet", "heart", "Tap the heart in the player, or hold a song and tap Favorite.")
            } else if shown.isEmpty {
                Blank("None match your filters", "line.3.horizontal.decrease", "Clear the filters to see all your favorites.")
            }
        }
        .toolbar {
            if !shown.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    OptionsMenu(subject: .favorites, tracks: shown, selection: selection)
                    DownloadButton(tracks: shown)
                }
            }
        }
        .pageTitle("Favorites")
    }
}

struct PlaylistView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var editMode = EditMode.inactive
    @State private var selection = Selection()
    let id: UUID

    var body: some View {
        if let playlist = library.playlists[id] {
            let entries = library.entries(playlist)
            let tracks = entries.map(\.track)
            List {
                VStack(spacing: 16) {
                    Cover(id: playlist.shownCover ?? tracks.first?.coverID, points: 300)
                        .frame(width: 240, height: 240)
                        .clipShape(.rect(cornerRadius: 12))
                    VStack(spacing: 6) {
                        Text(playlist.name).font(.mono(.title2, .bold))
                        if let comment = playlist.comment, !comment.isEmpty { Text(comment).font(.mono(.footnote)) }
                        if !tracks.isEmpty { Text(tracks.details).font(.mono(.footnote)).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.center)
                    if tracks.isEmpty {
                        Text("No songs yet. Hold a song and tap Add to playlist.").font(.mono(.footnote)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else {
                        PlayButtons(tracks: tracks, subject: .playlist(id))
                    }
                }
                .frame(maxWidth: .infinity)
                .plainRow()
                if let clash = playlist.clash { ClashRow(playlist: playlist, clash: clash).plainRow() }
                ForEach(Listed.all(tracks)) { row in
                    let removal = playlist.isReadOnly ? nil : Removal(title: "Remove from playlist") { remove([entries[row.position].index]) }
                    TrackButton(track: row.track, removal: removal) { player.play(tracks, at: row.position, from: .playlist(id)) }
                        .swipeActions(edge: .trailing) {
                            // Rows with their own swipe actions lose the built-in delete.
                            if let removal, !selection.isOn { Button("Remove", systemImage: "minus.circle", role: .destructive, action: removal.action).tint(.red) }
                        }
                }
                .onDelete(perform: playlist.isReadOnly ? nil : { rows in
                    remove(rows.map { entries[$0].index })
                })
                .onMove(perform: playlist.isReadOnly ? nil : { rows, target in
                    let place = target < entries.count ? entries[target].index : playlist.songs.count
                    change { $0.songs.move(fromOffsets: IndexSet(rows.map { entries[$0].index }), toOffset: place) }
                })
                .plainRow()
            }
            .songList()
            .environment(\.editMode, $editMode)
            .selecting(selection, from: tracks, remove: playlist.isReadOnly ? nil : { picked in
                let ids = Set(picked.map(\.id))
                remove(playlist.songs.indices.filter { ids.contains(playlist.songs[$0]) })
            })
            .pageTitle(playlist.name, belowHeader: true)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if editMode.isEditing {
                        Button("Done") { withAnimation { editMode = .inactive } }.tint(.blue)
                    } else {
                        OptionsMenu(subject: .playlist(id), tracks: tracks, selection: selection, reorder: playlist.isReadOnly || tracks.isEmpty ? nil : {
                            withAnimation { selection.stop(); editMode = .active }
                        }) { dismiss() }
                        DownloadButton(tracks: tracks)
                    }
                }
            }
        } else {
            Blank("This playlist is gone", "music.note.list")
        }
    }

    private func change(_ edit: (inout Playlist) -> Void) { library.changePlaylists { $0.edit(id, edit) } }

    private func remove(_ places: [Int]) {
        guard let songs = library.playlists[id]?.songs else { return }
        let removed = places.sorted().filter(songs.indices.contains).map { ($0, songs[$0]) }
        withAnimation { change { $0.songs.remove(atOffsets: IndexSet(removed.map(\.0))) } }
        library.say(removed.count == 1 ? "Removed from playlist" : "Removed \(removed.count) songs from playlist") { [library, id] in
            withAnimation { library.changePlaylists { $0.edit(id) { for (place, song) in removed { $0.songs.insert(song, at: min(place, $0.songs.count)) } } } }
        }
    }
}

struct PlaylistEditView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var comment: String
    @State private var picture: Data?
    @State private var removesCover = false
    @State private var isLoading = false
    let playlist: Playlist
    let songCover: String?

    init(playlist: Playlist, songCover: String?) {
        (self.playlist, self.songCover) = (playlist, songCover)
        _name = State(initialValue: playlist.name)
        _comment = State(initialValue: playlist.comment ?? "")
    }

    var body: some View {
        Sheet(hasChanges: name != playlist.name || comment != playlist.comment ?? "" || picture != nil || removesCover) {
            Form {
                Section {
                    Group {
                        if let picture, let image = UIImage(data: picture) { Image(uiImage: image).resizable().scaledToFill() }
                        else { Cover(id: (removesCover ? nil : playlist.shownCover) ?? songCover, points: 140) }
                    }
                    .frame(width: 140, height: 140).clipShape(.rect(cornerRadius: 12))
                    .overlay { if isLoading { ProgressView() } }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    CoverPicker(picture: $picture, isLoading: $isLoading).onChange(of: picture) { if picture != nil { removesCover = false } }
                    if !removesCover, picture != nil || playlist.hasOwnCover == true {
                        Button("Use the automatic cover") { (picture, removesCover) = (nil, true) }.tint(.blue)
                    }
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    DetailField(name: "Name", text: $name)
                    TextField("Description", text: $comment, axis: .vertical).lineLimit(3...8)
                } footer: {
                    if library.server != nil { Text("Your server gets these too.") }
                }
                .listRowBackground(Color.white.opacity(0.08))
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Edit details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).tint(.blue).disabled(name.isBlank || isLoading) }
            }
        }
    }

    private func save() {
        library.changePlaylists {
            $0.edit(playlist.id) {
                $0.name = name
                if comment != $0.comment ?? "" { $0.comment = comment }
            }
        }
        if picture != nil || removesCover { library.setCover(playlist.id, picture) }
        dismiss()
    }
}

struct PlaylistPicker: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    let tracks: [Track]
    var added: () -> Void = {}

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("New playlist", text: $name).onSubmit(create)
                        Button(action: create) { Text("Create").frame(minWidth: 44, minHeight: 44).contentShape(.rect) }
                            .buttonStyle(.borderless).tint(.blue).disabled(name.isBlank)
                            .padding(.vertical, -10)
                    }
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    ForEach(library.playlists.all.filter { !$0.isReadOnly }) { playlist in
                        let isIn = tracks.allSatisfy { playlist.songs.contains($0.id) }
                        Button {
                            library.changePlaylists { $0.add(tracks, to: playlist.id) }
                            library.say("Added to \(playlist.name)")
                            dismiss()
                            added()
                        } label: {
                            HStack {
                                Text(playlist.name).lineLimit(1)
                                Spacer()
                                if isIn { Image(systemName: "checkmark").accessibilityLabel("Already added") }
                            }
                        }
                        .disabled(isIn)
                    }
                }
                .listRowBackground(Color.white.opacity(0.08))
            }
            .scrollContentBackground(.hidden)
            .listSectionSpacing(.default)
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.black)
    }

    private func create() {
        guard !name.isBlank else { return }
        library.changePlaylists { $0.create(name, tracks) }
        library.say("Added to \(name)")
        dismiss()
        added()
    }
}

extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
