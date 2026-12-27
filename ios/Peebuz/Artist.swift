import CryptoKit
import SwiftUI

/// A few lines about an artist and a photo, from TheAudioDB.
struct ArtistInfo: Codable {
    static let onlineKey = "onlineArtists"

    var text: String
    var photo: Data?

    struct Reply: Decodable {
        struct Artist: Decodable { let strArtist: String, strBiography, strBiographyEN, strArtistThumb: String? }
        let artists: [Artist]?
    }

    /// Artists it didn't know since the app opened, so they aren't asked for on every visit.
    @MainActor private static var unknown: Set<String> = []

    private static func file(_ name: String) -> URL {
        Storage.artists.appending(path: SHA256.hash(data: Data(name.lowercased().utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    static func saved(_ name: String) -> ArtistInfo? {
        (try? Data(contentsOf: file(name))).flatMap { try? JSONDecoder().decode(ArtistInfo.self, from: $0) }
    }

    /// Nil when it's turned off, nobody knows the artist, or the request failed.
    @MainActor static func fetch(_ name: String) async -> ArtistInfo? {
        guard UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true,
              !["Unknown Artist", "Various Artists"].contains(name), !unknown.contains(name) else { return nil }
        // 123 is the key TheAudioDB gives everyone. It allows 30 requests a minute.
        var parts = URLComponents(string: "https://www.theaudiodb.com/api/v1/json/123/search.php")!
        parts.queryItems = [URLQueryItem(name: "s", value: name)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
        guard let data = await load(parts.url!), let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        guard let found = best(reply, name: name) else {
            unknown.insert(name)
            return nil
        }
        var info = ArtistInfo(text: (found.strBiography ?? found.strBiographyEN ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        if let link = found.strArtistThumb, let url = URL(string: link + "/medium") {
            info.photo = await load(url)
            // Without the photo it's worth asking again next time.
            if info.photo == nil { return info }
        }
        try? JSONEncoder().encode(info).write(to: file(name), options: .atomic)
        return info
    }

    static func best(_ reply: Reply, name: String) -> Reply.Artist? {
        reply.artists?.first { $0.strArtist.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private static func load(_ url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

struct ArtistView: View {
    @Environment(Library.self) private var library
    @State private var info: ArtistInfo?
    @State private var showsAll = false
    @State private var selection = Selection()
    let name: String

    var body: some View {
        let (albums, guest) = library.music(by: name)
        let tracks = albums.flatMap(\.tracks) + guest
        // A list, so the songs can be swiped.
        List {
            if let info { about(info).plainRow() }
            PlayButtons(tracks: tracks).plainRow()
            if !albums.isEmpty { AlbumGrid(albums: albums, showsYear: true).padding(.vertical, 8).plainRow() }
            if !guest.isEmpty {
                Text("Appears on").font(.mono(.title2, .bold)).accessibilityAddTraits(.isHeader).plainRow()
                TrackRows(tracks: guest)
            }
        }
        .songList()
        .selecting(selection, from: guest)
        .pageTitle(name)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // Only songs on other people's albums are listed here, so there is little to pick from.
                OptionsMenu(subject: .artist(name), tracks: tracks, selection: guest.isEmpty ? nil : selection)
                DownloadButton(tracks: tracks)
            }
        }
        .task(id: library.hasNetwork) {
            if info == nil { info = ArtistInfo.saved(name) }
            guard info == nil, library.hasNetwork else { return }
            let found = await ArtistInfo.fetch(name)
            if !Task.isCancelled { withAnimation { info = found } }
        }
    }

    private func about(_ info: ArtistInfo) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if let photo = info.photo.flatMap(UIImage.init) {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: 160, height: 160).clipShape(.circle)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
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
                    SwiftUI.Link("From TheAudioDB", destination: URL(string: "https://www.theaudiodb.com")!)
                        .buttonStyle(.plain)
                        .font(.mono(.caption)).foregroundStyle(Style.accent)
                        .frame(minHeight: 44).contentShape(.rect)
                }
            }
        }
    }
}
