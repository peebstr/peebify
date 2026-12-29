import CryptoKit
import SwiftUI

struct ArtistInfo: Codable, Equatable {
    struct Source: Codable, Equatable {
        var name: String
        var link: URL?
        static let audioDB = Source(name: "TheAudioDB", link: AudioDB.home)
    }

    static let onlineKey = "onlineArtists"
    /// Deezer once had a tester's note as a biography. A real one is longer than this.
    private static let short = 80

    var text = ""
    var photo: Data?
    var textSource: Source?
    var photoSource: Source?
    var fetched: Date?
    var askedFanart: Bool?

    var isOutdated: Bool { fetched.map { Date.now.timeIntervalSince($0) > 30 * 86400 } ?? true || askedFanart != true && photoSource?.name != "your server" && Self.fanartKey != nil }
    private static var isOnline: Bool { UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true }
    private static var fanartKey: String? { isOnline ? Fanart.key : nil }
    private var isComplete: Bool { text.count >= Self.short && photo != nil }

    struct Reply: Decodable {
        struct Artist: Decodable { let idArtist, strMusicBrainzID, strBiography, strBiographyEN, strArtistThumb: String?, strArtist: String }
        let artists: [Artist]?
    }

    @MainActor private static var unknown: Set<String> = []

    private static func file(_ name: String) -> URL {
        Storage.artists.appending(path: SHA256.hash(data: Data(name.lowercased().utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    static func saved(_ name: String) -> ArtistInfo? {
        guard var info = (try? Data(contentsOf: file(name))).flatMap({ try? JSONDecoder().decode(ArtistInfo.self, from: $0) }) else { return nil }
        // Before there were other sources, everything came from there.
        if info.textSource == nil, info.photoSource == nil { (info.textSource, info.photoSource) = (.audioDB, .audioDB) }
        return info
    }

    mutating func fill(from other: ArtistInfo) {
        if text.count < Self.short, other.text.count > text.count { (text, textSource) = (other.text, other.textSource) }
        if photo == nil { (photo, photoSource) = (other.photo, other.photoSource) }
    }

    @MainActor static func fetch(_ name: String, from server: Server?, musicBrainzID: String?) async -> ArtistInfo? {
        guard !["Unknown Artist", "Various Artists"].contains(name), !unknown.contains(name) else { return nil }
        var (info, id, hasFailed) = (ArtistInfo(fetched: .now), musicBrainzID, false)
        if let server {
            do {
                if let found = try await server.artist(name) {
                    info.fill(from: found.info)
                    id = id ?? found.musicBrainzID
                }
            } catch { hasFailed = true }
        }
        if info.photo == nil, let key = fanartKey {
            info.askedFanart = true
            do {
                if let id, let photo = try await Fanart.photo(id, key: key) {
                    (info.photo, info.photoSource) = (photo, .init(name: "fanart.tv", link: Fanart.home.appending(path: "artist/\(id)")))
                }
            } catch { hasFailed = true }
        }
        if !info.isComplete, isOnline {
            do { if let found = try await audioDB(name, id) { info.fill(from: found) } } catch { hasFailed = true }
        }
        let old = saved(name)
        if let old { info.fill(from: old) }
        guard !info.text.isEmpty || info.photo != nil else {
            if !hasFailed { unknown.insert(name) }
            return nil
        }
        // What is missing may be there the next time.
        if hasFailed, !info.isComplete { info.fetched = old?.fetched }
        try? JSONEncoder().encode(info).write(to: file(name), options: .atomic)
        return info
    }

    private static func audioDB(_ name: String, _ id: String?) async throws -> ArtistInfo? {
        var found: Reply.Artist?
        if let id { found = best(try await AudioDB.get(Reply.self, "artist-mb", ("i", id)), id: id) }
        if found == nil { found = best(try await AudioDB.get(Reply.self, "search", ("s", name)), name: name, id: id) }
        guard let found else { return nil }
        let source = Source(name: "TheAudioDB", link: found.idArtist.map { AudioDB.home.appending(path: "artist/\($0)") } ?? AudioDB.home)
        var info = ArtistInfo(text: (found.strBiography ?? found.strBiographyEN ?? "").trimmingCharacters(in: .whitespacesAndNewlines), textSource: source)
        if let link = found.strArtistThumb, let url = URL(string: link + "/medium") {
            (info.photo, info.photoSource) = (try await Online.data(URLRequest(url: url, timeoutInterval: 15)), source)
        }
        return info
    }

    static func best(_ reply: Reply, name: String, id: String?) -> Reply.Artist? {
        reply.artists?.first {
            // Another id is another artist with the same name.
            let isOther = id != nil && !($0.strMusicBrainzID ?? "").isEmpty && $0.strMusicBrainzID?.lowercased() != id?.lowercased()
            return !isOther && isSame($0.strArtist, name)
        }
    }

    static func best(_ reply: Reply, id: String) -> Reply.Artist? { reply.artists?.first { $0.strMusicBrainzID?.lowercased() == id.lowercased() } }

    static func isSame(_ one: String, _ other: String) -> Bool { one.compare(other, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }

    /// Servers pass on Last.fm's text with its links.
    static func plain(_ html: String) -> String {
        let text = html.replacing(/<a [^>]*>\s*Read more[^<]*<\/a>\.?/.ignoresCase(), with: "").replacing(/<[^>]+>/, with: "")
        return [("&quot;", "\""), ("&#39;", "'"), ("&#34;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")]
            .reduce(text) { $0.replacing($1.0, with: $1.1) }.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ArtistView: View {
    @Environment(Library.self) private var library
    @State private var info: ArtistInfo?
    @State private var showsAll = false
    @State private var showsSongs = false
    @State private var selection = Selection()
    let name: String

    var body: some View {
        let (albums, guest) = library.music(by: name)
        let own = albums.flatMap(\.tracks), tracks = own + guest
        let shown = showsSongs || selection.isOn || own.count <= 6 ? own.count : 5
        List {
            if let info { about(info).plainRow() }
            PlayButtons(tracks: tracks, subject: .artist(name)).plainRow()
            if !own.isEmpty {
                Text("Songs").sectionTitle().plainRow()
                TrackRows(tracks: tracks, subject: .artist(name), range: 0..<shown)
                if shown < own.count {
                    Button("Show all \(own.count) songs") { withAnimation { showsSongs = true } }
                        .font(.mono(.footnote, .bold)).foregroundStyle(.blue).plainRow()
                }
                Text("Albums").sectionTitle().plainRow()
                AlbumGrid(albums: albums, showsYear: true).padding(.vertical, 8).plainRow()
            }
            if !guest.isEmpty {
                Text("Appears on").sectionTitle().plainRow()
                TrackRows(tracks: tracks, subject: .artist(name), range: own.count..<tracks.count)
            }
        }
        .songList()
        .selecting(selection, from: tracks)
        .pageTitle(name)
        .leaves(when: tracks.isEmpty)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                OptionsMenu(subject: .artist(name), tracks: tracks, selection: selection)
                DownloadButton(tracks: tracks)
            }
        }
        .task(id: library.hasNetwork) {
            if info == nil { info = ArtistInfo.saved(name) }
            guard info?.isOutdated ?? true, library.hasNetwork else { return }
            let found = await ArtistInfo.fetch(name, from: library.server, musicBrainzID: library.musicBrainzID(ofArtist: name))
            if let found, !Task.isCancelled { withAnimation { info = found } }
        }
    }

    private func about(_ info: ArtistInfo) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if let photo = info.photo.flatMap(UIImage.init) {
                VStack(spacing: 4) {
                    Image(uiImage: photo).resizable().scaledToFill()
                        .frame(width: 160, height: 160).clipShape(.circle)
                        .accessibilityHidden(true)
                    if info.text.isEmpty || info.photoSource != info.textSource { credit("Photo from", info.photoSource) }
                }
                .frame(maxWidth: .infinity)
            }
            if !info.text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button { withAnimation { showsAll.toggle() } } label: {
                        Text(info.text).font(.mono(.footnote)).foregroundStyle(.secondary)
                            .lineLimit(showsAll ? nil : 4).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(showsAll ? "Shows less" : "Shows all of it")
                    credit("From", info.textSource)
                }
            }
        }
    }

    @ViewBuilder private func credit(_ words: String, _ source: ArtistInfo.Source?) -> some View {
        if let source {
            Group {
                if let link = source.link {
                    SwiftUI.Link("\(words) \(source.name)", destination: link).buttonStyle(.plain).foregroundStyle(Style.accent)
                        .frame(minHeight: 44).contentShape(.rect)
                } else {
                    Text("\(words) \(source.name)").foregroundStyle(.secondary)
                }
            }
            .font(.mono(.caption))
        }
    }
}
