import SwiftUI

/// Songs picked from a list, in the order you picked them.
@MainActor @Observable
final class Selection {
    private(set) var isOn = false
    private(set) var tracks: [Track] = []
    private var ids: Set<String> = []

    func contains(_ track: Track) -> Bool { ids.contains(track.id) }

    func start(with track: Track? = nil) {
        stop()
        isOn = true
        if let track { toggle(track) }
    }

    func stop() { (isOn, tracks, ids) = (false, [], []) }

    func toggle(_ track: Track) {
        if ids.remove(track.id) != nil { tracks.removeAll { $0.id == track.id } } else { add([track]) }
    }

    func add(_ more: [Track]) { tracks += more.filter { ids.insert($0.id).inserted } }
}

extension View {
    /// Lets the song rows inside be picked, and shows what to do with them at the bottom.
    func selecting(_ selection: Selection, from tracks: @autoclosure @escaping () -> [Track], remove: (([Track]) -> Void)? = nil) -> some View {
        environment(selection).safeAreaBar(edge: .bottom) { if selection.isOn { SelectionBar(selection: selection, all: tracks, remove: remove) } }
    }
}

struct SelectButton: View {
    let selection: Selection

    var body: some View {
        Button(selection.isOn ? "Stop selecting" : "Select songs", systemImage: selection.isOn ? "xmark.circle" : "checkmark.circle") { withAnimation { selection.isOn ? selection.stop() : selection.start() } }
    }
}

private struct SelectionBar: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var isAdding = false
    let selection: Selection
    let all: () -> [Track]
    /// Takes songs out of the playlist they were picked from.
    let remove: (([Track]) -> Void)?

    var body: some View {
        let tracks = selection.tracks
        HStack(spacing: 4) {
            Button("Stop selecting", systemImage: "xmark", action: stop).labelStyle(.iconOnly).buttonStyle(.icon)
            Text("\(tracks.count) selected").contentTransition(.numericText()).animation(.snappy, value: tracks.count).font(.mono(.footnote)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Button { isAdding = true } label: {
                Text("Add to playlist").font(.mono(.footnote, .bold)).foregroundStyle(.black).lineLimit(1)
                    .padding(.horizontal, 14).frame(minHeight: 36)
                    .background(Style.accent, in: .capsule)
                    .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(tracks.isEmpty)
            .opacity(tracks.isEmpty ? 0.4 : 1)
            Menu {
                Button("Select all", systemImage: "checkmark.circle") { selection.add(all()) }
                Section {
                    Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(tracks); stop() }.disabled(!tracks.contains(where: library.isPlayable))
                    Button("Add to queue", systemImage: "text.append") { player.playLast(tracks); stop() }.disabled(!tracks.contains(where: library.isPlayable))
                    Button("Add to favorites", systemImage: "heart") {
                        for track in tracks where !library.favorites.contains(track.id) { library.toggleFavorite(track) }
                        library.say("Added to favorites")
                        stop()
                    }
                    let missing = tracks.filter { library.localFile($0) == nil && !library.downloads.isActive($0) }
                    if !missing.isEmpty, library.isOnline, let server = library.server {
                        Button("Download", systemImage: "arrow.down") { library.downloads.start(missing, from: server); stop() }
                    }
                }
                .disabled(tracks.isEmpty)
                if let remove {
                    Section {
                        Button("Remove from playlist", systemImage: "minus.circle", role: .destructive) { remove(tracks); stop() }
                    }
                    .disabled(tracks.isEmpty)
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect).accessibilityLabel("More")
            }
            // It opens upwards, which would put the first one last.
            .menuOrder(.fixed)
            .accessibilityLabel("More")
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frosted(.capsule)
        .padding(.horizontal).padding(.bottom, 6)
        .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: tracks, added: stop) }
    }

    private func stop() { withAnimation { selection.stop() } }
}
