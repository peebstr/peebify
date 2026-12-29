import SwiftUI

/// osu! keeps a song's name in its folder, "1053509 ViViD - HIKARI (TV Size) [no video]". The file is often just "audio.mp3", without tags.
enum Osu {
    /// In Latin letters in the folder. The plugin knows the original.
    struct Name: Codable, Equatable {
        let artist, title: String
        /// The anime or game. Empty if the map has none, nil if the plugin is too old to say.
        var source: String?
        /// Words the mapper added, often with the English name of a Japanese anime, but also other mappers' names.
        var tags: String?

        func isTagged(_ words: [Substring]) -> Bool {
            guard let tags, !tags.isEmpty, !words.isEmpty else { return false }
            let line = " \(tags) \(title) \(artist)"
            return words.allSatisfy { line.range(of: " \($0)", options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
        }
    }

    static let genre = "osu!"
    static let libraryKey = "osuLibrary"
    static let apartKey = "osuApart"
    static let countedKey = "osuCounted"
    static let originalsKey = "osuOriginalNames"
    static let lacksNamesKey = "osuLacksNames"
    static let various = "Various Artists"

    static var library: Int? { UserDefaults.standard.object(forKey: libraryKey) as? Int }
    static var isApart: Bool { UserDefaults.standard.object(forKey: apartKey) as? Bool ?? true }
    static var showsOriginals: Bool { UserDefaults.standard.object(forKey: originalsKey) as? Bool ?? true }
    static var isCounted: Bool { UserDefaults.standard.object(forKey: countedKey) as? Bool ?? true }

    static func tracks(_ songs: [Server.Reply.Song], maps: Set<String>) -> (tracks: [Track], unnamed: Int) {
        var tracks: [Track] = [], places: [[String]: Int] = [:], unnamed = 0
        // Navidrome uses a song's own picture for the whole folder too.
        let withOwnCover = Set(songs.filter { maps.contains($0.id) && $0.coverArt?.hasPrefix("mf-") == true }.compactMap(\.albumId))
        for song in songs {
            var track = song.asTrack
            guard maps.contains(song.id) else { tracks.append(track); continue }
            track.genres = [genre]
            guard let map = song.path?.firstMatch(of: /(?:^|\/)\d+ (.+?) - (.+?)(?: \[no video\])?\/[^\/]+$/) else {
                unnamed += 1
                tracks.append(track)
                continue
            }
            let (artist, title) = (String(map.1), String(map.2))
            (track.album, track.albumArtist) = (title, artist)
            // These maps have different songs in one folder.
            if artist == various {
                if track.artist == "[Unknown Artist]" { (track.artist, track.artists) = (artist, nil) }
                track.albumID = track.id
                if withOwnCover.contains(song.albumId ?? ""), song.coverArt?.hasPrefix("mf-") != true { track.coverID = nil }
                tracks.append(track)
                continue
            }
            (track.artist, track.title, track.artists) = (artist, title, nil)
            if let place = places[[artist, title]] {
                if track.duration > tracks[place].duration { tracks[place] = track }
            } else {
                places[[artist, title]] = tracks.count
                tracks.append(track)
            }
        }
        return (tracks, unnamed)
    }

    /// The album keeps the Latin name, so searches find both.
    static func named(_ tracks: [Track], _ names: [String: Name], originals: Bool = showsOriginals) -> [Track] {
        tracks.map { track in
            guard track.genres == [genre], let name = names[track.id] else { return track }
            var named = track
            named.source = name.source.flatMap { $0.isEmpty ? nil : $0 }
            (named.artist, named.title, named.artists) = originals ? (name.artist, name.title, nil) : (track.albumArtist ?? track.artist, track.album, nil)
            return named
        }
    }
}

struct OsuView: View {
    @Environment(Library.self) private var library
    @AppStorage(Osu.libraryKey) private var chosen: Int?
    @AppStorage(Osu.apartKey) private var isApart = true
    @AppStorage(Osu.countedKey) private var isCounted = true
    @AppStorage(Osu.originalsKey) private var showsOriginals = true
    @AppStorage(Osu.lacksNamesKey) private var lacksNames = false
    @State private var libraries: [Server.Reply.Library] = []
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Picker("Library", selection: Binding { chosen } set: { id in
                    chosen = id
                    Task { await library.sync(force: true) }
                }) {
                    Text("Off").tag(Int?.none)
                    ForEach(libraries, id: \.id) { Text($0.name ?? "Library \($0.id)").tag(Int?.some($0.id)) }
                    if let chosen, !libraries.contains(where: { $0.id == chosen }) { Text("Library \(chosen)").tag(Int?.some(chosen)) }
                }
                .disabled(library.isSyncing)
                if chosen != nil {
                    Toggle("Keep in their own playlist", isOn: $isApart).tint(.green).onChange(of: isApart) { library.showOsu() }
                    if isApart { Toggle("Count them on Home", isOn: $isCounted).tint(.green).onChange(of: isCounted) { library.showOsu() } }
                    Toggle("Original names", isOn: $showsOriginals).tint(.green).onChange(of: showsOriginals) { library.showOsuNames() }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let problem { Text(problem).foregroundStyle(.red) }
                    if chosen != nil, lacksNames {
                        Label("Navidrome isn't sending the folders' names, so some songs have none. In Navidrome, open Players, then Peebify, and turn on Report Real Path. Then pull down on Home to load the songs again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Text("Plays the songs of your osu! maps, if your server has osu!'s Songs folder as a library of its own. Don't pick the one with your other music.\n\nTheir own playlist keeps them out of your albums, artists and mixes. Search still finds them.\n\nOriginal names, such as Japanese ones, need Peebify's Navidrome plugin. It also says which anime or game a song is from, so you can search for that. When this is off, Peebify asks for neither and shows the names in Latin letters.")
                }
            }
            .listRowBackground(Color.white.opacity(0.08))
            Section { SwiftUI.Link("How to set it up", destination: URL(string: "https://github.com/peebstr/peebify/blob/main/docs/osu.md")!).tint(.blue) }
                .listRowBackground(Color.white.opacity(0.08))
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("osu! maps")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { libraries = try await library.server?.libraries() ?? [] } catch { problem = "Couldn't load your server's libraries. \(error.localizedDescription)" }
        }
    }
}
