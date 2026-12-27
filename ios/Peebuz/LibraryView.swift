import SwiftUI

struct LibraryView: View {
    enum Section: String, CaseIterable { case albums = "Albums", artists = "Artists", songs = "Songs", playlists = "Playlists" }

    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @AppStorage("section") private var section = Section.albums
    @AppStorage("order") private var order = Order.title
    @State private var showsFilter = false

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.library) {
            Group {
                if library.tracks.isEmpty { EmptyLibrary() } else { content }
            }
            .libraryDestinations()
            .toolbar { toolbar }
            .tabRoot("Library")
            .sheet(isPresented: $showsFilter) { FilterView() }
        }
    }

    private var content: some View {
        Group {
            switch section {
            case .albums: ScrollView { AlbumGrid(albums: library.filteredAlbums(by: order)).padding() }
            case .artists: ArtistList(albums: library.filteredAlbums())
            case .songs: SongList(tracks: library.filtered(library.tracks), order: order)
            case .playlists: PlaylistList()
            }
        }
        .refreshable { await library.refresh(force: true) }
        .overlay {
            if library.filter.isOn, section != .playlists, library.filteredAlbums().isEmpty {
                Blank("No songs match", "line.3.horizontal.decrease")
            }
        }
        .safeAreaBar(edge: .top) {
            VStack(spacing: 10) {
                Picker("Show", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                OfflineLine()
                if library.filter.isOn, section != .playlists { FilterLine() }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !library.tracks.isEmpty {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort by", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue) } }
                }
                .disabled(section == .artists || section == .playlists)
                Button("Filters", systemImage: "line.3.horizontal.decrease") { showsFilter = true }
                    .tint(library.filter.isOn ? .blue : .white)
                    .disabled(section == .playlists)
                    .accessibilityValue(library.filter.summary)
            }
        }
    }
}

private struct SongList: View {
    private struct Request: Equatable { let tracks: [Track], order: Order }

    let tracks: [Track]
    let order: Order
    @State private var shown: (tracks: [Track], parts: [Order.Part]) = ([], [])
    @State private var selection = Selection()

    var body: some View {
        List {
            ForEach(shown.parts) { part in
                Section { TrackRows(tracks: shown.tracks, range: part.range) }.sectionIndexLabel(part.letter)
            }
        }
        .songList()
        .listSectionIndexVisibility(order != .newest && tracks.count > 30 ? .visible : .hidden)
        .selecting(selection, from: shown.tracks)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { SelectButton(selection: selection) } }
        .task(id: Request(tracks: tracks, order: order)) {
            let sorted = await Self.sort(tracks, by: order)
            if !Task.isCancelled { shown = sorted }
        }
    }

    @concurrent private static func sort(_ tracks: [Track], by order: Order) async -> ([Track], [Order.Part]) { order.parts(tracks) }
}

private struct ArtistList: View {
    let albums: [Album]

    var body: some View {
        let artists = Artist.all(in: albums)
        List {
            ForEach(Order.Part.split(artists.map(\.name))) { part in
                Section {
                    ForEach(artists[part.range]) { ArtistRow(artist: $0) }.plainRow()
                }
                .sectionIndexLabel(part.letter)
            }
        }
        .songList()
        .listSectionIndexVisibility(artists.count > 20 ? .visible : .hidden)
    }
}

struct ArtistRow: View {
    let artist: Artist

    var body: some View {
        NavigationLink(value: artist.name) {
            HStack(spacing: 12) {
                Cover(id: (artist.albums.first?.coverTrack ?? artist.songs.first)?.coverID, points: 60).frame(width: 52, height: 52).clipShape(.circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artist.name).lineLimit(1)
                    Text(artist.details).font(.mono(.footnote)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct FilterLine: View {
    @Environment(Library.self) private var library

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(library.filter.summary).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            Button("Clear") { library.filter = Filter() }.foregroundStyle(.blue)
        }
        .font(.mono(.footnote))
    }
}

struct AlbumGrid: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let albums: [Album]
    var showsYear = false

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 300 : 150), spacing: 16, alignment: .top)], spacing: 20) {
            ForEach(albums) { AlbumCell(album: $0, showsYear: showsYear) }
        }
    }
}

struct AlbumCell: View {
    let album: Album
    var showsQuality = true
    /// Instead of the artist, on the artist's own page.
    var showsYear = false

    var body: some View {
        NavigationLink(value: album) {
            VStack(alignment: .leading, spacing: 2) {
                Cover(id: album.coverTrack.coverID, points: 200)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 10))
                    .padding(.bottom, 6)
                Text(album.title).font(.mono(.subheadline, .medium))
                HStack(spacing: 6) {
                    Text(showsYear ? album.year.map(String.init) ?? "" : album.artist).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if showsQuality, album.typical.isHiRes { Badge(text: album.typical.badge).layoutPriority(1) }
                }
                .font(.mono(.footnote))
                .frame(minHeight: 22)
            }
            .lineLimit(1)
        }
        .buttonStyle(.plain)
        .modifier(AlbumMenu(album: album))
    }
}

private struct AlbumMenu: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @State private var isAdding = false
    @State private var isEditing = false
    @State private var confirmsDelete = false
    @State private var confirmsRemoval = false
    let album: Album

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ControlGroup {
                    Button("Play", systemImage: "play") { player.play(album.tracks, at: album.tracks.firstIndex(where: library.isPlayable) ?? 0) }
                    Button("Shuffle", systemImage: "shuffle") { player.play(album.tracks, shuffled: true) }
                    Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(album.tracks) }
                }
                Section {
                    Button("Add to queue", systemImage: "text.append") { player.playLast(album.tracks) }
                    Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
                    Button("Go to artist", systemImage: "person") { router.open(album.artist) }
                }
                let missing = album.tracks.filter { library.localFile($0) == nil && !library.downloads.isActive($0) }
                if !missing.isEmpty, let server = library.server, library.isOnline {
                    Button("Download", systemImage: "arrow.down") { library.downloads.start(missing, from: server) }
                }
                if album.tracks.contains(where: library.downloads.isActive) {
                    Button("Stop download", systemImage: "stop.circle") { library.downloads.cancel(album.tracks) }
                }
                if album.tracks.contains(where: { library.downloads.file($0) != nil }) {
                    Button("Remove downloads", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
                }
                if album.tracks.contains(where: { $0.importedPath != nil }) {
                    Button("Edit album", systemImage: "pencil") { isEditing = true }
                }
                if album.tracks.contains(where: { library.importedFile($0) != nil }) {
                    Button("Delete from this iPhone", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                }
            }
            .confirmationDialog("Remove these downloads from this iPhone?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove downloads", role: .destructive) { library.downloads.remove(album.tracks) }
            }
            .deletion(of: album.tracks.filter { library.importedFile($0) != nil }, isPresented: $confirmsDelete)
            .sheet(isPresented: $isEditing) { AlbumEditView(album: album) }
            .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: album.tracks) }
    }
}

struct GenreView: View {
    @Environment(Library.self) private var library
    @State private var selection = Selection()
    let genre: Genre

    var body: some View {
        let tracks = library.albums.flatMap(\.tracks).filter { $0.genres?.contains(genre.name) ?? false }
        List {
            PlayButtons(tracks: tracks).plainRow()
            TrackRows(tracks: tracks)
        }
        .songList()
        .selecting(selection, from: tracks)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { SelectButton(selection: selection) } }
        .navigationTitle(genre.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AlbumView: View {
    @Environment(Library.self) private var library
    @State private var isAdding = false
    @State private var isEditing = false
    @State private var selection = Selection()
    let shown: Album

    var body: some View {
        // The library may have changed since this opened.
        let album = shown.tracks.lazy.compactMap(library.album).first ?? shown
        let typical = library.asPlayed(album.typical)
        let discs = album.discs
        List {
            VStack(spacing: 16) {
                Cover(id: album.coverTrack.coverID, points: 300)
                    .frame(width: 240, height: 240)
                    .clipShape(.rect(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                VStack(spacing: 6) {
                    Text(album.title).font(.mono(.title2, .bold)).multilineTextAlignment(.center)
                    ArtistButton(name: album.artist)
                    Text(album.details).font(.mono(.footnote)).foregroundStyle(.secondary)
                    Text(typical.quality).font(.mono(.footnote, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.3)))
                        .padding(.top, 4)
                }
                PlayButtons(tracks: album.tracks)
            }
            .frame(maxWidth: .infinity)
            .plainRow()
            ForEach(discs, id: \.self) { disc in
                Section {
                    TrackRows(tracks: album.tracks, range: disc, usual: .init(artist: album.artist, badge: typical.badge))
                } header: {
                    if discs.count > 1 { Text("Disc \(album.tracks[disc.lowerBound].disc)").font(.mono(.footnote, .bold)) }
                }
            }
        }
        .songList()
        .selecting(selection, from: album.tracks)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
                Menu("Options", systemImage: "ellipsis") {
                    SelectButton(selection: selection)
                    if album.tracks.contains(where: { $0.importedPath != nil }) {
                        Button("Edit album", systemImage: "pencil") { isEditing = true }
                    }
                }
                DownloadButton(tracks: album.tracks)
            }
        }
        .sheet(isPresented: $isEditing) { AlbumEditView(album: album) }
        .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: album.tracks) }
    }
}

private struct ArtistButton: View {
    @Environment(Router.self) private var router
    let name: String

    var body: some View {
        Button { router.open(name) } label: {
            HStack(spacing: 4) {
                Text(name)
                Image(systemName: "chevron.right").font(.mono(.caption2, .bold))
            }
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the artist")
    }
}

struct SearchView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(Player.self) private var player
    @State private var text = ""
    @State private var selection = Selection()
    @FocusState private var isTyping: Bool

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.search) {
            Group {
                if text.isEmpty { browse } else { SearchResults(text: text) }
            }
            .scrollDismissesKeyboard(.immediately)
            .selecting(selection, from: library.search(text))
            .tabRoot("Search")
            .libraryDestinations()
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, albums, artists, playlists")
            .searchFocused($isTyping)
            // The keyboard would cover the player.
            .onChange(of: player.index) { isTyping = false }
            .onChange(of: player.current?.id) { isTyping = false }
        }
    }

    private var browse: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !library.genres.isEmpty {
                    Text("Genres").font(.mono(.title2, .bold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(library.genres, id: \.self) { genre in
                            NavigationLink(value: genre) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(genre.name).font(.mono(.subheadline, .medium))
                                    Text("\(genre.count)").font(.mono(.footnote)).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(.white.opacity(0.08), in: .rect(cornerRadius: 16))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if !library.albums.isEmpty {
                    Text("Recently added").font(.mono(.title2, .bold))
                    AlbumGrid(albums: Array(library.newestAlbums.prefix(10)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .overlay {
            if library.albums.isEmpty {
                Blank("Search your library", "magnifyingglass", "Songs, albums and artists.")
            }
        }
    }
}

private struct SearchResults: View {
    @Environment(Library.self) private var library
    @State private var showsArtists = false
    @State private var showsAlbums = false
    let text: String

    var body: some View {
        let words = text.split(separator: " ")
        let results = library.search(text)
        let albums = library.albums.filter { album in words.allSatisfy { "\(album.title) \(album.artist)".localizedStandardContains($0) } }
        let artists = Artist.all(in: library.albums).filter { artist in words.allSatisfy(artist.name.localizedStandardContains) }
        let playlists = library.playlists.all.filter { playlist in words.allSatisfy(playlist.name.localizedStandardContains) }
        List {
            if !artists.isEmpty {
                Section {
                    ForEach(showsArtists ? artists[...] : artists.prefix(3)) { ArtistRow(artist: $0) }.plainRow()
                    if !showsArtists, artists.count > 3 { more(artists.count, "artists") { showsArtists = true } }
                } header: { header("Artists") }
            }
            if !albums.isEmpty {
                Section {
                    ForEach(showsAlbums ? albums[...] : albums.prefix(5)) { album in
                        NavigationLink(value: album) {
                            HStack(spacing: 12) {
                                Cover(id: album.coverTrack.coverID, points: 60).frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title)
                                    Text(album.artist).font(.mono(.footnote)).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                            }
                        }
                        .modifier(AlbumMenu(album: album))
                    }
                    .plainRow()
                    if !showsAlbums, albums.count > 5 { more(albums.count, "albums") { showsAlbums = true } }
                } header: { header("Albums") }
            }
            if !playlists.isEmpty {
                Section { ForEach(playlists) { PlaylistRow(playlist: $0) }.plainRow() } header: { header("Playlists") }
            }
            if !results.isEmpty { Section { TrackRows(tracks: results) } header: { header("Songs") } }
        }
        .songList()
        .onChange(of: text) { (showsArtists, showsAlbums) = (false, false) }
        .overlay {
            if results.isEmpty, artists.isEmpty, albums.isEmpty, playlists.isEmpty {
                Blank("No results", "magnifyingglass", "Nothing in your library matches \"\(text)\".")
            }
        }
    }

    private func header(_ title: String) -> some View { Text(title).font(.mono(.footnote, .bold)) }

    private func more(_ count: Int, _ things: String, show: @escaping () -> Void) -> some View {
        Button("Show all \(count) \(things)") { withAnimation(nil, show) }.font(.mono(.footnote, .bold)).foregroundStyle(.blue).plainRow()
    }
}
