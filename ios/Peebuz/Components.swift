import SwiftUI

struct Cover: View {
    @Environment(Library.self) private var library
    @State private var image: UIImage?
    let id: String?
    let points: CGFloat

    var body: some View {
        Rectangle().fill(.white.opacity(0.08))
            .overlay {
                if let image = image ?? Artwork.ready(id, points: points) {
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

/// What a screen shows when it has nothing to show.
struct Blank<Actions: View>: View {
    let title: String
    let icon: String
    var text = ""
    @ViewBuilder var actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label { Text(title).font(.mono(.title2, .bold)) } icon: { Image(systemName: icon) }
        } description: {
            if !text.isEmpty { Text(text).font(.mono(.footnote)) }
        } actions: { actions }
    }
}

extension Blank where Actions == EmptyView {
    init(_ title: String, _ icon: String, _ text: String = "") { self.init(title: title, icon: icon, text: text) { EmptyView() } }
}

/// One line that slides along to show the rest when it doesn't fit.
struct SlidingText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width = 0.0
    @State private var room = 0.0
    let text: String

    var body: some View {
        let extra = max(0, width - room)
        Text(text).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { room = $0 }
            .background {
                Text(text).fixedSize().hidden().onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            }
            .opacity(extra > 0 && !reduceMotion ? 0 : 1)
            .overlay(alignment: .leading) {
                if extra > 0, !reduceMotion {
                    Text(text).fixedSize()
                        .phaseAnimator([false, true]) { $0.offset(x: $1 ? -extra : 0) } animation: { _ in .linear(duration: extra / 30 + 0.5).delay(2) }
                        .id(text)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
    }
}

/// Moves while the song plays. Apart from the rows, so they aren't redrawn with it.
struct PlayingIcon: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "waveform").font(.mono(.footnote, .bold)).foregroundStyle(Style.accent)
            .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating, isActive: player.isPlaying && !reduceMotion)
            .accessibilityLabel(player.isPlaying ? "Playing" : "Paused")
    }
}

/// Apart from the rows, so they aren't redrawn as it moves.
private struct DownloadProgress: View {
    @Environment(Library.self) private var library
    let tracks: [Track]
    let size: Double

    var body: some View {
        let done = library.downloads.progress(tracks)
        Group {
            if library.downloads.isWaitingForWiFi {
                Image(systemName: "wifi").resizable().scaledToFit().foregroundStyle(.secondary)
            } else if done > 0 {
                Circle().stroke(.white.opacity(0.25), lineWidth: 2)
                    .overlay { Circle().trim(from: 0, to: done).stroke(.white, style: .init(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)) }
                    .padding(1)
            } else {
                ProgressView().controlSize(size < 16 ? .mini : .small)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(library.downloads.isWaitingForWiFi ? "Waiting for Wi-Fi" : "Downloading")
        .accessibilityValue(done.formatted(.percent.precision(.fractionLength(0))))
    }
}

struct Badge: View {
    let text: String

    var body: some View {
        Text(text).font(.mono(.caption2, .bold)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 4))
    }
}

struct TrackRow: View {
    /// What most songs on an album page have in common. Rows only show what's different.
    struct Usual: Equatable { let artist, badge: String }

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(Selection.self) private var selection: Selection?
    let track: Track
    var usual: Usual?

    private var isCurrent: Bool { track.id == player.current?.id }

    var body: some View {
        HStack(spacing: 12) {
            if let selection, selection.isOn {
                let isPicked = selection.contains(track)
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").font(.mono(.title3))
                    .foregroundStyle(isPicked ? AnyShapeStyle(Style.accent) : AnyShapeStyle(.secondary))
                    .accessibilityLabel(isPicked ? "Selected" : "Not selected")
            }
            if usual == nil {
                Cover(id: track.coverID, points: 60).frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 6))
            } else {
                Text(track.number > 0 ? "\(track.number)" : "").font(.mono(.footnote)).foregroundStyle(.secondary).frame(minWidth: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.mono(.body, isCurrent ? .bold : .regular)).foregroundStyle(isCurrent ? Style.accent : .white)
                if track.artist != usual?.artist { Text(track.artist).font(.mono(.footnote)).foregroundStyle(.secondary) }
                // Beside the title, large text would leave no room for it.
                if typeSize.isAccessibilitySize { details }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if !typeSize.isAccessibilitySize { details }
        }
        .frame(minHeight: usual == nil ? nil : 30)
        .contentShape(.rect)
        .opacity(library.isPlayable(track) ? 1 : 0.4)
    }

    private var details: some View {
        let badge = library.asPlayed(track).badge
        return HStack(spacing: 12) {
            if library.favorites.contains(track.id) {
                Image(systemName: "heart.fill").font(.mono(.caption2)).foregroundStyle(.secondary).accessibilityLabel("Favorite")
            }
            if library.downloads.isActive(track) {
                DownloadProgress(tracks: [track], size: 14)
            } else if library.server != nil, library.localFile(track) != nil {
                Image(systemName: "iphone").font(.mono(.caption2)).foregroundStyle(.secondary).accessibilityLabel("On this iPhone")
            }
            if badge != usual?.badge { Badge(text: badge) }
            if usual != nil, track.duration > 0 {
                Text(Track.clock(track.duration)).font(.mono(.footnote)).foregroundStyle(.secondary)
            }
            if isCurrent { PlayingIcon() }
        }
    }
}

struct TrackRows: View {
    @Environment(Player.self) private var player
    let tracks: [Track]
    /// Shows only these, but plays on through the rest.
    var range: Range<Int>?
    var usual: TrackRow.Usual?

    var body: some View {
        let range = range ?? tracks.indices
        ForEach(Array(zip(range, tracks[range])), id: \.1.id) { position, track in
            TrackButton(track: track, usual: usual) { player.play(tracks, at: position) }
        }
        .plainRow()
    }
}

/// Plays the song, or picks it while you're selecting.
struct TrackButton: View {
    @Environment(Library.self) private var library
    @Environment(Selection.self) private var selection: Selection?
    let track: Track
    var usual: TrackRow.Usual?
    let play: () -> Void

    var body: some View {
        let isSelecting = selection?.isOn == true
        Button { if isSelecting { selection?.toggle(track) } else { play() } } label: { TrackRow(track: track, usual: usual) }
            .buttonStyle(.plain)
            .disabled(!isSelecting && !library.isPlayable(track))
            .trackMenu(track, isInAlbum: usual != nil)
    }
}

extension View {
    func trackMenu(_ track: Track, isInAlbum: Bool = false) -> some View { modifier(TrackMenu(track: track, isInAlbum: isInAlbum)) }
}

private struct TrackMenu: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @Environment(Selection.self) private var selection: Selection?
    @State private var isEditing = false
    @State private var isAdding = false
    @State private var queued = 0
    @State private var confirmsDelete = false
    let track: Track
    let isInAlbum: Bool

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading) {
                Button("Add to queue", systemImage: "text.append") { player.playLast([track]); queued += 1 }.tint(.blue)
                Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]); queued += 1 }.tint(.indigo)
            }
            .sensoryFeedback(.success, trigger: queued)
            .contextMenu {
                let isFavorite = library.favorites.contains(track.id)
                Button(isFavorite ? "Remove from favorites" : "Add to favorites", systemImage: isFavorite ? "heart.slash" : "heart") {
                    library.toggleFavorite(track)
                }
                Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]) }
                Button("Add to queue", systemImage: "text.append") { player.playLast([track]) }
                Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
                if let selection, !selection.isOn {
                    Button("Select songs", systemImage: "checkmark.circle") { withAnimation { selection.start(with: track) } }
                }
                if let album = library.album(of: track) {
                    if !isInAlbum { Button("Go to album", systemImage: "square.stack") { router.open(album) } }
                    Button("Go to artist", systemImage: "person") { router.open(track.mainArtist) }
                }
                if library.localFile(track) != nil, library.asPlayed(track).bitDepth > 0 {
                    Button("Check quality", systemImage: "waveform") { Task { await library.checkQuality(track) } }
                }
                if let file = library.importedFile(track) { ShareLink("Share file", item: file) }
                if track.importedPath != nil { Button("Edit details", systemImage: "pencil") { isEditing = true } }
                if library.importedFile(track) != nil {
                    Button("Delete from this iPhone", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                } else if library.downloads.file(track) != nil {
                    Button("Remove download", systemImage: "trash", role: .destructive) { library.downloads.remove([track]) }
                } else if library.downloads.isActive(track) {
                    Button("Stop download", systemImage: "stop.circle") { library.downloads.cancel([track]) }
                } else if library.localFile(track) == nil, let server = library.server {
                    Button("Download", systemImage: "arrow.down") { library.downloads.start([track], from: server) }
                }
            }
            .deletion(of: [track], isPresented: $confirmsDelete)
            .sheet(isPresented: $isEditing) { EditView(track: track) }
            .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: [track]) }
    }
}

extension View {
    /// Asks first, then deletes imported songs and their files.
    func deletion(of tracks: [Track], isPresented: Binding<Bool>) -> some View { modifier(Deletion(tracks: tracks, isPresented: isPresented)) }
}

private struct Deletion: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Soulseek.self) private var soulseek
    let tracks: [Track]
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog(
            tracks.count == 1 ? "Delete \"\(tracks[0].title)\" from this iPhone?" : "Delete \(tracks.count) songs from this iPhone?",
            isPresented: $isPresented, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                player.drop(Set(tracks.filter { Track.isImported($0.id) }.map(\.id)))
                Task { await soulseek.deleteFromPhone(tracks) }
            }
        } message: { Text("This can't be undone. Songs on your server stay there.") }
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
            Label(title, systemImage: icon).font(.mono(.headline, .bold)).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 13)
                // Two buttons share the width, and larger text wouldn't fit.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frosted(.rect(cornerRadius: 16), interactive: true)
        }
        .buttonStyle(.plain)
    }
}

struct DownloadButton: View {
    @Environment(Library.self) private var library
    @State private var confirmsRemoval = false
    @State private var confirmsStop = false
    let tracks: [Track]

    var body: some View {
        button.confirmationDialog("Remove these downloads from this iPhone?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove downloads", role: .destructive) { library.downloads.remove(tracks) }
        }
        .confirmationDialog("Stop downloading?", isPresented: $confirmsStop, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { library.downloads.cancel(tracks) }
        } message: { Text("Songs that are already downloaded stay.") }
    }

    @ViewBuilder private var button: some View {
        let missing = tracks.filter { library.localFile($0) == nil }
        if missing.contains(where: library.downloads.isActive) {
            Button { confirmsStop = true } label: { DownloadProgress(tracks: tracks, size: 20) }
                .accessibilityHint("Stops the download")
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
