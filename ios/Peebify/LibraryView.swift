import SwiftUI

struct LibraryView: View {
    enum Section: String, CaseIterable { case albums = "Albums", artists = "Artists", songs = "Songs", playlists = "Playlists" }

    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @AppStorage("section") private var section = Section.albums
    @AppStorage("order") private var order = Order.title
    @State private var showsFilter = false
    @State private var selection = Selection()

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.library) {
            Group {
                if library.tracks.isEmpty { EmptyLibrary() } else { content }
            }
            .libraryDestinations()
            .tabRoot("Library")
            .toolbar { toolbar }
            .sheet(isPresented: $showsFilter) { FilterView() }
        }
    }

    private var content: some View {
        // A group would hand the fade to each section, which only sees itself.
        ZStack {
            switch section {
            case .albums: ScrollView { AlbumGrid(albums: library.filteredAlbums(by: order)).padding() }
            case .artists: ArtistList(albums: library.filteredAlbums())
            case .songs: SongList(tracks: library.filtered(library.tracks), order: order, selection: selection)
            case .playlists: PlaylistList()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: section)
        .animation(.default, value: order)
        .animation(.default, value: library.filter)
        .onChange(of: section) { selection.stop() }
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
            .animation(.default, value: library.filter)
            .animation(.default, value: library.isOnline)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !library.tracks.isEmpty {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if library.server != nil {
                    let isOn = library.filter.place == .phone
                    Button("On this iPhone", systemImage: "iphone") { library.filter.place = isOn ? .any : .phone }
                        .tint(isOn ? .blue : .white)
                        .accessibilityValue(isOn ? "On" : "Off")
                        .disabled(section == .playlists)
                }
                Button("Filters", systemImage: "line.3.horizontal.decrease") { showsFilter = true }
                    .tint(library.filter.isOn ? .blue : .white)
                    .disabled(section == .playlists)
                    .accessibilityValue(library.filter.summary)
                Menu("Options", systemImage: "ellipsis") {
                    if section == .songs { SelectButton(selection: selection) }
                    // Menus don't show the picker's own title.
                    Picker("Sort by", selection: $order) {
                        ForEach(Order.allCases, id: \.self) { Text($0 == .newest ? "Newest first" : "Sort by \($0.rawValue.lowercased())") }
                    }
                    .pickerStyle(.inline)
                }
                .disabled(section == .artists || section == .playlists)
            }
        }
    }
}

private struct SongList: View {
    private struct Request: Equatable { let tracks: [Track], order: Order, revision: Int }

    @Environment(Library.self) private var library
    let tracks: [Track]
    let order: Order
    let selection: Selection
    @State private var shown: (tracks: [Track], parts: [Order.Part]) = ([], [])

    private var showsIndex: Bool { order != .newest && tracks.count > 30 }

    var body: some View {
        List {
            ForEach(shown.parts) { part in
                Section { TrackRows(tracks: shown.tracks, range: part.range, besideIndex: showsIndex) }.sectionIndexLabel(part.letter)
            }
        }
        .songList()
        .listSectionIndexVisibility(showsIndex ? .visible : .hidden)
        .selecting(selection, from: shown.tracks)
        .task(id: Request(tracks: tracks, order: order, revision: library.revision)) {
            let sorted = await Self.sort(tracks, by: order)
            guard !Task.isCancelled else { return }
            // shortcut: big libraries change at once, animate them too if iOS gets fast enough at comparing long lists.
            withAnimation(shown.tracks.isEmpty || sorted.tracks.count > 1000 ? nil : .default) { shown = sorted }
        }
    }

    @concurrent private static func sort(_ tracks: [Track], by order: Order) async -> (tracks: [Track], parts: [Order.Part]) { order.parts(tracks) }
}

private struct ArtistList: View {
    @Environment(Library.self) private var library
    let albums: [Album]

    var body: some View {
        // New sort names change the order, but not the albums.
        let _ = library.revision
        let artists = Artist.all(in: albums)
        List {
            ForEach(Order.Part.split(artists.map { LatinSearch.sortName($0.name) })) { part in
                Section {
                    ForEach(artists[part.range]) { ArtistRow(artist: $0) }.plainRow(besideIndex: artists.count > 20)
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
                    Text(artist.name).nameLines()
                    Text(artist.details).font(.mono(.footnote)).foregroundStyle(.secondary)
                }
            }
        }
        .menu(.artist(artist.name))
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
    @Environment(Router.self) private var router
    let album: Album
    var showsQuality = true
    var showsYear = false

    var body: some View {
        // The artist page has all its albums in one list row, and iOS can follow every link in a row at once.
        Button { router.open(album) } label: {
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
            .nameLines()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the album")
        .menu(.album(album))
    }
}

struct GenreView: View {
    @Environment(Library.self) private var library
    @State private var selection = Selection()
    let genre: Genre

    var body: some View {
        let tracks = library.tracks(inGenre: genre.name)
        List {
            PlayButtons(tracks: tracks, subject: .genre(genre.name)).plainRow()
            TrackRows(tracks: tracks, subject: .genre(genre.name))
        }
        .songList()
        .selecting(selection, from: tracks)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                OptionsMenu(subject: .genre(genre.name), tracks: tracks, selection: selection)
                DownloadButton(tracks: tracks)
            }
        }
        .pageTitle(genre.name)
    }
}

struct AlbumView: View {
    @Environment(Library.self) private var library
    @State private var isAdding = false
    @State private var selection = Selection()
    let shown: Album

    var body: some View {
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
                PlayButtons(tracks: album.tracks, subject: .album(album))
            }
            .frame(maxWidth: .infinity)
            .plainRow()
            ForEach(discs, id: \.self) { disc in
                Section {
                    TrackRows(tracks: album.tracks, subject: .album(album), range: disc, usual: .init(artist: album.artist, badge: typical.badge))
                } header: {
                    if discs.count > 1 { Text("Disc \(album.tracks[disc.lowerBound].disc)").font(.mono(.footnote, .bold)) }
                }
            }
        }
        .songList()
        .selecting(selection, from: album.tracks)
        .pageTitle(album.title, belowHeader: true)
        .leaves(when: !shown.tracks.contains { library.album(of: $0) != nil })
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
                OptionsMenu(subject: .album(album), tracks: album.tracks, selection: selection)
                DownloadButton(tracks: album.tracks)
            }
        }
        .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: album.tracks) }
    }
}

struct ArtistLink<Title: View>: View {
    @Environment(Router.self) private var router
    let names: [String]
    @ViewBuilder let title: Title

    var body: some View {
        if names.count > 1 {
            Menu { ForEach(names, id: \.self) { name in Button(name) { router.open(name) } } } label: { title }.menuOrder(.fixed)
        } else {
            Button { if let name = names.first { router.open(name) } } label: { title }
        }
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
            .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -12)
        .accessibilityHint("Opens the artist")
    }
}

private struct SearchRequest: Equatable { let text: String, revision: Int }

struct SearchFound: Sendable {
    let text: String
    let songs: [Track]
    let albums: [Album]
    let artists: [Artist]

    @concurrent static func find(_ text: String, tracks: [Track], names: [String: Osu.Name] = [:], albums: [Album]) async -> SearchFound {
        let words = text.split(separator: " ")
        return SearchFound(
            text: text, songs: Library.search(text, in: tracks, names: names),
            albums: albums.filter { album in LatinSearch.finds(words, in: [album.title, album.artist]) },
            artists: Artist.all(in: albums, withEveryGuest: true).filter { artist in LatinSearch.finds(words, in: [artist.name]) }
        )
    }
}

struct SearchView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(Player.self) private var player
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var text = ""
    @State private var found: SearchFound?
    @State private var showsGenres = false
    @State private var selection = Selection()
    @FocusState private var isTyping: Bool

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.search) {
            Group {
                if text.isBlank { browse } else if let found { SearchResults(found: found) } else { Color.clear }
            }
            .scrollDismissesKeyboard(.immediately)
            .selecting(selection, from: text.isBlank ? [] : found?.songs ?? [])
            .tabRoot("Search")
            .libraryDestinations()
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search your library")
            .searchFocused($isTyping)
            .onChange(of: text) {
                guard text.isBlank else { return }
                selection.stop()
                found = nil
            }
            .task(id: SearchRequest(text: text, revision: library.revision)) {
                guard !text.isBlank else { return }
                let new = await SearchFound.find(text, tracks: library.tracks + library.osu, names: library.osuNames, albums: library.albums)
                if !Task.isCancelled { found = new }
            }
            .onChange(of: player.index) { isTyping = false }
            .onChange(of: player.current?.id) { isTyping = false }
        }
    }

    private var browse: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !library.genres.isEmpty {
                    Text("Genres").sectionTitle()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 300 : 150), spacing: 12)], spacing: 12) {
                        ForEach(showsGenres ? library.genres[...] : library.genres.prefix(12), id: \.self) { genre in
                            NavigationLink(value: genre) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(genre.name).font(.mono(.subheadline, .medium))
                                    Text("\(genre.count) \(genre.count == 1 ? "song" : "songs")").font(.mono(.footnote)).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(.white.opacity(0.08), in: .rect(cornerRadius: 16))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .menu(.genre(genre.name))
                        }
                    }
                    if !showsGenres, library.genres.count > 12 {
                        Button { withAnimation { showsGenres = true } } label: {
                            Text("Show all \(library.genres.count) genres").font(.mono(.footnote, .bold)).frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain).foregroundStyle(.blue)
                    }
                } else if !library.albums.isEmpty {
                    Text("Recently added").sectionTitle()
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
    @State private var showsGenres = false
    let found: SearchFound

    var body: some View {
        let (text, results, albums, artists) = (found.text, found.songs, found.albums, found.artists)
        let words = text.split(separator: " ")
        let playlists = library.playlists.all.filter { playlist in LatinSearch.finds(words, in: [playlist.name]) }
        let typed = Genre.key(text)
        let genres = typed.isEmpty ? [] : library.genres.filter { Genre.key($0.name).contains(typed) }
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
                        .menu(.album(album))
                    }
                    .plainRow()
                    if !showsAlbums, albums.count > 5 { more(albums.count, "albums") { showsAlbums = true } }
                } header: { header("Albums") }
            }
            if !playlists.isEmpty {
                Section { ForEach(playlists) { PlaylistRow(playlist: $0) }.plainRow() } header: { header("Playlists") }
            }
            if !genres.isEmpty {
                Section {
                    ForEach(showsGenres ? genres[...] : genres.prefix(3), id: \.self) { genre in
                        NavigationLink(value: genre) { PictureRow(title: genre.name, count: genre.count) { Image(systemName: "music.quarternote.3") } }
                            .menu(.genre(genre.name))
                    }
                    .plainRow()
                    if !showsGenres, genres.count > 3 { more(genres.count, "genres") { showsGenres = true } }
                } header: { header("Genres") }
            }
            if !results.isEmpty { Section { TrackRows(tracks: results) } header: { header("Songs") } }
        }
        .songList()
        .onChange(of: text) { (showsArtists, showsAlbums, showsGenres) = (false, false, false) }
        .overlay {
            if results.isEmpty, artists.isEmpty, albums.isEmpty, playlists.isEmpty, genres.isEmpty {
                Blank("No results", "magnifyingglass", "Nothing in your library matches \"\(text)\".")
            }
        }
    }

    private func header(_ title: String) -> some View { Text(title).font(.mono(.footnote, .bold)) }

    private func more(_ count: Int, _ things: String, show: @escaping () -> Void) -> some View {
        Button("Show all \(count) \(things)") { withAnimation(nil, show) }.font(.mono(.footnote, .bold)).foregroundStyle(.blue).plainRow()
    }
}
