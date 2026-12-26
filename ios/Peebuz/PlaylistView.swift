import SwiftUI

struct PlaylistList: View {
    @Environment(Library.self) private var library
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        List {
            Button { name = ""; isNaming = true } label: {
                row("New playlist") { Image(systemName: "plus").foregroundStyle(.blue) }.foregroundStyle(.blue)
            }
            .plainRow()
            NavigationLink(value: Shelf.favorites) {
                row("Favorites", library.favoriteTracks.count) { Image(systemName: "heart.fill") }
            }
            .plainRow()
            ForEach(library.playlists.all) { playlist in
                let entries = library.entries(playlist)
                NavigationLink(value: playlist.id) {
                    row(playlist.name, entries.count) { Cover(id: entries.first?.track.coverID, points: 60) }
                }
            }
            .plainRow()
        }
        .songList()
        .alert("New playlist", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { library.changePlaylists { $0.create(name) } }.disabled(name.isBlank)
        }
    }

    private func row(_ title: String, _ count: Int? = nil, @ViewBuilder picture: () -> some View) -> some View {
        HStack(spacing: 12) {
            picture().frame(width: 52, height: 52).background(.white.opacity(0.08)).clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let count { Text("\(count) \(count == 1 ? "song" : "songs")").font(.mono(.footnote)).foregroundStyle(.secondary) }
            }
            Spacer()
        }
        .contentShape(.rect)
    }
}

struct FavoritesView: View {
    @Environment(Library.self) private var library

    var body: some View {
        let shown = library.filtered(library.favoriteTracks)
        List {
            if library.filter.isOn { FilterLine().buttonStyle(.plain).plainRow() }
            PlayButtons(tracks: shown).plainRow()
            TrackRows(tracks: shown)
        }
        .songList()
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView("No favorites here", systemImage: "heart", description: Text("Tap the heart in the player to add a song."))
            }
        }
        .navigationTitle("Favorites")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PlaylistView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var editMode = EditMode.inactive
    @State private var isNaming = false
    @State private var confirmsDelete = false
    @State private var name = ""
    let id: UUID

    var body: some View {
        if let playlist = library.playlists[id] {
            let entries = library.entries(playlist)
            let tracks = entries.map(\.track)
            List {
                PlayButtons(tracks: tracks).plainRow()
                ForEach(Array(entries.enumerated()), id: \.offset) { position, entry in
                    Button { player.play(tracks, at: position) } label: { TrackRow(track: entry.track) }
                        .disabled(!library.isPlayable(entry.track))
                        .trackMenu(entry.track)
                        .swipeActions(edge: .trailing) {
                            // Rows with their own swipe actions lose the built-in delete.
                            if !playlist.isReadOnly {
                                Button("Remove", systemImage: "trash", role: .destructive) { change { $0.songs.remove(at: entry.index) } }.tint(.red)
                            }
                        }
                }
                .onDelete(perform: playlist.isReadOnly ? nil : { rows in
                    change { $0.songs.remove(atOffsets: IndexSet(rows.map { entries[$0].index })) }
                })
                .onMove(perform: playlist.isReadOnly ? nil : { rows, target in
                    let place = target < entries.count ? entries[target].index : playlist.songs.count
                    change { $0.songs.move(fromOffsets: IndexSet(rows.map { entries[$0].index }), toOffset: place) }
                })
                .plainRow()
            }
            .songList()
            .buttonStyle(.plain)
            .environment(\.editMode, $editMode)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView("No songs yet", systemImage: "music.note.list", description: Text("Hold a song and tap Add to playlist."))
                }
            }
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if editMode.isEditing {
                        Button("Done") { withAnimation { editMode = .inactive } }.tint(.blue)
                    } else {
                        DownloadButton(tracks: tracks)
                        if !playlist.isReadOnly {
                            Menu("Options", systemImage: "ellipsis") {
                                Button("Edit songs", systemImage: "arrow.up.arrow.down") { withAnimation { editMode = .active } }
                                Button("Rename", systemImage: "pencil") { name = playlist.name; isNaming = true }
                                Button("Delete playlist", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                            }
                        }
                    }
                }
            }
            .alert("Rename playlist", isPresented: $isNaming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { change { $0.name = name } }.disabled(name.isBlank)
            }
            .confirmationDialog(
                playlist.serverID == nil ? "Delete this playlist?" : "Delete this playlist here and on the server?",
                isPresented: $confirmsDelete, titleVisibility: .visible
            ) {
                Button("Delete playlist", role: .destructive) {
                    dismiss()
                    library.changePlaylists { $0.delete(id) }
                }
            } message: { Text("The songs stay in your library.") }
        } else {
            ContentUnavailableView("This playlist is gone", systemImage: "music.note.list")
        }
    }

    private func change(_ edit: (inout Playlist) -> Void) { library.changePlaylists { $0.edit(id, edit) } }
}

struct PlaylistPicker: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    let tracks: [Track]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("New playlist", text: $name).onSubmit(create)
                        Button("Create", action: create).tint(.blue).disabled(name.isBlank)
                    }
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    ForEach(library.playlists.all.filter { !$0.isReadOnly }) { playlist in
                        let isIn = tracks.allSatisfy { playlist.songs.contains($0.id) }
                        Button {
                            library.changePlaylists { $0.add(tracks, to: playlist.id) }
                            dismiss()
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
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground { Style.sheet }
    }

    private func create() {
        guard !name.isBlank else { return }
        library.changePlaylists { $0.create(name, tracks) }
        dismiss()
    }
}

private extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
