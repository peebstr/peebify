import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    enum Section: String, CaseIterable { case albums = "Albums", artists = "Artists", songs = "Songs", favorites = "Favorites" }

    @Environment(Library.self) private var library
    @AppStorage("section") private var section = Section.albums
    @AppStorage("newestFirst") private var newestFirst = false
    @AppStorage("onPhoneOnly") private var onPhoneOnly = false
    @AppStorage(Lyrics.onlineKey) private var onlineLyrics = true
    @State private var showsServer = false
    @State private var showsStorage = false
    @State private var showsImporter = false

    var body: some View {
        NavigationStack {
            Group {
                if library.tracks.isEmpty { empty } else { content }
            }
            .navigationTitle("Library")
            .navigationDestination(for: Album.self) { AlbumView(album: $0) }
            .navigationDestination(for: String.self) { ArtistView(name: $0) }
            .toolbar { toolbar }
            .refreshable { await library.refresh(force: true) }
            .sheet(isPresented: $showsServer) { ServerView() }
            .sheet(isPresented: $showsStorage) { StorageView() }
            .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await library.importFiles(urls) }
                case .failure(let error): library.message = error.localizedDescription
                }
            }
        }
    }

    private var albums: [Album] {
        let shown = onPhoneOnly ? library.albums.filter { $0.tracks.contains { library.localFile($0) != nil } } : library.albums
        return newestFirst ? shown.sorted { $0.created > $1.created } : shown
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Show", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                if library.server != nil, !library.isOnline, !library.isSyncing {
                    Label("Server offline. Music on this iPhone still plays.", systemImage: "wifi.slash")
                        .font(.mono(.footnote)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                switch section {
                case .albums: AlbumGrid(albums: albums)
                case .artists: artists
                case .songs: songs
                case .favorites: favorites
                }
            }
            .padding(.horizontal)
        }
    }

    private var artists: some View {
        let groups = Dictionary(grouping: albums, by: \.artist).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        return LazyVStack(spacing: 14) {
            ForEach(groups, id: \.key) { name, albums in
                NavigationLink(value: name) {
                    HStack(spacing: 12) {
                        Cover(id: albums[0].coverTrack.coverID, points: 60).frame(width: 52, height: 52).clipShape(.circle)
                        VStack(alignment: .leading) {
                            Text(name).lineLimit(1)
                            Text("\(albums.count) \(albums.count == 1 ? "album" : "albums")").font(.mono(.footnote)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(.rect)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var songs: some View {
        let shown = albums.flatMap(\.tracks).filter { !onPhoneOnly || library.localFile($0) != nil }
        return LazyVStack(spacing: 14) { TrackRows(tracks: shown, showsCover: true) }
    }

    @ViewBuilder private var favorites: some View {
        let shown = library.favoriteTracks.filter { !onPhoneOnly || library.localFile($0) != nil }
        if shown.isEmpty {
            ContentUnavailableView("No favorites here", systemImage: "heart", description: Text("Tap the heart in the player to add a song."))
        } else {
            LazyVStack(spacing: 14) { TrackRows(tracks: shown, showsCover: true) }
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No music yet", systemImage: "music.note")
        } description: {
            Text(library.isSyncing ? "Loading your library…" : "Connect to your server, or add files from this iPhone.")
        } actions: {
            Button("Connect to server") { showsServer = true }.buttonStyle(.borderedProminent).tint(.blue)
            Button("Import files") { showsImporter = true }.tint(.blue)
        }
    }

    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Options", systemImage: "ellipsis") {
                Toggle("On this iPhone", systemImage: "iphone", isOn: $onPhoneOnly)
                Toggle("Newest first", systemImage: "clock", isOn: $newestFirst)
                Toggle("Lyrics from LRCLIB", systemImage: "quote.bubble", isOn: $onlineLyrics)
                Divider()
                Button("Import files", systemImage: "square.and.arrow.down") { showsImporter = true }
                Button("Server", systemImage: "server.rack") { showsServer = true }
                Button("Storage", systemImage: "internaldrive") { showsStorage = true }
            }
        }
    }
}

struct AlbumGrid: View {
    let albums: [Album]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
            ForEach(albums) { album in
                NavigationLink(value: album) {
                    VStack(alignment: .leading, spacing: 2) {
                        Cover(id: album.coverTrack.coverID, points: 200)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 10))
                            .padding(.bottom, 6)
                        Text(album.title).font(.mono(.subheadline, .medium))
                        HStack(spacing: 6) {
                            Text(album.artist).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            if let badge = album.badge { Badge(text: badge) }
                        }
                        .font(.mono(.footnote))
                    }
                    .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ArtistView: View {
    @Environment(Library.self) private var library
    let name: String

    var body: some View {
        ScrollView { AlbumGrid(albums: library.albums.filter { $0.artist == name }).padding() }
            .navigationTitle(name)
    }
}

struct AlbumView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var confirmsRemoval = false
    let album: Album

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Cover(id: album.coverTrack.coverID, points: 300)
                    .frame(width: 240, height: 240)
                    .clipShape(.rect(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                VStack(spacing: 4) {
                    Text(album.title).font(.mono(.title2, .bold)).multilineTextAlignment(.center)
                    Text(album.artist).foregroundStyle(.secondary)
                    if album.badge != nil { Text(album.coverTrack.quality).font(.mono(.footnote)).foregroundStyle(.secondary) }
                }
                HStack(spacing: 12) {
                    action("Play", "play.fill") {
                        player.play(album.tracks, at: album.tracks.firstIndex(where: library.isPlayable) ?? 0)
                    }
                    action("Shuffle", "shuffle") { player.play(album.tracks, shuffled: true) }
                }
                LazyVStack(spacing: 14) { TrackRows(tracks: album.tracks, showsCover: false) }.padding(.top, 8)
            }
            .padding()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { downloadButton } }
        .confirmationDialog("Remove this album's downloads from this iPhone?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove downloads", role: .destructive) { library.downloads.remove(album.tracks) }
        }
    }

    private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: icon).font(.mono(.headline, .bold)).frame(maxWidth: .infinity).padding(.vertical, 13)
                .frosted(.rect(cornerRadius: 16), interactive: true)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var downloadButton: some View {
        let missing = album.tracks.filter { library.localFile($0) == nil }
        if missing.contains(where: library.downloads.isActive) {
            ProgressView().accessibilityLabel("Downloading")
        } else if !missing.isEmpty {
            Button("Download", systemImage: "arrow.down") {
                if let server = library.server { library.downloads.start(missing, from: server) }
            }
            .disabled(!library.isOnline)
        } else if album.tracks.contains(where: { library.downloads.file($0) != nil }) {
            Button("Downloaded", systemImage: "checkmark") { confirmsRemoval = true }
        }
    }
}

struct SearchView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var text = ""

    var body: some View {
        let results = library.search(text)
        let albums = Album.group(results)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if text.isEmpty, !library.albums.isEmpty {
                        Button { player.play(library.tracks, shuffled: true) } label: {
                            Label("Shuffle everything", systemImage: "shuffle").font(.mono(.headline, .bold))
                                .frame(maxWidth: .infinity).padding(.vertical, 13)
                                .frosted(.rect(cornerRadius: 16), interactive: true)
                        }
                        .buttonStyle(.plain)
                        Text("Recently added").font(.mono(.title2, .bold))
                        AlbumGrid(albums: Array(library.albums.sorted { $0.created > $1.created }.prefix(10)))
                    }
                    if !results.isEmpty {
                        AlbumGrid(albums: albums.prefix(4).compactMap { match in library.albums.first { $0.id == match.id } })
                        LazyVStack(spacing: 14) { TrackRows(tracks: results, showsCover: true) }
                    }
                }
                .padding()
            }
            .overlay {
                if text.isEmpty, library.albums.isEmpty {
                    ContentUnavailableView("Search your library", systemImage: "magnifyingglass", description: Text("Songs, albums and artists."))
                } else if results.isEmpty, !text.isEmpty { ContentUnavailableView.search(text: text) }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Search")
            .navigationDestination(for: Album.self) { AlbumView(album: $0) }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, albums, artists")
        }
    }
}
