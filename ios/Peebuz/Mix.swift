import SwiftUI

struct Plays: Codable, Equatable {
    var count = 0
    var last: Date?
}

/// Play counts, from the server for its songs and kept here for the rest.
struct PlayCounts: Codable, Equatable {
    var songs: [String: Plays] = [:]
    /// The newest play the server had told us about.
    var seen: Date?

    mutating func add(_ id: String, at date: Date) {
        let old = songs[id] ?? Plays()
        songs[id] = Plays(count: old.count + 1, last: max(old.last ?? date, date))
    }
}

enum Mix: String, CaseIterable {
    case mostPlayed = "Most played", recentlyAdded = "Recently added", forgotten = "Forgotten", neverPlayed = "Never played"

    var icon: String {
        switch self {
        case .mostPlayed: "flame.fill"
        case .recentlyAdded: "sparkles"
        case .forgotten: "clock.arrow.circlepath"
        case .neverPlayed: "circle.dashed"
        }
    }

    var hint: String {
        switch self {
        case .mostPlayed: "Songs you play show up here."
        case .recentlyAdded: "Your newest songs show up here."
        case .forgotten: "Songs you played at least 3 times, but not in the last 3 months."
        case .neverPlayed: "You've played everything."
        }
    }

    func tracks(from tracks: [Track], plays: [String: Plays], now: Date = .now) -> [Track] {
        func count(_ track: Track) -> Int { plays[track.id]?.count ?? 0 }
        func newest(_ tracks: [Track]) -> [Track] { tracks.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) } }
        switch self {
        case .mostPlayed: return Array(tracks.filter { count($0) > 0 }.sorted { count($0) > count($1) }.prefix(50))
        case .recentlyAdded: return Array(newest(tracks).prefix(50))
        case .forgotten:
            return tracks.filter { track in
                count(track) >= 3 && plays[track.id]?.last.map { now.timeIntervalSince($0) > 90 * 86400 } ?? false
            }
            .sorted { count($0) > count($1) }
        case .neverPlayed: return newest(tracks.filter { count($0) == 0 })
        }
    }
}

struct MixGrid: View {
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
            ForEach(Mix.allCases, id: \.self) { mix in
                NavigationLink(value: mix) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: mix.icon).foregroundStyle(.secondary)
                        Text(mix.rawValue).font(.mono(.subheadline, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .frosted(.rect(cornerRadius: 16), interactive: true)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct MixView: View {
    @Environment(Library.self) private var library
    @State private var tracks: [Track]?
    @State private var isSaving = false
    let mix: Mix

    var body: some View {
        List {
            if let tracks, !tracks.isEmpty {
                PlayButtons(tracks: tracks).plainRow()
                TrackRows(tracks: tracks)
            }
        }
        .songList()
        .overlay {
            if tracks?.isEmpty == true { ContentUnavailableView("Nothing here yet", systemImage: mix.icon, description: Text(mix.hint)) }
        }
        .navigationTitle(mix.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let tracks, !tracks.isEmpty {
                    Button("Save as playlist", systemImage: "text.badge.plus") { isSaving = true }
                    DownloadButton(tracks: tracks)
                }
            }
        }
        .sheet(isPresented: $isSaving) { PlaylistPicker(tracks: tracks ?? []) }
        // Kept while the screen is open, so songs don't move or vanish as you play them.
        .onAppear { if tracks == nil { tracks = library.tracks(in: mix) } }
    }
}
