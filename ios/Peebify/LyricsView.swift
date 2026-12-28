import SwiftUI

struct LyricsView: View {
    private enum Phase { case loading, found(Lyrics), missing(String), offer(LRCLIB.Offer, Track) }

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Binding var stale: String?
    let lookups: Int
    @State private var phase = Phase.loading
    @State private var active: Int?
    @State private var accepted = 0
    @AppStorage(Romanizer.key) private var romanizes = true
    @State private var readings: [String?] = []
    @State private var lastTouch = Date.distantPast

    var body: some View {
        Group {
            switch phase {
            case .loading: ProgressView()
            case .missing(let reason): Text(reason).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
            case .offer(let offer, let track): question(offer, track)
            case .found(let lyrics) where lyrics.lines.isEmpty: Text("Instrumental").foregroundStyle(.white.opacity(0.65))
            case .found(let lyrics): list(lyrics)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(lookups) \(accepted) \(player.current?.id ?? "")") { await follow() }
    }

    private func question(_ offer: LRCLIB.Offer, _ track: Track) -> some View {
        VStack(spacing: 12) {
            Text("Lyrics exist for a \(Track.clock(offer.duration)) version. Yours is \(Track.clock(track.duration)).")
            Text("The lines may come at the wrong time.").font(.mono(.footnote)).foregroundStyle(.white.opacity(0.65))
            Button {
                do {
                    try offer.lyrics.save(for: track)
                    accepted += 1
                } catch { phase = .missing("Couldn't save the lyrics. \(error.localizedDescription)") }
            } label: { Text("Use anyway").font(.mono(.subheadline, .bold)).frame(minHeight: 44).contentShape(.rect) }
                .buttonStyle(.plain).foregroundStyle(Style.accent)
        }
        .multilineTextAlignment(.center)
    }

    private func list(_ lyrics: Lyrics) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: lyrics.isSynced ? 18 : 6) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { position, line in
                        if let time = line.time {
                            Button { lastTouch = .distantPast; player.seek(to: time) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(line.text.isEmpty ? "♪" : line.text).font(.mono(.title2, .bold))
                                    reading(position, .body)
                                }
                                    .opacity(position == active ? 1 : 0.35)
                                    // 18 points beside 22. Scaled, since another font size would wrap the lines anew.
                                    .scaleEffect(position == active ? 1 : 18 / 22, anchor: .leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .accessibilityAddTraits(position == active ? .isSelected : [])
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.text.isEmpty ? " " : line.text).font(.mono(.body))
                                reading(position, .footnote)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 40)
                .animation(.easeInOut(duration: 0.35), value: active)
            }
            .scrollIndicators(.hidden)
            .onScrollPhaseChange { _, phase in if phase == .interacting { lastTouch = .now } }
            .onChange(of: active, initial: true) {
                guard let active, Date.now.timeIntervalSince(lastTouch) > 4 else { return }
                withAnimation(.easeInOut(duration: 0.35)) { scroll.scrollTo(active, anchor: .center) }
            }
        }
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0), .init(color: .white, location: 0.1),
            .init(color: .white, location: 0.9), .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private func reading(_ position: Int, _ style: Font.TextStyle) -> some View {
        if romanizes, readings.indices.contains(position), let text = readings[position] {
            Text(text).font(.mono(style)).opacity(0.75).accessibilityHidden(true)
        }
    }

    private func follow() async {
        phase = .loading
        active = nil
        lastTouch = .distantPast
        guard let track = player.current else { return }
        let again = stale == track.id
        stale = nil
        do {
            guard let lyrics = try await Lyrics.find(track, file: library.localFile(track), server: library.server, again: again) else {
                let offer = await Lyrics.ofAnotherLength(track)
                if !Task.isCancelled { phase = offer.map { .offer($0, track) } ?? .missing("No lyrics found.") }
                return
            }
            let found = await Romanizer.lines(lyrics)
            guard !Task.isCancelled else { return }
            readings = found
            withAnimation(.easeInOut(duration: 0.25)) { phase = .found(lyrics) }
            while lyrics.isSynced, !Task.isCancelled {
                let now = lyrics.index(at: player.time + 0.15)
                if now != active { active = now }
                // Playback keeps the app running with the screen off.
                try await Task.sleep(for: .milliseconds(UIApplication.shared.applicationState == .background ? 2000 : 150))
            }
        } catch {
            if !Task.isCancelled { phase = .missing("Couldn't load lyrics. \(error.localizedDescription)") }
        }
    }
}
