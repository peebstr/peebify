import SwiftUI

struct Cover: View {
    @Environment(Library.self) private var library
    @State private var image: UIImage?
    let id: String?
    let points: CGFloat

    var body: some View {
        Rectangle().fill(.white.opacity(0.08))
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").foregroundStyle(.tertiary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: "\(id ?? "")|\(library.isOnline)") {
                let loaded = await Artwork.image(id, points: points, server: library.server)
                if !Task.isCancelled { image = loaded }
            }
    }
}

struct Badge: View {
    let text: String

    var body: some View {
        Text(text).font(.mono(.caption2, .bold)).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 4))
    }
}

struct TrackRow: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let track: Track
    let showsCover: Bool

    var body: some View {
        HStack(spacing: 12) {
            if showsCover {
                Cover(id: track.coverID, points: 60).frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 6))
            } else {
                Text(track.number > 0 ? "\(track.number)" : "").font(.mono(.footnote)).foregroundStyle(.secondary).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.mono(.body, track == player.current ? .bold : .regular))
                Text(track.artist).font(.mono(.footnote)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if library.favorites.contains(track.id) {
                Image(systemName: "heart.fill").font(.mono(.caption2)).foregroundStyle(.secondary).accessibilityLabel("Favorite")
            }
            if library.downloads.isActive(track) {
                ProgressView().controlSize(.mini)
            } else if library.localFile(track) != nil {
                Image(systemName: "iphone").font(.mono(.caption2)).foregroundStyle(.secondary).accessibilityLabel("On this iPhone")
            }
            Badge(text: library.asPlayed(track).badge)
        }
        .contentShape(.rect)
        .opacity(library.isPlayable(track) ? 1 : 0.4)
    }
}

struct TrackRows: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let tracks: [Track]
    let showsCover: Bool

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { position, track in
            Button { player.play(tracks, at: position) } label: { TrackRow(track: track, showsCover: showsCover) }
                .buttonStyle(.plain)
                .disabled(!library.isPlayable(track))
                .trackMenu(track)
        }
    }
}

extension View {
    func trackMenu(_ track: Track) -> some View { modifier(TrackMenu(track: track)) }
}

private struct TrackMenu: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var isEditing = false
    @State private var isAdding = false
    let track: Track

    func body(content: Content) -> some View {
        content
            .contextMenu {
                let isFavorite = library.favorites.contains(track.id)
                Button(isFavorite ? "Remove from favorites" : "Add to favorites", systemImage: isFavorite ? "heart.slash" : "heart") {
                    library.toggleFavorite(track)
                }
                Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]) }
                Button("Add to queue", systemImage: "text.append") { player.playLast([track]) }
                Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
                if library.localFile(track) != nil, library.asPlayed(track).bitDepth > 0 {
                    Button("Check quality", systemImage: "waveform") { Task { await library.checkQuality(track) } }
                }
                if track.importedPath != nil { Button("Edit details", systemImage: "pencil") { isEditing = true } }
                if library.downloads.file(track) != nil {
                    Button("Remove download", systemImage: "trash", role: .destructive) { library.downloads.remove([track]) }
                } else if library.localFile(track) == nil, let server = library.server {
                    Button("Download", systemImage: "arrow.down") { library.downloads.start([track], from: server) }
                }
            }
            .sheet(isPresented: $isEditing) { EditView(track: track) }
            .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: [track]) }
    }
}

struct PlayButtons: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let tracks: [Track]

    var body: some View {
        HStack(spacing: 12) {
            action("Play", "play.fill") { player.play(tracks, at: tracks.firstIndex(where: library.isPlayable) ?? 0) }
            action("Shuffle", "shuffle") { player.play(tracks, shuffled: true) }
        }
        .disabled(tracks.isEmpty)
    }

    private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: icon).font(.mono(.headline, .bold)).frame(maxWidth: .infinity).padding(.vertical, 13)
                .frosted(.rect(cornerRadius: 16), interactive: true)
        }
        .buttonStyle(.plain)
    }
}

struct DownloadButton: View {
    @Environment(Library.self) private var library
    @State private var confirmsRemoval = false
    let tracks: [Track]

    var body: some View {
        button.confirmationDialog("Remove these downloads from this iPhone?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove downloads", role: .destructive) { library.downloads.remove(tracks) }
        }
    }

    @ViewBuilder private var button: some View {
        let missing = tracks.filter { library.localFile($0) == nil }
        if missing.contains(where: library.downloads.isActive) {
            ProgressView().accessibilityLabel("Downloading")
        } else if !missing.isEmpty {
            Button("Download", systemImage: "arrow.down") {
                if let server = library.server { library.downloads.start(missing, from: server) }
            }
            .disabled(!library.isOnline)
        } else if tracks.contains(where: { library.downloads.file($0) != nil }) {
            Button("Downloaded", systemImage: "checkmark") { confirmsRemoval = true }
        }
    }
}
