import SwiftUI

/// Something with songs that you can hold, or open and tap "…". Both show the same menu.
enum Subject {
    case album(Album), artist(String), playlist(UUID), favorites, mix(Mix), genre(String)
}

private extension Library {
    func tracks(of subject: Subject) -> [Track] {
        switch subject {
        case .album(let album): return album.tracks
        case .artist(let name):
            let (albums, guest) = music(by: name)
            return albums.flatMap(\.tracks) + guest
        case .playlist(let id): return playlists[id].map { entries($0).map(\.track) } ?? []
        case .favorites: return favoriteTracks
        case .mix(let mix): return tracks(in: mix)
        case .genre(let name): return tracks(inGenre: name)
        }
    }
}

extension View {
    func menu(_ subject: Subject) -> some View { modifier(SubjectMenu(subject: subject)) }
}

private struct SubjectMenu: ViewModifier {
    @State private var open = Opened()
    let subject: Subject

    func body(content: Content) -> some View {
        content.contextMenu { SubjectItems(subject: subject, open: $open) }.modifier(Followups(subject: subject, open: $open))
    }
}

/// The "…" of a page.
struct OptionsMenu: View {
    @State private var open = Opened()
    let subject: Subject
    /// What the page shows, which can be filtered or older than the library.
    let tracks: [Track]
    let selection: Selection?
    var reorder: (() -> Void)?
    var deleted: () -> Void = {}

    var body: some View {
        Menu("Options", systemImage: "ellipsis") { SubjectItems(subject: subject, shown: tracks, selection: selection, reorder: reorder, open: $open) }
            .modifier(Followups(subject: subject, shown: tracks, deleted: deleted, open: $open))
    }
}

/// The sheets and questions a menu leads to.
private struct Opened {
    var isAdding = false, isEditing = false, confirmsRemoval = false, confirmsDelete = false
}

/// A view of its own, so songs are only gathered when a menu opens.
private struct SubjectItems: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    let subject: Subject
    /// Set on a page, which has its own Play and Shuffle buttons.
    var shown: [Track]?
    var selection: Selection?
    var reorder: (() -> Void)?
    @Binding var open: Opened

    private var playlist: Playlist? {
        guard case .playlist(let id) = subject, let playlist = library.playlists[id], !playlist.isReadOnly else { return nil }
        return playlist
    }

    var body: some View {
        let tracks = shown ?? library.tracks(of: subject)
        if !tracks.isEmpty {
            if shown == nil {
                ControlGroup {
                    Button("Play", systemImage: "play") { player.play(tracks) }
                    Button("Shuffle", systemImage: "shuffle") { player.play(tracks, shuffled: true) }
                    playNext(tracks)
                }
                .disabled(!tracks.contains(where: library.isPlayable))
            }
            Section {
                if shown != nil { playNext(tracks) }
                Button("Add to queue", systemImage: "text.append") { player.playLast(tracks) }.disabled(!tracks.contains(where: library.isPlayable))
            }
            Section {
                Button("Add to playlist", systemImage: "text.badge.plus") { open.isAdding = true }
                if let selection { SelectButton(selection: selection) }
            }
            if case .album(let album) = subject { Button("Go to artist", systemImage: "person") { router.open(album.artist) } }
        }
        Section {
            let missing = tracks.filter { library.localFile($0) == nil && !library.downloads.isActive($0) }
            if !missing.isEmpty, let server = library.server, library.isOnline {
                Button("Download", systemImage: "arrow.down") { library.downloads.start(missing, from: server) }
            }
            if tracks.contains(where: library.downloads.isActive) {
                Button("Stop download", systemImage: "stop.circle") { library.downloads.cancel(tracks) }
            }
            if let reorder { Button("Reorder or remove", systemImage: "line.3.horizontal", action: reorder) }
            if playlist != nil || isAlbum && tracks.contains(where: { $0.importedPath != nil }) {
                Button("Edit details", systemImage: "pencil") { open.isEditing = true }
            }
        }
        Section {
            if tracks.contains(where: { library.downloads.file($0) != nil }) {
                Button("Remove downloads", systemImage: "trash", role: .destructive) { open.confirmsRemoval = true }
            }
            if isAlbum, tracks.contains(where: { library.importedFile($0) != nil }) {
                Button("Delete from this iPhone", systemImage: "trash", role: .destructive) { open.confirmsDelete = true }
            }
            if playlist != nil {
                Button("Delete playlist", systemImage: "trash", role: .destructive) { open.confirmsDelete = true }
            }
        }
    }

    private var isAlbum: Bool { if case .album = subject { true } else { false } }

    private func playNext(_ tracks: [Track]) -> some View {
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(tracks) }.disabled(!tracks.contains(where: library.isPlayable))
    }
}

private struct Followups: ViewModifier {
    @Environment(Library.self) private var library
    let subject: Subject
    var shown: [Track]?
    var deleted: () -> Void = {}
    @Binding var open: Opened

    private var tracks: [Track] { shown ?? library.tracks(of: subject) }

    @ViewBuilder func body(content: Content) -> some View {
        let shared = content
            .sheet(isPresented: $open.isAdding) { PlaylistPicker(tracks: tracks) }
            .confirmationDialog("Remove these downloads from this iPhone?", isPresented: $open.confirmsRemoval, titleVisibility: .visible) {
                Button("Remove downloads", role: .destructive) { library.downloads.remove(tracks) }
            }
        switch subject {
        case .album(let album):
            shared.sheet(isPresented: $open.isEditing) { AlbumEditView(album: album) }
                .deletion(of: album.tracks.filter { library.importedFile($0) != nil }, isPresented: $open.confirmsDelete)
        case .playlist(let id):
            shared.sheet(isPresented: $open.isEditing) {
                if let playlist = library.playlists[id] { PlaylistEditView(playlist: playlist, songCover: tracks.first?.coverID) }
            }
            .confirmationDialog(
                library.playlists[id]?.serverID == nil ? "Delete this playlist?" : "Delete this playlist here and on the server?",
                isPresented: $open.confirmsDelete, titleVisibility: .visible
            ) {
                Button("Delete playlist", role: .destructive) {
                    deleted()
                    library.changePlaylists { $0.delete(id) }
                }
            } message: { Text("The songs stay in your library.") }
        default: shared
        }
    }
}

/// Takes a song out of the list it's in.
struct Removal {
    let title: String
    /// It deletes the file, so the menu needs no other way to do that.
    var deletes = false
    let action: () -> Void
}

extension View {
    func trackMenu(_ track: Track, isInAlbum: Bool = false, queued: Queued? = nil, removal: Removal? = nil) -> some View {
        modifier(TrackMenu(track: track, isInAlbum: isInAlbum, queued: queued, removal: removal))
    }
}

/// For songs already in the queue, which can only move there.
struct Queued {
    /// Not there for the song that's playing or already next.
    var toTop: (() -> Void)?
}

private struct TrackMenu: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @Environment(Selection.self) private var selection: Selection?
    @State private var showsInfo = false
    @State private var isAdding = false
    let track: Track
    let isInAlbum: Bool
    let queued: Queued?
    let removal: Removal?

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading) {
                if let queued {
                    if let toTop = queued.toTop { Button("Move to top", systemImage: "arrow.up.to.line", action: toTop).tint(.indigo) }
                } else if !isSelecting, library.isPlayable(track) {
                    Button("Add to queue", systemImage: "text.append") { player.playLast([track]) }.tint(.blue)
                    Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]) }.tint(.indigo)
                }
            }
            // While selecting, the bar at the bottom has all of this.
            .contextMenu { if !isSelecting { items } }
            .sheet(isPresented: $showsInfo) { SongInfo(shown: track) }
            .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: [track]) }
    }

    private var isSelecting: Bool { selection?.isOn == true }

    @ViewBuilder private var items: some View {
        let isFavorite = library.favorites.contains(track.id)
        ControlGroup {
            if let queued {
                if let toTop = queued.toTop { Button("Move to top", systemImage: "arrow.up.to.line", action: toTop) }
            } else {
                Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]) }.disabled(!library.isPlayable(track))
                Button("Add to queue", systemImage: "text.append") { player.playLast([track]) }.disabled(!library.isPlayable(track))
            }
            Button("Favorite", systemImage: isFavorite ? "heart.fill" : "heart") { library.toggleFavorite(track) }
                .accessibilityLabel(isFavorite ? "Remove from favorites" : "Add to favorites")
        }
        Section {
            Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
            if let selection {
                Button("Select songs", systemImage: "checkmark.circle") { withAnimation { selection.start(with: track) } }
            }
        }
        if let album = library.album(of: track) {
            Section {
                if !isInAlbum { Button("Go to album", systemImage: "square.stack") { router.open(album) } }
                Button("Go to artist", systemImage: "person") { router.open(track.mainArtist) }
            }
        }
        Section {
            if library.downloads.isActive(track) {
                Button("Stop download", systemImage: "stop.circle") { library.downloads.cancel([track]) }
            } else if library.localFile(track) == nil, library.isOnline, let server = library.server {
                Button("Download", systemImage: "arrow.down") { library.downloads.start([track], from: server) }
            }
            Button("Song info", systemImage: "info.circle") { showsInfo = true }
        }
        Section {
            if let removal { Button(removal.title, systemImage: removal.deletes ? "trash" : "minus.circle", role: .destructive, action: removal.action) }
            // Deleting an imported song is in the song info, further from a slip of the finger.
            if removal?.deletes != true, library.downloads.file(track) != nil {
                Button("Remove download", systemImage: "trash", role: .destructive) { library.downloads.remove([track]) }
            }
        }
    }
}
