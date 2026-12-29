import SwiftUI

struct Cover: View {
    @Environment(Library.self) private var library
    /// With its id, or a row that changes songs would show the old cover until the new one loads.
    @State private var loaded: (id: String, image: UIImage)?
    let id: String?
    let points: CGFloat

    var body: some View {
        Rectangle().fill(.white.opacity(0.08))
            .overlay {
                if let id, let image = loaded?.id == id ? loaded?.image : Artwork.ready(id, points: points) {
                    Image(uiImage: image).resizable().scaledToFill().id(id).transition(.opacity)
                } else {
                    Image(systemName: "music.note").foregroundStyle(.tertiary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: "\(id ?? "")|\(library.isOnline)") {
                let wasReady = Artwork.ready(id, points: points) != nil
                guard let id, let image = await Artwork.image(id, points: points, server: library.server), !Task.isCancelled else { return }
                withAnimation(wasReady ? nil : .easeOut(duration: 0.2)) { loaded = (id, image) }
            }
    }
}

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

struct SlidingText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width = 0.0
    @State private var room = 0.0
    @State private var offset = 0.0
    @State private var isSliding = false
    let text: String

    private var extra: Double { reduceMotion ? 0 : max(0, width - room) }

    var body: some View {
        Text(text).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { room = $0 }
            .background {
                Text(text).fixedSize().hidden().onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            }
            .opacity(isSliding ? 0 : 1)
            .overlay(alignment: .leading) {
                if isSliding { Text(text).fixedSize().offset(x: offset).accessibilityHidden(true) }
            }
            .clipped()
            // Once per song, because every frame of it costs power.
            .task(id: "\(extra) \(text)") {
                (isSliding, offset) = (false, 0)
                guard extra > 0 else { return }
                let seconds = extra / 30 + 0.5
                do {
                    try await Task.sleep(for: .seconds(2))
                    isSliding = true
                    // It has to be there before it can move.
                    try await Task.sleep(for: .milliseconds(50))
                    withAnimation(.linear(duration: seconds)) { offset = -extra }
                    try await Task.sleep(for: .seconds(seconds + 2))
                    withAnimation { isSliding = false }
                } catch {}
            }
    }
}

extension EnvironmentValues {
    @Entry var isCovered = false
}

struct PlayingIcon: View {
    @Environment(\.isCovered) private var isCovered
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .footnote) private var size = 15.0

    var body: some View {
        Waveform(isMoving: player.isPlaying && !reduceMotion && !isCovered).frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel(player.isPlaying ? "Playing" : "Paused")
    }
}

/// Core Animation moves it outside the app. SwiftUI would redraw it here on every frame.
private struct Waveform: UIViewRepresentable {
    let isMoving: Bool

    func makeUIView(context: Context) -> Bars { Bars() }
    func updateUIView(_ bars: Bars, context: Context) { bars.isMoving = isMoving }

    final class Bars: UIView {
        private static let shape: [(height: Double, low: Double, beats: Double)] = [(0.55, 0.45, 3), (1, 0.3, 2), (0.7, 0.4, 4), (0.4, 0.5, 3)]
        private static let steps = 20
        private let bars = shape.map { _ in CALayer() }
        var isMoving = false { didSet { if isMoving != oldValue { move() } } }

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            for bar in bars {
                bar.backgroundColor = UIColor(Style.accent).cgColor
                layer.addSublayer(bar)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let width = bounds.width / Double(bars.count * 2 - 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, bar) in bars.enumerated() {
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height * Self.shape[index].height)
                bar.position = CGPoint(x: width * (Double(index * 2) + 0.5), y: bounds.midY)
                bar.cornerRadius = width / 2
            }
            CATransaction.commit()
        }

        // iOS drops animations when a view leaves the screen.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            move()
        }

        private func move() {
            for (bar, shape) in zip(bars, Self.shape) {
                bar.removeAllAnimations()
                guard isMoving, window != nil else { continue }
                let beat = CAKeyframeAnimation(keyPath: "transform.scale.y")
                // iOS redraws the glass and blur around it every time a bar moves, so they move in steps, all at once.
                beat.values = (0..<Self.steps).map { step in shape.low + (1 - shape.low) * (0.5 + 0.5 * cos(2 * .pi * shape.beats * Double(step) / Double(Self.steps) + shape.height * 9)) }
                (beat.calculationMode, beat.duration, beat.repeatCount) = (.discrete, 2.4, .infinity)
                // Or it would stop for good when the app goes to the background.
                beat.isRemovedOnCompletion = false
                bar.add(beat, forKey: "beat")
            }
        }
    }
}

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
                    .animation(.linear(duration: 0.25), value: done)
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
                    .contentTransition(.symbolEffect(.replace))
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
                if typeSize.isAccessibilitySize { details }
            }
            .nameLines()
            Spacer(minLength: 8)
            if !typeSize.isAccessibilitySize { details }
        }
        .frame(minHeight: usual == nil ? nil : 30)
        .contentShape(.rect)
        .opacity(library.isPlayable(track) ? 1 : 0.55)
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

/// A song's place in a list you can reorder. The id stays with the song, or iOS would redraw the rows in place instead of moving them.
struct Listed: Identifiable {
    let id: String
    let position: Int
    let track: Track

    /// shortcut: copies of a song are told apart by their order, so moving one past another swaps them. Give entries ids of their own if that shows.
    static func all(_ tracks: [Track]) -> [Listed] {
        var seen: [String: Int] = [:]
        return tracks.enumerated().map { position, track in
            seen[track.id, default: 0] += 1
            return Listed(id: "\(track.id)#\(seen[track.id]!)", position: position, track: track)
        }
    }
}

struct TrackRows: View {
    @Environment(Player.self) private var player
    let tracks: [Track]
    var subject: Subject?
    var range: Range<Int>?
    var usual: TrackRow.Usual?
    var besideIndex = false

    var body: some View {
        let range = range ?? tracks.indices
        ForEach(Array(zip(range, tracks[range])), id: \.1.id) { position, track in
            TrackButton(track: track, usual: usual) { player.play(tracks, at: position, from: subject) }
        }
        .plainRow(besideIndex: besideIndex)
    }
}

struct TrackButton: View {
    @Environment(Library.self) private var library
    @Environment(Selection.self) private var selection: Selection?
    let track: Track
    var usual: TrackRow.Usual?
    var removal: Removal?
    let play: () -> Void

    var body: some View {
        let isSelecting = selection?.isOn == true
        Button { if isSelecting { selection?.toggle(track) } else { play() } } label: { TrackRow(track: track, usual: usual) }
            .buttonStyle(.row)
            .disabled(!isSelecting && !library.isPlayable(track))
            .trackMenu(track, isInAlbum: usual != nil, removal: removal)
    }
}

extension View {
    func deletion(of tracks: [Track], isPresented: Binding<Bool>, done: @escaping () -> Void = {}) -> some View {
        modifier(Deletion(tracks: tracks, isPresented: isPresented, done: done))
    }
}

private struct Deletion: ViewModifier {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Soulseek.self) private var soulseek
    let tracks: [Track]
    @Binding var isPresented: Bool
    let done: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            tracks.count == 1 ? "Delete \"\(tracks[0].title)\" from this iPhone?" : "Delete \(tracks.count) songs from this iPhone?",
            isPresented: $isPresented, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                player.drop(Set(tracks.filter { Track.isImported($0.id) }.map(\.id)))
                Task { await soulseek.deleteFromPhone(tracks) }
                done()
            }
        } message: { Text("This can't be undone. Songs on your server stay there.") }
    }
}

struct PlayButtons: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let tracks: [Track]
    let subject: Subject

    var body: some View {
        HStack(spacing: 12) {
            action("Play", "play.fill") { player.play(tracks, from: subject) }
            action("Shuffle", "shuffle") { player.play(tracks, shuffled: true, from: subject) }
        }
        .disabled(!tracks.contains(where: library.isPlayable))
    }

    private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: icon).font(.mono(.headline, .bold)).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 13)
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
        let missing = tracks.filter(library.needsDownload)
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
